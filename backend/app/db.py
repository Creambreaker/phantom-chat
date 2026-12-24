from __future__ import annotations

import json
import sqlite3
import time
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator


def now_ms() -> int:
    return int(time.time() * 1000)


_MESSAGE_SELECT_SQL = """
SELECT
    m.*,
    u.username,
    u.nickname,
    u.avatar_url,
    u.role,
    r.id          AS reply_id,
    r.user_id     AS reply_user_id,
    ru.nickname   AS reply_nickname,
    r.msg_type    AS reply_msg_type,
    r.content     AS reply_content,
    r.thumb_url   AS reply_thumb_url,
    r.recalled_at AS reply_recalled_at
FROM messages m
JOIN users u ON u.id = m.user_id
LEFT JOIN messages r ON r.id = m.reply_to_id
LEFT JOIN users ru ON ru.id = r.user_id
"""


class ChatDB:
    def __init__(self, db_path: Path) -> None:
        self.db_path = db_path
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.init_schema()

    @contextmanager
    def _connect(self) -> Iterator[sqlite3.Connection]:
        conn = sqlite3.connect(str(self.db_path), timeout=15.0)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA journal_mode=WAL;")
        conn.execute("PRAGMA foreign_keys=ON;")
        try:
            yield conn
            conn.commit()
        except Exception:
            conn.rollback()
            raise
        finally:
            conn.close()

    @staticmethod
    def _ensure_columns(
        conn: sqlite3.Connection,
        table: str,
        columns: list[tuple[str, str]],
    ) -> None:
        existing = {
            row["name"]
            for row in conn.execute(f"PRAGMA table_info({table})").fetchall()
        }
        for col_name, col_def in columns:
            if col_name not in existing:
                conn.execute(f"ALTER TABLE {table} ADD COLUMN {col_name} {col_def}")

    def init_schema(self) -> None:
        with self._connect() as conn:
            conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS users (
                    id            INTEGER PRIMARY KEY AUTOINCREMENT,
                    username      TEXT NOT NULL UNIQUE,
                    password_hash TEXT NOT NULL,
                    nickname      TEXT NOT NULL,
                    avatar_url    TEXT NOT NULL DEFAULT '',
                    role          TEXT NOT NULL DEFAULT 'member',
                    is_banned     INTEGER NOT NULL DEFAULT 0,
                    created_at    INTEGER NOT NULL
                );

                CREATE TABLE IF NOT EXISTS sessions (
                    token      TEXT PRIMARY KEY,
                    user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    created_at INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_sessions_user_id ON sessions(user_id);

                CREATE TABLE IF NOT EXISTS messages (
                    id            INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id       INTEGER NOT NULL REFERENCES users(id),
                    msg_type      TEXT NOT NULL CHECK (msg_type IN ('text', 'image')),
                    content       TEXT NOT NULL DEFAULT '',
                    image_url     TEXT NOT NULL DEFAULT '',
                    thumb_url     TEXT NOT NULL DEFAULT '',
                    image_w       INTEGER NOT NULL DEFAULT 0,
                    image_h       INTEGER NOT NULL DEFAULT 0,
                    reply_to_id   INTEGER REFERENCES messages(id) ON DELETE SET NULL,
                    mentions_json TEXT NOT NULL DEFAULT '[]',
                    recalled_at   INTEGER,
                    created_at    INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS idx_messages_id_desc ON messages(id DESC);
                CREATE INDEX IF NOT EXISTS idx_messages_created_at ON messages(created_at);

                CREATE TABLE IF NOT EXISTS app_settings (
                    key   TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                );
                """
            )
            self._ensure_columns(
                conn,
                "users",
                [
                    ("role", "TEXT NOT NULL DEFAULT 'member'"),
                    ("is_banned", "INTEGER NOT NULL DEFAULT 0"),
                ],
            )
            self._ensure_columns(
                conn,
                "messages",
                [
                    ("reply_to_id", "INTEGER REFERENCES messages(id) ON DELETE SET NULL"),
                    ("mentions_json", "TEXT NOT NULL DEFAULT '[]'"),
                    ("recalled_at", "INTEGER"),
                ],
            )

    @staticmethod
    def _public_user(row: sqlite3.Row) -> dict[str, Any]:
        return {
            "id": row["id"],
            "username": row["username"],
            "nickname": row["nickname"],
            "avatar_url": row["avatar_url"],
            "role": row["role"],
            "is_banned": bool(row["is_banned"]),
            "created_at": row["created_at"],
        }

    @staticmethod
    def _message_dict(row: sqlite3.Row) -> dict[str, Any]:
        recalled_at = row["recalled_at"]
        is_recalled = recalled_at is not None

        if is_recalled:
            content = ""
            image_url = ""
            thumb_url = ""
            image_w = 0
            image_h = 0
            mentions: list[int] = []
        else:
            content = row["content"]
            image_url = row["image_url"]
            thumb_url = row["thumb_url"]
            image_w = row["image_w"]
            image_h = row["image_h"]
            try:
                parsed = json.loads(row["mentions_json"] or "[]")
                mentions = [int(x) for x in parsed if isinstance(x, int)]
            except (ValueError, TypeError):
                mentions = []

        reply_to: dict[str, Any] | None = None
        if row["reply_to_id"] is not None and row["reply_id"] is not None:
            reply_recalled = row["reply_recalled_at"] is not None
            raw_reply_content = "" if reply_recalled else (row["reply_content"] or "")
            reply_to = {
                "id": row["reply_id"],
                "user_id": row["reply_user_id"],
                "nickname": row["reply_nickname"] or "",
                "msg_type": row["reply_msg_type"],
                "content": raw_reply_content[:120],
                "thumb_url": "" if reply_recalled else (row["reply_thumb_url"] or ""),
                "recalled_at": row["reply_recalled_at"],
            }

        return {
            "id": row["id"],
            "user_id": row["user_id"],
            "username": row["username"],
            "nickname": row["nickname"],
            "avatar_url": row["avatar_url"],
            "role": row["role"],
            "msg_type": row["msg_type"],
            "content": content,
            "image_url": image_url,
            "thumb_url": thumb_url,
            "image_w": image_w,
            "image_h": image_h,
            "reply_to_id": row["reply_to_id"],
            "reply_to": reply_to,
            "mentions": mentions,
            "recalled_at": recalled_at,
            "created_at": row["created_at"],
        }

    # --- Settings ---

    def seed_setting(self, key: str, value: str) -> None:
        with self._connect() as conn:
            conn.execute(
                "INSERT OR IGNORE INTO app_settings (key, value) VALUES (?, ?)",
                (key, value),
            )

    def get_setting(self, key: str, default: str = "") -> str:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT value FROM app_settings WHERE key = ?",
                (key,),
            ).fetchone()
            return str(row["value"]) if row is not None else default

    def set_setting(self, key: str, value: str) -> None:
        with self._connect() as conn:
            conn.execute(
                """
                INSERT INTO app_settings (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """,
                (key, value),
            )

    # --- Users ---

    def has_admin(self) -> bool:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT 1 FROM users WHERE role = 'admin' LIMIT 1"
            ).fetchone()
            return row is not None

    def ensure_admin_account(
        self,
        username: str,
        password_hash: str,
        nickname: str,
    ) -> dict[str, Any]:
        with self._connect() as conn:
            existing_admin = conn.execute(
                "SELECT * FROM users WHERE role = 'admin' LIMIT 1"
            ).fetchone()
            if existing_admin is not None:
                return self._public_user(existing_admin)

            existing_user = conn.execute(
                "SELECT * FROM users WHERE username = ?",
                (username,),
            ).fetchone()
            if existing_user is not None:
                conn.execute(
                    "UPDATE users SET role = 'admin', is_banned = 0 WHERE id = ?",
                    (existing_user["id"],),
                )
                row = conn.execute(
                    "SELECT * FROM users WHERE id = ?",
                    (existing_user["id"],),
                ).fetchone()
                assert row is not None
                return self._public_user(row)

            ts = now_ms()
            cur = conn.execute(
                """
                INSERT INTO users (username, password_hash, nickname, avatar_url, role, is_banned, created_at)
                VALUES (?, ?, ?, '', 'admin', 0, ?)
                """,
                (username, password_hash, nickname, ts),
            )
            row = conn.execute(
                "SELECT * FROM users WHERE id = ?",
                (cur.lastrowid,),
            ).fetchone()
            assert row is not None
            return self._public_user(row)

    def create_user(self, username: str, password_hash: str, nickname: str) -> dict[str, Any]:
        ts = now_ms()
        with self._connect() as conn:
            cur = conn.execute(
                """
                INSERT INTO users (username, password_hash, nickname, avatar_url, role, is_banned, created_at)
                VALUES (?, ?, ?, '', 'member', 0, ?)
                """,
                (username, password_hash, nickname, ts),
            )
            user_id = cur.lastrowid
            row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            assert row is not None
            return self._public_user(row)

    def get_user_auth_by_username(self, username: str) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT * FROM users WHERE username = ?",
                (username,),
            ).fetchone()
            if row is None:
                return None
            data = self._public_user(row)
            data["password_hash"] = row["password_hash"]
            return data

    def get_user_auth_by_id(self, user_id: int) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute(
                "SELECT * FROM users WHERE id = ?",
                (user_id,),
            ).fetchone()
            if row is None:
                return None
            data = self._public_user(row)
            data["password_hash"] = row["password_hash"]
            return data

    def get_user_by_id(self, user_id: int) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            return self._public_user(row) if row is not None else None

    def get_users_by_ids(self, user_ids: list[int]) -> list[dict[str, Any]]:
        if not user_ids:
            return []
        placeholders = ",".join("?" for _ in user_ids)
        with self._connect() as conn:
            rows = conn.execute(
                f"SELECT * FROM users WHERE id IN ({placeholders}) ORDER BY nickname COLLATE NOCASE ASC",
                tuple(user_ids),
            ).fetchall()
            return [self._public_user(r) for r in rows]

    def list_all_members(self) -> list[dict[str, Any]]:
        with self._connect() as conn:
            rows = conn.execute(
                "SELECT * FROM users WHERE is_banned = 0 ORDER BY nickname COLLATE NOCASE ASC, id ASC"
            ).fetchall()
            return [self._public_user(r) for r in rows]

    def list_users_admin(self) -> list[dict[str, Any]]:
        with self._connect() as conn:
            rows = conn.execute(
                """
                SELECT
                    u.*,
                    (SELECT COUNT(*) FROM sessions s WHERE s.user_id = u.id) AS active_sessions,
                    (SELECT COUNT(*) FROM messages m WHERE m.user_id = u.id) AS message_count
                FROM users u
                ORDER BY CASE WHEN u.role = 'admin' THEN 0 ELSE 1 END, u.id ASC
                """
            ).fetchall()
            result: list[dict[str, Any]] = []
            for r in rows:
                item = self._public_user(r)
                item["active_sessions"] = int(r["active_sessions"])
                item["message_count"] = int(r["message_count"])
                result.append(item)
            return result

    def update_user_profile(
        self,
        user_id: int,
        *,
        nickname: str | None = None,
        avatar_url: str | None = None,
    ) -> dict[str, Any]:
        fields: list[str] = []
        values: list[Any] = []
        if nickname is not None:
            fields.append("nickname = ?")
            values.append(nickname)
        if avatar_url is not None:
            fields.append("avatar_url = ?")
            values.append(avatar_url)

        with self._connect() as conn:
            if fields:
                values.append(user_id)
                conn.execute(
                    f"UPDATE users SET {', '.join(fields)} WHERE id = ?",
                    tuple(values),
                )
            row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            if row is None:
                raise KeyError(f"User {user_id} not found")
            return self._public_user(row)

    def update_user_password(
        self,
        user_id: int,
        password_hash: str,
        keep_token: str | None = None,
    ) -> None:
        with self._connect() as conn:
            conn.execute(
                "UPDATE users SET password_hash = ? WHERE id = ?",
                (password_hash, user_id),
            )
            if keep_token is not None:
                conn.execute(
                    "DELETE FROM sessions WHERE user_id = ? AND token != ?",
                    (user_id, keep_token),
                )
            else:
                conn.execute(
                    "DELETE FROM sessions WHERE user_id = ?",
                    (user_id,),
                )

    def admin_update_user(
        self,
        user_id: int,
        *,
        username: str | None = None,
        nickname: str | None = None,
        password_hash: str | None = None,
        is_banned: bool | None = None,
    ) -> dict[str, Any] | None:
        fields: list[str] = []
        values: list[Any] = []
        if username is not None:
            fields.append("username = ?")
            values.append(username)
        if nickname is not None:
            fields.append("nickname = ?")
            values.append(nickname)
        if password_hash is not None:
            fields.append("password_hash = ?")
            values.append(password_hash)
        if is_banned is not None:
            fields.append("is_banned = ?")
            values.append(1 if is_banned else 0)

        with self._connect() as conn:
            existing = conn.execute(
                "SELECT id FROM users WHERE id = ?",
                (user_id,),
            ).fetchone()
            if existing is None:
                return None

            if fields:
                values.append(user_id)
                conn.execute(
                    f"UPDATE users SET {', '.join(fields)} WHERE id = ?",
                    tuple(values),
                )

            if password_hash is not None or is_banned is True:
                conn.execute("DELETE FROM sessions WHERE user_id = ?", (user_id,))

            row = conn.execute("SELECT * FROM users WHERE id = ?", (user_id,)).fetchone()
            assert row is not None
            return self._public_user(row)

    def delete_user_and_collect_media(self, user_id: int) -> tuple[bool, list[str]]:
        with self._connect() as conn:
            user_row = conn.execute(
                "SELECT id, avatar_url FROM users WHERE id = ?",
                (user_id,),
            ).fetchone()
            if user_row is None:
                return False, []

            media_urls: list[str] = []
            if user_row["avatar_url"]:
                media_urls.append(str(user_row["avatar_url"]))

            msg_rows = conn.execute(
                "SELECT image_url, thumb_url FROM messages WHERE user_id = ?",
                (user_id,),
            ).fetchall()
            for mr in msg_rows:
                if mr["image_url"]:
                    media_urls.append(str(mr["image_url"]))
                if mr["thumb_url"]:
                    media_urls.append(str(mr["thumb_url"]))

            conn.execute(
                """
                UPDATE messages
                SET reply_to_id = NULL
                WHERE reply_to_id IN (SELECT id FROM messages WHERE user_id = ?)
                """,
                (user_id,),
            )
            conn.execute("DELETE FROM sessions WHERE user_id = ?", (user_id,))
            conn.execute("DELETE FROM messages WHERE user_id = ?", (user_id,))
            conn.execute("DELETE FROM users WHERE id = ?", (user_id,))
            return True, media_urls

    # --- Sessions ---

    def create_session(self, user_id: int, token: str) -> None:
        with self._connect() as conn:
            conn.execute(
                "INSERT INTO sessions (token, user_id, created_at) VALUES (?, ?, ?)",
                (token, user_id, now_ms()),
            )

    def get_user_by_token(self, token: str) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute(
                """
                SELECT u.*
                FROM sessions s
                JOIN users u ON u.id = s.user_id
                WHERE s.token = ?
                """,
                (token,),
            ).fetchone()
            return self._public_user(row) if row is not None else None

    def delete_session(self, token: str) -> None:
        with self._connect() as conn:
            conn.execute("DELETE FROM sessions WHERE token = ?", (token,))

    # --- Messages ---

    def create_message(
        self,
        user_id: int,
        msg_type: str,
        *,
        content: str = "",
        image_url: str = "",
        thumb_url: str = "",
        image_w: int = 0,
        image_h: int = 0,
        reply_to_id: int | None = None,
        mentions: list[int] | None = None,
    ) -> dict[str, Any]:
        ts = now_ms()
        mentions_json = json.dumps(mentions or [])
        with self._connect() as conn:
            cur = conn.execute(
                """
                INSERT INTO messages (
                    user_id, msg_type, content, image_url, thumb_url,
                    image_w, image_h, reply_to_id, mentions_json, recalled_at, created_at
                )
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                """,
                (
                    user_id,
                    msg_type,
                    content,
                    image_url,
                    thumb_url,
                    image_w,
                    image_h,
                    reply_to_id,
                    mentions_json,
                    ts,
                ),
            )
            msg_id = cur.lastrowid
            row = conn.execute(
                f"{_MESSAGE_SELECT_SQL} WHERE m.id = ?",
                (msg_id,),
            ).fetchone()
            assert row is not None
            return self._message_dict(row)

    def get_message_by_id(self, msg_id: int) -> dict[str, Any] | None:
        with self._connect() as conn:
            row = conn.execute(
                f"{_MESSAGE_SELECT_SQL} WHERE m.id = ?",
                (msg_id,),
            ).fetchone()
            return self._message_dict(row) if row is not None else None

    def recall_message(
        self,
        msg_id: int,
        recalled_at: int,
    ) -> tuple[dict[str, Any] | None, tuple[str, str]]:
        with self._connect() as conn:
            existing = conn.execute(
                "SELECT id, image_url, thumb_url, recalled_at FROM messages WHERE id = ?",
                (msg_id,),
            ).fetchone()
            if existing is None:
                return None, ("", "")

            old_media = ("", "")
            if existing["recalled_at"] is None:
                old_media = (
                    str(existing["image_url"] or ""),
                    str(existing["thumb_url"] or ""),
                )
                conn.execute(
                    """
                    UPDATE messages
                    SET recalled_at = ?,
                        content = '',
                        image_url = '',
                        thumb_url = '',
                        image_w = 0,
                        image_h = 0,
                        mentions_json = '[]'
                    WHERE id = ?
                    """,
                    (recalled_at, msg_id),
                )

            row = conn.execute(
                f"{_MESSAGE_SELECT_SQL} WHERE m.id = ?",
                (msg_id,),
            ).fetchone()
            assert row is not None
            return self._message_dict(row), old_media

    def list_messages(
        self,
        *,
        before_id: int | None = None,
        after_id: int | None = None,
        limit: int = 40,
    ) -> tuple[list[dict[str, Any]], bool]:
        limit = max(1, min(limit, 100))
        fetch_limit = limit + 1

        with self._connect() as conn:
            if before_id is not None and after_id is not None:
                rows = conn.execute(
                    f"""
                    {_MESSAGE_SELECT_SQL}
                    WHERE m.id < ? AND m.id > ?
                    ORDER BY m.id DESC
                    LIMIT ?
                    """,
                    (before_id, after_id, fetch_limit),
                ).fetchall()
                has_more = len(rows) > limit
                items = [self._message_dict(r) for r in reversed(rows[:limit])]
                return items, has_more

            if before_id is not None:
                rows = conn.execute(
                    f"""
                    {_MESSAGE_SELECT_SQL}
                    WHERE m.id < ?
                    ORDER BY m.id DESC
                    LIMIT ?
                    """,
                    (before_id, fetch_limit),
                ).fetchall()
                has_more = len(rows) > limit
                items = [self._message_dict(r) for r in reversed(rows[:limit])]
                return items, has_more

            if after_id is not None:
                rows = conn.execute(
                    f"""
                    {_MESSAGE_SELECT_SQL}
                    WHERE m.id > ?
                    ORDER BY m.id ASC
                    LIMIT ?
                    """,
                    (after_id, fetch_limit),
                ).fetchall()
                has_more = len(rows) > limit
                items = [self._message_dict(r) for r in rows[:limit]]
                return items, has_more

            rows = conn.execute(
                f"""
                {_MESSAGE_SELECT_SQL}
                ORDER BY m.id DESC
                LIMIT ?
                """,
                (fetch_limit,),
            ).fetchall()
            has_more = len(rows) > limit
            items = [self._message_dict(r) for r in reversed(rows[:limit])]
            return items, has_more

    # --- Storage & Maintenance ---

    def list_active_image_messages(
        self,
        *,
        older_than_ms: int | None = None,
        limit: int = 200,
    ) -> list[dict[str, Any]]:
        limit = max(1, min(limit, 1000))
        with self._connect() as conn:
            if older_than_ms is not None:
                rows = conn.execute(
                    """
                    SELECT id, image_url, thumb_url, created_at
                    FROM messages
                    WHERE msg_type = 'image'
                      AND (image_url != '' OR thumb_url != '')
                      AND created_at < ?
                    ORDER BY created_at ASC, id ASC
                    LIMIT ?
                    """,
                    (older_than_ms, limit),
                ).fetchall()
            else:
                rows = conn.execute(
                    """
                    SELECT id, image_url, thumb_url, created_at
                    FROM messages
                    WHERE msg_type = 'image'
                      AND (image_url != '' OR thumb_url != '')
                    ORDER BY created_at ASC, id ASC
                    LIMIT ?
                    """,
                    (limit,),
                ).fetchall()
            return [dict(r) for r in rows]

    def expire_message_media(self, msg_ids: list[int]) -> int:
        if not msg_ids:
            return 0
        updated = 0
        with self._connect() as conn:
            for i in range(0, len(msg_ids), 500):
                chunk = msg_ids[i : i + 500]
                placeholders = ",".join("?" for _ in chunk)
                cur = conn.execute(
                    f"""
                    UPDATE messages
                    SET image_url = '', thumb_url = '', image_w = 0, image_h = 0
                    WHERE id IN ({placeholders})
                      AND (image_url != '' OR thumb_url != '' OR image_w != 0 OR image_h != 0)
                    """,
                    tuple(chunk),
                )
                if cur.rowcount and cur.rowcount > 0:
                    updated += int(cur.rowcount)
        return updated

    def list_referenced_upload_urls(self) -> set[str]:
        urls: set[str] = set()
        with self._connect() as conn:
            for row in conn.execute(
                "SELECT avatar_url FROM users WHERE avatar_url != ''"
            ).fetchall():
                urls.add(str(row["avatar_url"]))
            for row in conn.execute(
                "SELECT image_url, thumb_url FROM messages WHERE image_url != '' OR thumb_url != ''"
            ).fetchall():
                if row["image_url"]:
                    urls.add(str(row["image_url"]))
                if row["thumb_url"]:
                    urls.add(str(row["thumb_url"]))
        return urls

    def delete_messages_older_than(
        self,
        cutoff_ms: int,
        *,
        batch_size: int = 500,
    ) -> tuple[int, list[str]]:
        batch_size = max(1, batch_size)
        deleted_count = 0
        media_urls: list[str] = []
        with self._connect() as conn:
            rows = conn.execute(
                "SELECT id, image_url, thumb_url FROM messages WHERE created_at < ? ORDER BY id ASC",
                (cutoff_ms,),
            ).fetchall()
            if not rows:
                return 0, []

            msg_ids: list[int] = []
            for row in rows:
                msg_ids.append(int(row["id"]))
                if row["image_url"]:
                    media_urls.append(str(row["image_url"]))
                if row["thumb_url"]:
                    media_urls.append(str(row["thumb_url"]))

            for i in range(0, len(msg_ids), batch_size):
                chunk = msg_ids[i : i + batch_size]
                placeholders = ",".join("?" for _ in chunk)
                conn.execute(
                    f"UPDATE messages SET reply_to_id = NULL WHERE reply_to_id IN ({placeholders})",
                    tuple(chunk),
                )
                cur = conn.execute(
                    f"DELETE FROM messages WHERE id IN ({placeholders})",
                    tuple(chunk),
                )
                if cur.rowcount and cur.rowcount > 0:
                    deleted_count += int(cur.rowcount)

        return deleted_count, media_urls

    def maintain_database(self, *, vacuum: bool = False) -> dict[str, int]:
        wal_path = Path(f"{self.db_path}-wal")
        shm_path = Path(f"{self.db_path}-shm")
        with self._connect() as conn:
            conn.execute("PRAGMA wal_checkpoint(TRUNCATE);")

        if vacuum:
            conn = sqlite3.connect(
                str(self.db_path),
                timeout=30.0,
                isolation_level=None,
            )
            try:
                conn.execute("PRAGMA wal_checkpoint(TRUNCATE);")
                conn.execute("VACUUM;")
                conn.execute("PRAGMA wal_checkpoint(TRUNCATE);")
            finally:
                conn.close()

        db_size_bytes = self.db_path.stat().st_size if self.db_path.exists() else 0
        wal_size_bytes = wal_path.stat().st_size if wal_path.exists() else 0
        shm_size_bytes = shm_path.stat().st_size if shm_path.exists() else 0
        return {
            "wal_checkpointed": 1,
            "vacuumed": 1 if vacuum else 0,
            "db_size_bytes": db_size_bytes,
            "wal_size_bytes": wal_size_bytes,
            "shm_size_bytes": shm_size_bytes,
        }

    # --- Stats ---

    def get_stats(self) -> dict[str, int]:
        with self._connect() as conn:
            user_count = int(conn.execute("SELECT COUNT(*) FROM users").fetchone()[0])
            banned_count = int(
                conn.execute("SELECT COUNT(*) FROM users WHERE is_banned = 1").fetchone()[0]
            )
            session_count = int(conn.execute("SELECT COUNT(*) FROM sessions").fetchone()[0])
            message_count = int(conn.execute("SELECT COUNT(*) FROM messages").fetchone()[0])
            return {
                "user_count": user_count,
                "banned_count": banned_count,
                "session_count": session_count,
                "message_count": message_count,
            }
