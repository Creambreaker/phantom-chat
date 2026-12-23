#!/usr/bin/env python3
"""Read-only inspector for Phantom Chat SQLite database and uploaded media."""

from __future__ import annotations

import argparse
import datetime as dt
import sqlite3
from pathlib import Path


def fmt_ts(ms: int | None) -> str:
    if not ms:
        return "-"
    return dt.datetime.fromtimestamp(ms / 1000).strftime("%Y-%m-%d %H:%M:%S")


def dir_stats(path: Path) -> tuple[int, int]:
    if not path.exists():
        return 0, 0
    count = 0
    total_bytes = 0
    for item in path.rglob("*"):
        if item.is_file():
            count += 1
            total_bytes += item.stat().st_size
    return count, total_bytes


def fmt_bytes(size: int) -> str:
    if size < 1024:
        return f"{size} B"
    if size < 1024 * 1024:
        return f"{size / 1024:.1f} KB"
    return f"{size / (1024 * 1024):.2f} MB"


def main() -> None:
    default_data_dir = Path(__file__).resolve().parents[4] / "backend" / "data"
    parser = argparse.ArgumentParser(description="Inspect Phantom Chat backend data.")
    parser.add_argument(
        "--data-dir",
        type=Path,
        default=default_data_dir,
        help=f"Backend data directory (default: {default_data_dir})",
    )
    parser.add_argument(
        "--limit",
        type=int,
        default=15,
        help="Max recent messages to display (default: 15)",
    )
    args = parser.parse_args()

    data_dir: Path = args.data_dir
    db_path = data_dir / "chat.db"
    avatars_dir = data_dir / "uploads" / "avatars"
    images_dir = data_dir / "uploads" / "images"

    print(f"=== Phantom Chat Data Directory ===\n{data_dir}\n")
    a_cnt, a_bytes = dir_stats(avatars_dir)
    i_cnt, i_bytes = dir_stats(images_dir)
    print(f"Avatars : {a_cnt} files ({fmt_bytes(a_bytes)}) -> {avatars_dir}")
    print(f"Images  : {i_cnt} files ({fmt_bytes(i_bytes)}) -> {images_dir}")

    if not db_path.exists():
        print(f"\n[Info] Database not created yet: {db_path}")
        print("Start the backend server once (backend\\run_server.ps1) to initialize chat.db.")
        return

    print(f"SQLite  : {fmt_bytes(db_path.stat().st_size)} -> {db_path}\n")

    conn = sqlite3.connect(f"file:{db_path}?mode=ro", uri=True)
    conn.row_factory = sqlite3.Row
    try:
        users = conn.execute(
            "SELECT id, username, nickname, avatar_url, created_at FROM users ORDER BY id ASC"
        ).fetchall()
        print(f"=== Registered Users ({len(users)}) ===")
        if not users:
            print("(none)")
        for u in users:
            print(
                f"#{u['id']:>3} | @{u['username']:<16} | {u['nickname']:<14} | "
                f"avatar={u['avatar_url'] or '-'} | joined={fmt_ts(u['created_at'])}"
            )

        sessions = conn.execute(
            """
            SELECT s.user_id, u.username, u.nickname, COUNT(*) AS cnt, MAX(s.created_at) AS last_at
            FROM sessions s
            JOIN users u ON u.id = s.user_id
            GROUP BY s.user_id
            ORDER BY last_at DESC
            """
        ).fetchall()
        print(f"\n=== Active Login Sessions ({sum(r['cnt'] for r in sessions)} tokens) ===")
        if not sessions:
            print("(none)")
        for s in sessions:
            print(
                f"user#{s['user_id']:>3} (@{s['username']} / {s['nickname']}): "
                f"{s['cnt']} active token(s), latest={fmt_ts(s['last_at'])}"
            )

        total_msgs = conn.execute("SELECT COUNT(*) FROM messages").fetchone()[0]
        rows = conn.execute(
            """
            SELECT m.id, u.nickname, m.msg_type, m.content, m.image_url, m.created_at
            FROM messages m
            JOIN users u ON u.id = m.user_id
            ORDER BY m.id DESC
            LIMIT ?
            """,
            (max(1, args.limit),),
        ).fetchall()
        print(f"\n=== Recent Messages (showing {len(rows)} / total {total_msgs}) ===")
        if not rows:
            print("(none)")
        for m in reversed(rows):
            body = m["content"] if m["msg_type"] == "text" else f"[IMAGE {m['image_url']}] {m['content']}".strip()
            print(f"#{m['id']:>4} [{fmt_ts(m['created_at'])}] {m['nickname']}: {body}")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
