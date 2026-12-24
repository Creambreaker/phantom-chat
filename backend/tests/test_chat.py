from __future__ import annotations

import asyncio
import dataclasses
import io
import os
import random
import shutil
import sqlite3
import time
from pathlib import Path

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app.config import load_settings
from app.db import now_ms
from app.main import create_app
from app.media import delete_upload_url
from app.ws_manager import ConnectionManager


def make_test_image(width: int = 800, height: int = 600, color: tuple[int, int, int] = (230, 0, 18)) -> bytes:
    buf = io.BytesIO()
    img = Image.new("RGB", (width, height), color)
    img.save(buf, format="PNG")
    return buf.getvalue()


@pytest.fixture()
def client(tmp_path: Path) -> TestClient:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as c:
        yield c


def register_user(
    client: TestClient,
    username: str,
    password: str,
    nickname: str,
    invite_code: str = "",
) -> tuple[str, dict]:
    payload = {"username": username, "password": password, "nickname": nickname}
    if invite_code:
        payload["invite_code"] = invite_code
    resp = client.post("/api/auth/register", json=payload)
    assert resp.status_code == 201, resp.text
    body = resp.json()
    return body["token"], body["user"]


def login_user(client: TestClient, username: str, password: str) -> tuple[str, dict]:
    resp = client.post(
        "/api/auth/login",
        json={"username": username, "password": password},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    return body["token"], body["user"]


def auth_headers(token: str) -> dict[str, str]:
    return {"Authorization": f"Bearer {token}"}


def test_register_login_logout_and_duplicate(client: TestClient) -> None:
    token, user = register_user(client, "Joker_01", "secret123", "雨宫莲")
    assert user["username"] == "joker_01"
    assert user["nickname"] == "雨宫莲"

    # Duplicate username rejected
    dup = client.post(
        "/api/auth/register",
        json={"username": "joker_01", "password": "other", "nickname": "Dup"},
    )
    assert dup.status_code == 409

    # Wrong password rejected
    bad_login = client.post(
        "/api/auth/login",
        json={"username": "joker_01", "password": "wrong"},
    )
    assert bad_login.status_code == 401

    # Valid login works
    ok_login = client.post(
        "/api/auth/login",
        json={"username": "JOKER_01", "password": "secret123"},
    )
    assert ok_login.status_code == 200
    token2 = ok_login.json()["token"]

    # /api/me works with token
    me = client.get("/api/me", headers=auth_headers(token))
    assert me.status_code == 200
    assert me.json()["user"]["id"] == user["id"]

    # Logout invalidates only that session token
    out = client.post("/api/auth/logout", headers=auth_headers(token))
    assert out.status_code == 200
    assert client.get("/api/me", headers=auth_headers(token)).status_code == 401
    assert client.get("/api/me", headers=auth_headers(token2)).status_code == 200


def test_profile_and_avatar_upload(client: TestClient) -> None:
    token, _ = register_user(client, "skull", "pass1234", "龙司")

    # Update nickname
    res = client.patch(
        "/api/me/profile",
        headers=auth_headers(token),
        json={"nickname": "怪盗龙司"},
    )
    assert res.status_code == 200
    assert res.json()["user"]["nickname"] == "怪盗龙司"

    # Reject non-image upload
    bad = client.post(
        "/api/me/avatar",
        headers=auth_headers(token),
        files={"file": ("evil.txt", b"not an image", "text/plain")},
    )
    assert bad.status_code == 400

    # Valid avatar upload -> cropped 256x256 JPEG
    png = make_test_image(600, 300)
    up = client.post(
        "/api/me/avatar",
        headers=auth_headers(token),
        files={"file": ("avatar.png", png, "image/png")},
    )
    assert up.status_code == 200, up.text
    avatar_url = up.json()["user"]["avatar_url"]
    assert avatar_url.startswith("/uploads/avatars/")

    fetched = client.get(avatar_url)
    assert fetched.status_code == 200
    img = Image.open(io.BytesIO(fetched.content))
    assert img.size == (256, 256)


def test_messages_pagination_and_image_upload(client: TestClient) -> None:
    token, _ = register_user(client, "panther", "pass1234", "高卷杏")

    # Create 5 text messages via HTTP
    ids = []
    for i in range(1, 6):
        r = client.post(
            "/api/messages/text",
            headers=auth_headers(token),
            json={"content": f"消息 #{i}"},
        )
        assert r.status_code == 201
        ids.append(r.json()["message"]["id"])

    # Upload 1 chat image (larger than 1600 to verify resize + thumb)
    big_png = make_test_image(2000, 1000, (17, 17, 17))
    img_res = client.post(
        "/api/messages/image",
        headers=auth_headers(token),
        files={"file": ("photo.png", big_png, "image/png")},
        data={"caption": "测试截图"},
    )
    assert img_res.status_code == 201, img_res.text
    img_msg = img_res.json()["message"]
    assert img_msg["msg_type"] == "image"
    assert img_msg["content"] == "测试截图"
    assert img_msg["image_w"] == 1600
    assert img_msg["image_h"] == 800
    assert client.get(img_msg["image_url"]).status_code == 200
    thumb_resp = client.get(img_msg["thumb_url"])
    assert thumb_resp.status_code == 200
    thumb_img = Image.open(io.BytesIO(thumb_resp.content))
    assert max(thumb_img.size) == 480

    # Latest 3 messages
    page1 = client.get("/api/messages?limit=3", headers=auth_headers(token)).json()
    assert len(page1["messages"]) == 3
    assert page1["has_more"] is True
    assert [m["id"] for m in page1["messages"]] == [ids[3], ids[4], img_msg["id"]]

    # Earlier page using before_id
    page2 = client.get(
        f"/api/messages?before_id={ids[3]}&limit=10",
        headers=auth_headers(token),
    ).json()
    assert [m["id"] for m in page2["messages"]] == [ids[0], ids[1], ids[2]]
    assert page2["has_more"] is False

    # Client clear-history boundary: after_id + before_id combined
    cleared_after = ids[1]  # user cleared up to message #2
    bounded = client.get(
        f"/api/messages?after_id={cleared_after}&before_id={img_msg['id']}&limit=10",
        headers=auth_headers(token),
    ).json()
    assert [m["id"] for m in bounded["messages"]] == [ids[2], ids[3], ids[4]]
    assert bounded["has_more"] is False


def test_websocket_realtime_and_deduplicated_presence(client: TestClient) -> None:
    tok_a, user_a = register_user(client, "mona", "pass1234", "摩尔加纳")
    tok_b, user_b = register_user(client, "fox", "pass1234", "喜多川祐介")

    with client.websocket_connect(f"/ws?token={tok_a}") as ws_a1:
        init_a = ws_a1.receive_json()
        assert init_a["type"] == "init"
        assert init_a["online_count"] == 1
        pres_a = ws_a1.receive_json()
        assert pres_a["type"] == "presence"
        assert pres_a["online_count"] == 1

        # Same user connects from a second device (e.g. phone + web)
        with client.websocket_connect(f"/ws?token={tok_a}") as ws_a2:
            init_a2 = ws_a2.receive_json()
            assert init_a2["online_count"] == 1
            ws_a1.receive_json()  # presence update
            ws_a2.receive_json()  # presence update

            # Second user connects
            with client.websocket_connect(f"/ws?token={tok_b}") as ws_b:
                init_b = ws_b.receive_json()
                assert init_b["online_count"] == 2
                pres_b = ws_b.receive_json()
                assert pres_b["online_count"] == 2
                ws_a1.receive_json()  # presence=2
                ws_a2.receive_json()  # presence=2

                # User B sends text over WebSocket -> both A devices & B receive it
                ws_b.send_json({"type": "send_text", "content": "Showtime!"})
                msg_on_a1 = ws_a1.receive_json()
                msg_on_a2 = ws_a2.receive_json()
                msg_on_b = ws_b.receive_json()
                assert msg_on_a1["type"] == "message"
                assert msg_on_a1["message"]["content"] == "Showtime!"
                assert msg_on_a1["message"]["user_id"] == user_b["id"]
                assert msg_on_a2["message"]["id"] == msg_on_a1["message"]["id"]
                assert msg_on_b["message"]["id"] == msg_on_a1["message"]["id"]

                # Ping/pong check
                ws_a1.send_json({"type": "ping"})
                pong = ws_a1.receive_json()
                assert pong["type"] == "pong"

        # After ws_b & ws_a2 closed, ws_a1 is still online -> online_count == 1
        online = client.get("/api/online", headers=auth_headers(tok_a)).json()
        assert online["online_count"] == 1
        assert [u["id"] for u in online["users"]] == [user_a["id"]]


def test_default_admin_seeding_and_no_duplication_after_rename(tmp_path: Path) -> None:
    data_dir = tmp_path / "data"
    settings = load_settings(data_dir=data_dir)
    app1 = create_app(settings)
    with TestClient(app1) as c1:
        tok, admin = login_user(c1, "0000", "0000")
        assert admin["username"] == "0000"
        assert admin["nickname"] == "KING"
        assert admin["role"] == "admin"
        assert admin["is_banned"] is False

        # Admin renames own username
        upd = c1.patch(
            f"/api/admin/users/{admin['id']}",
            headers=auth_headers(tok),
            json={"username": "king_boss", "nickname": "大王"},
        )
        assert upd.status_code == 200, upd.text
        assert upd.json()["user"]["username"] == "king_boss"

    # Restart app with same DB -> should NOT create a duplicate '0000' admin
    app2 = create_app(settings)
    with TestClient(app2) as c2:
        tok2, admin2 = login_user(c2, "king_boss", "0000")
        assert admin2["role"] == "admin"
        assert admin2["nickname"] == "大王"
        users = c2.get("/api/admin/users", headers=auth_headers(tok2)).json()["users"]
        admins = [u for u in users if u["role"] == "admin"]
        assert len(admins) == 1
        assert admins[0]["username"] == "king_boss"
        # '0000' should not exist anymore
        assert c2.post("/api/auth/login", json={"username": "0000", "password": "0000"}).status_code == 401


def test_legacy_db_auto_migration(tmp_path: Path) -> None:
    data_dir = tmp_path / "legacy_data"
    data_dir.mkdir(parents=True, exist_ok=True)
    db_path = data_dir / "chat.db"

    # Create v1 schema without role/is_banned/reply_to_id/mentions_json/recalled_at/app_settings
    conn = sqlite3.connect(str(db_path))
    conn.executescript(
        """
        CREATE TABLE users (
            id            INTEGER PRIMARY KEY AUTOINCREMENT,
            username      TEXT NOT NULL UNIQUE,
            password_hash TEXT NOT NULL,
            nickname      TEXT NOT NULL,
            avatar_url    TEXT NOT NULL DEFAULT '',
            created_at    INTEGER NOT NULL
        );
        CREATE TABLE sessions (
            token      TEXT PRIMARY KEY,
            user_id    INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            created_at INTEGER NOT NULL
        );
        CREATE TABLE messages (
            id          INTEGER PRIMARY KEY AUTOINCREMENT,
            user_id     INTEGER NOT NULL REFERENCES users(id),
            msg_type    TEXT NOT NULL CHECK (msg_type IN ('text', 'image')),
            content     TEXT NOT NULL DEFAULT '',
            image_url   TEXT NOT NULL DEFAULT '',
            thumb_url   TEXT NOT NULL DEFAULT '',
            image_w     INTEGER NOT NULL DEFAULT 0,
            image_h     INTEGER NOT NULL DEFAULT 0,
            created_at  INTEGER NOT NULL
        );
        INSERT INTO users (username, password_hash, nickname, avatar_url, created_at)
        VALUES ('olduser', 'pbkdf2_sha256$120000$aa$bb', '老用户', '', 1700000000000);
        INSERT INTO messages (user_id, msg_type, content, created_at)
        VALUES (1, 'text', '历史消息', 1700000001000);
        """
    )
    conn.commit()
    conn.close()

    settings = load_settings(data_dir=data_dir)
    app = create_app(settings)
    with TestClient(app) as c:
        tok, admin = login_user(c, "0000", "0000")
        assert admin["role"] == "admin"
        msgs = c.get("/api/messages", headers=auth_headers(tok)).json()["messages"]
        assert len(msgs) == 1
        assert msgs[0]["content"] == "历史消息"
        assert msgs[0]["role"] == "member"
        assert msgs[0]["reply_to"] is None
        assert msgs[0]["mentions"] == []
        assert msgs[0]["recalled_at"] is None


def test_invite_code_toggle_and_registration_enforcement(client: TestClient) -> None:
    admin_tok, _ = login_user(client, "0000", "0000")

    # Initially invite_required is False
    cfg = client.get("/api/config").json()
    assert cfg["invite_required"] is False
    assert cfg["recall_window_seconds"] == 120

    # Enable invite code via admin settings
    put_res = client.put(
        "/api/admin/settings",
        headers=auth_headers(admin_tok),
        json={"invite_code": "PHANTOM2026"},
    )
    assert put_res.status_code == 200
    assert put_res.json()["invite_code"] == "PHANTOM2026"
    assert put_res.json()["invite_required"] is True

    assert client.get("/api/config").json()["invite_required"] is True

    # Missing or wrong invite code -> 403
    r_missing = client.post(
        "/api/auth/register",
        json={"username": "noinvite", "password": "pass1234", "nickname": "无码"},
    )
    assert r_missing.status_code == 403

    r_wrong = client.post(
        "/api/auth/register",
        json={
            "username": "wronginv",
            "password": "pass1234",
            "nickname": "错码",
            "invite_code": "WRONG",
        },
    )
    assert r_wrong.status_code == 403

    # Valid invite code -> 201
    tok_ok, user_ok = register_user(
        client, "queen", "pass1234", "新岛真", invite_code="PHANTOM2026"
    )
    assert user_ok["username"] == "queen"

    # Non-admin cannot view or edit admin settings
    assert client.get("/api/admin/settings", headers=auth_headers(tok_ok)).status_code == 403
    assert (
        client.put(
            "/api/admin/settings",
            headers=auth_headers(tok_ok),
            json={"invite_code": ""},
        ).status_code
        == 403
    )

    # Disable invite code -> open registration works again
    off = client.put(
        "/api/admin/settings",
        headers=auth_headers(admin_tok),
        json={"invite_code": "   "},
    )
    assert off.status_code == 200
    assert off.json()["invite_required"] is False
    _, u2 = register_user(client, "noir", "pass1234", "奥村春")
    assert u2["username"] == "noir"


def test_reply_mentions_and_recall(tmp_path: Path) -> None:
    settings = dataclasses.replace(load_settings(data_dir=tmp_path / "data"), recall_window_seconds=120)
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, admin_user = login_user(client, "0000", "0000")
        tok_a, user_a = register_user(client, "joker", "pass1234", "雨宫莲")
        tok_b, user_b = register_user(client, "oracle", "pass1234", "佐仓双叶")

        # Members endpoint
        members_resp = client.get("/api/members", headers=auth_headers(tok_a))
        assert members_resp.status_code == 200
        member_ids = {m["id"] for m in members_resp.json()["members"]}
        assert {admin_user["id"], user_a["id"], user_b["id"]}.issubset(member_ids)

        # Send long original message
        long_text = "A" * 160
        m1 = client.post(
            "/api/messages/text",
            headers=auth_headers(tok_a),
            json={"content": long_text},
        ).json()["message"]

        # Reply with @username, @nickname, explicit mention, and email (ignored)
        m2_resp = client.post(
            "/api/messages/text",
            headers=auth_headers(tok_b),
            json={
                "content": "回复 @雨宫莲 和 @0000，不是邮箱 foo@joker.com",
                "reply_to_id": m1["id"],
                "mentions": [user_a["id"], 999999],
            },
        )
        assert m2_resp.status_code == 201, m2_resp.text
        m2 = m2_resp.json()["message"]
        assert m2["reply_to_id"] == m1["id"]
        assert m2["reply_to"] is not None
        assert m2["reply_to"]["id"] == m1["id"]
        assert m2["reply_to"]["nickname"] == "雨宫莲"
        assert len(m2["reply_to"]["content"]) == 120
        assert set(m2["mentions"]) == {user_a["id"], admin_user["id"]}

        # Reply via WebSocket + init includes server_time_ms
        with client.websocket_connect(f"/ws?token={tok_a}") as ws_a:
            init_pkt = ws_a.receive_json()
            assert init_pkt["type"] == "init"
            assert isinstance(init_pkt["server_time_ms"], int)
            ws_a.receive_json()  # presence

            ws_a.send_json(
                {
                    "type": "send_text",
                    "content": "收到 @oracle",
                    "reply_to_id": m2["id"],
                }
            )
            ws_msg = ws_a.receive_json()
            assert ws_msg["type"] == "message"
            assert ws_msg["message"]["reply_to_id"] == m2["id"]
            assert ws_msg["message"]["mentions"] == [user_b["id"]]

            # Upload image message replying to m1
            img_msg = client.post(
                "/api/messages/image",
                headers=auth_headers(tok_a),
                files={"file": ("shot.png", make_test_image(400, 300), "image/png")},
                data={"caption": "截图", "reply_to_id": str(m1["id"])},
            ).json()["message"]
            assert img_msg["reply_to_id"] == m1["id"]
            ws_a.receive_json()  # image message broadcast

            img_file = settings.image_dir / Path(img_msg["image_url"]).name
            thumb_file = settings.image_dir / Path(img_msg["thumb_url"]).name
            assert img_file.exists() and thumb_file.exists()

            # Non-owner normal user cannot recall user_a's message
            assert (
                client.post(
                    f"/api/messages/{img_msg['id']}/recall",
                    headers=auth_headers(tok_b),
                ).status_code
                == 403
            )

            # Owner recalls image message within window -> files deleted, redacted, WS notified
            rec = client.post(
                f"/api/messages/{img_msg['id']}/recall",
                headers=auth_headers(tok_a),
            )
            assert rec.status_code == 200, rec.text
            rec_msg = rec.json()["message"]
            assert rec_msg["recalled_at"] is not None
            assert rec_msg["content"] == ""
            assert rec_msg["image_url"] == ""
            assert rec_msg["thumb_url"] == ""
            assert rec_msg["image_w"] == 0
            assert rec_msg["image_h"] == 0
            assert not img_file.exists()
            assert not thumb_file.exists()

            ws_rec = ws_a.receive_json()
            assert ws_rec["type"] == "message_recalled"
            assert ws_rec["message_id"] == img_msg["id"]

            # Idempotent second recall returns 200
            rec_again = client.post(
                f"/api/messages/{img_msg['id']}/recall",
                headers=auth_headers(tok_a),
            )
            assert rec_again.status_code == 200
            assert rec_again.json()["message"]["recalled_at"] == rec_msg["recalled_at"]

        # Simulate expired message (> recall_window_seconds ago)
        expired_ts = now_ms() - 300_000
        with app.state.db._connect() as conn:
            conn.execute("UPDATE messages SET created_at = ? WHERE id = ?", (expired_ts, m1["id"]))

        # Owner cannot recall expired message
        assert (
            client.post(
                f"/api/messages/{m1['id']}/recall",
                headers=auth_headers(tok_a),
            ).status_code
            == 403
        )

        # Admin CAN recall expired message anytime
        admin_rec = client.post(
            f"/api/messages/{m1['id']}/recall",
            headers=auth_headers(admin_tok),
        )
        assert admin_rec.status_code == 200
        assert admin_rec.json()["message"]["recalled_at"] is not None
        assert admin_rec.json()["message"]["content"] == ""

        # m2's reply_to now shows m1 as recalled with empty snippet
        fetched_m2 = app.state.db.get_message_by_id(m2["id"])
        assert fetched_m2 is not None
        assert fetched_m2["reply_to"]["recalled_at"] is not None
        assert fetched_m2["reply_to"]["content"] == ""


def test_orphan_avatar_cleanup_and_path_traversal_guard(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        tok, _ = register_user(client, "crow", "pass1234", "明智吾郎")

        up1 = client.post(
            "/api/me/avatar",
            headers=auth_headers(tok),
            files={"file": ("a1.png", make_test_image(300, 300), "image/png")},
        )
        assert up1.status_code == 200
        url1 = up1.json()["user"]["avatar_url"]
        file1 = settings.avatar_dir / Path(url1).name
        assert file1.exists()

        up2 = client.post(
            "/api/me/avatar",
            headers=auth_headers(tok),
            files={"file": ("a2.png", make_test_image(300, 300, (0, 200, 0)), "image/png")},
        )
        assert up2.status_code == 200
        url2 = up2.json()["user"]["avatar_url"]
        file2 = settings.avatar_dir / Path(url2).name
        assert file2.exists()
        assert not file1.exists()

        # Path traversal guard must never delete files outside uploads
        outside = settings.data_dir / "chat.db"
        assert outside.exists()
        delete_upload_url("/uploads/avatars/../../chat.db", settings)
        delete_upload_url("/uploads/../chat.db", settings)
        assert outside.exists()


def test_user_password_change_invalidates_other_sessions(client: TestClient) -> None:
    tok1, _ = register_user(client, "violet", "oldpass1", "芳泽霞")
    tok2, _ = login_user(client, "violet", "oldpass1")

    # Wrong old password rejected
    bad = client.patch(
        "/api/me/password",
        headers=auth_headers(tok1),
        json={"old_password": "wrong", "new_password": "newpass2"},
    )
    assert bad.status_code == 400

    # Valid password change keeps tok1 and revokes tok2
    ok = client.patch(
        "/api/me/password",
        headers=auth_headers(tok1),
        json={"old_password": "oldpass1", "new_password": "newpass2"},
    )
    assert ok.status_code == 200
    assert client.get("/api/me", headers=auth_headers(tok1)).status_code == 200
    assert client.get("/api/me", headers=auth_headers(tok2)).status_code == 401

    # Old password fails, new password works
    assert client.post("/api/auth/login", json={"username": "violet", "password": "oldpass1"}).status_code == 401
    tok3, _ = login_user(client, "violet", "newpass2")
    assert tok3


def test_admin_user_management_and_stats(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, admin_user = login_user(client, "0000", "0000")
        tok_u1, u1 = register_user(client, "ryuji", "pass1234", "坂本龙司")
        tok_u2, u2 = register_user(client, "ann", "pass1234", "高卷杏")

        # u1 uploads avatar and sends text + image
        av = client.post(
            "/api/me/avatar",
            headers=auth_headers(tok_u1),
            files={"file": ("av.png", make_test_image(200, 200), "image/png")},
        ).json()["user"]["avatar_url"]
        m_u1 = client.post(
            "/api/messages/text",
            headers=auth_headers(tok_u1),
            json={"content": "u1 text"},
        ).json()["message"]
        img_u1 = client.post(
            "/api/messages/image",
            headers=auth_headers(tok_u1),
            files={"file": ("p.png", make_test_image(400, 400), "image/png")},
        ).json()["message"]
        # u2 replies to u1's message (tests FK nulling on user delete)
        m_u2_reply = client.post(
            "/api/messages/text",
            headers=auth_headers(tok_u2),
            json={"content": "reply to u1", "reply_to_id": m_u1["id"]},
        ).json()["message"]

        # Admin list users includes session & message counts
        listing = client.get("/api/admin/users", headers=auth_headers(admin_tok)).json()["users"]
        u1_entry = next(u for u in listing if u["id"] == u1["id"])
        assert u1_entry["active_sessions"] == 1
        assert u1_entry["message_count"] == 2

        # Admin stats endpoint
        stats = client.get("/api/admin/stats", headers=auth_headers(admin_tok)).json()
        assert stats["user_count"] == 3
        assert stats["banned_count"] == 0
        assert stats["message_count"] == 3
        assert stats["avatar_count"] == 1
        assert stats["image_count"] == 2  # full + thumb
        assert stats["db_size_bytes"] > 0
        assert stats["upload_total_bytes"] > 0

        # Cannot ban or delete self
        assert (
            client.patch(
                f"/api/admin/users/{admin_user['id']}",
                headers=auth_headers(admin_tok),
                json={"is_banned": True},
            ).status_code
            == 400
        )
        assert (
            client.delete(
                f"/api/admin/users/{admin_user['id']}",
                headers=auth_headers(admin_tok),
            ).status_code
            == 400
        )

        # Username conflict -> 409
        assert (
            client.patch(
                f"/api/admin/users/{u1['id']}",
                headers=auth_headers(admin_tok),
                json={"username": "ann"},
            ).status_code
            == 409
        )

        # Admin updates u1 username, nickname, password -> old session & old password revoked
        upd = client.patch(
            f"/api/admin/users/{u1['id']}",
            headers=auth_headers(admin_tok),
            json={"username": "skull_king", "nickname": "龙司改", "password": "reset999"},
        )
        assert upd.status_code == 200
        assert upd.json()["user"]["username"] == "skull_king"
        assert client.get("/api/me", headers=auth_headers(tok_u1)).status_code == 401
        assert client.post("/api/auth/login", json={"username": "skull_king", "password": "pass1234"}).status_code == 401
        tok_u1_new, _ = login_user(client, "skull_king", "reset999")

        # Ban u1 -> login returns 403, token revoked
        ban_res = client.patch(
            f"/api/admin/users/{u1['id']}",
            headers=auth_headers(admin_tok),
            json={"is_banned": True},
        )
        assert ban_res.status_code == 200
        assert ban_res.json()["user"]["is_banned"] is True
        assert client.get("/api/me", headers=auth_headers(tok_u1_new)).status_code == 401
        assert client.post("/api/auth/login", json={"username": "skull_king", "password": "reset999"}).status_code == 403

        # Even if a session row exists for a banned user, get_current_user & WS reject with 403 / 4403
        app.state.db.create_session(u1["id"], "stale_banned_token")
        assert client.get("/api/me", headers=auth_headers("stale_banned_token")).status_code == 403
        with pytest.raises(Exception):
            with client.websocket_connect("/ws?token=stale_banned_token") as ws_banned:
                ws_banned.receive_json()

        # Delete u1 -> removes user, messages, sessions, media files, and nulls u2's reply_to_id
        av_path = settings.avatar_dir / Path(av).name
        img_path = settings.image_dir / Path(img_u1["image_url"]).name
        thumb_path = settings.image_dir / Path(img_u1["thumb_url"]).name
        assert av_path.exists() and img_path.exists() and thumb_path.exists()

        del_res = client.delete(
            f"/api/admin/users/{u1['id']}",
            headers=auth_headers(admin_tok),
        )
        assert del_res.status_code == 200
        assert del_res.json()["deleted_user_id"] == u1["id"]
        assert not av_path.exists()
        assert not img_path.exists()
        assert not thumb_path.exists()
        assert app.state.db.get_user_by_id(u1["id"]) is None

        # u2's reply message still exists with reply_to_id == None
        surviving = app.state.db.get_message_by_id(m_u2_reply["id"])
        assert surviving is not None
        assert surviving["reply_to_id"] is None
        assert surviving["reply_to"] is None


def test_rate_limiting_auth_and_messages(tmp_path: Path) -> None:
    settings = dataclasses.replace(
        load_settings(data_dir=tmp_path / "data"),
        rate_limit_auth_per_min=3,
        rate_limit_msg_per_min=2,
    )
    app = create_app(settings)
    with TestClient(app) as client:
        # 1st auth call: register
        tok, _ = register_user(client, "limiter", "pass1234", "限流测试")
        # 2nd & 3rd auth calls: login
        assert client.post("/api/auth/login", json={"username": "limiter", "password": "wrong"}).status_code == 401
        assert client.post("/api/auth/login", json={"username": "limiter", "password": "wrong"}).status_code == 401
        # 4th auth call -> 429
        r4 = client.post("/api/auth/login", json={"username": "limiter", "password": "pass1234"})
        assert r4.status_code == 429

        # Message rate limit: 2 allowed, 3rd returns 429
        assert (
            client.post("/api/messages/text", headers=auth_headers(tok), json={"content": "1"}).status_code
            == 201
        )
        assert (
            client.post("/api/messages/text", headers=auth_headers(tok), json={"content": "2"}).status_code
            == 201
        )
        assert (
            client.post("/api/messages/text", headers=auth_headers(tok), json={"content": "3"}).status_code
            == 429
        )

        # WebSocket send_text also enforces message rate limit
        with client.websocket_connect(f"/ws?token={tok}") as ws:
            ws.receive_json()  # init
            ws.receive_json()  # presence
            ws.send_json({"type": "send_text", "content": "ws blocked"})
            err = ws.receive_json()
            assert err["type"] == "error"
            assert "频繁" in err["detail"]


def test_ws_stale_socket_pruning() -> None:
    class FakeWebSocket:
        def __init__(self) -> None:
            self.accepted = False
            self.closed_code: int | None = None

        async def accept(self) -> None:
            self.accepted = True

        async def close(self, code: int = 1000) -> None:
            self.closed_code = code

    async def _run() -> None:
        mgr = ConnectionManager()
        ws_stale = FakeWebSocket()
        ws_fresh = FakeWebSocket()

        await mgr.connect(1, ws_stale)  # type: ignore[arg-type]
        await mgr.connect(2, ws_fresh)  # type: ignore[arg-type]

        # Backdate ws_stale activity beyond timeout
        mgr.last_activity[ws_stale] = time.monotonic() - 120.0  # type: ignore[index]

        pruned = await mgr.prune_stale_sockets(75.0)
        assert pruned is True
        assert ws_stale.closed_code == 4408
        assert ws_fresh.closed_code is None
        assert mgr.online_user_ids() == [2]

        # Second prune finds nothing stale
        pruned_again = await mgr.prune_stale_sockets(75.0)
        assert pruned_again is False

    asyncio.run(_run())


def test_rate_limit_ignores_spoofed_proxy_headers_by_default(tmp_path: Path) -> None:
    base = load_settings(data_dir=tmp_path / "data")
    cfg = dataclasses.replace(base, rate_limit_auth_per_min=2)
    assert cfg.trust_proxy_headers is False
    app = create_app(cfg)

    with TestClient(app) as client:
        for idx in range(2):
            resp = client.post(
                "/api/auth/login",
                json={"username": "nobody", "password": "wrong"},
                headers={
                    "X-Forwarded-For": f"203.0.113.{idx + 1}",
                    "X-Real-IP": f"198.51.100.{idx + 1}",
                },
            )
            assert resp.status_code == 401

        # 3rd request spoofs yet another IP but must still be rate-limited
        blocked = client.post(
            "/api/auth/login",
            json={"username": "nobody", "password": "wrong"},
            headers={
                "X-Forwarded-For": "203.0.113.99",
                "X-Real-IP": "198.51.100.99",
            },
        )
        assert blocked.status_code == 429


def test_trusted_proxy_headers_for_nginx_mode(tmp_path: Path) -> None:
    base = load_settings(data_dir=tmp_path / "data_trusted")
    cfg = dataclasses.replace(
        base,
        rate_limit_auth_per_min=1,
        trust_proxy_headers=True,
        trusted_proxy_ips=("testclient", "127.0.0.1"),
    )
    app = create_app(cfg)

    with TestClient(app) as client:
        # Client A uses its 1 allowed attempt
        r1 = client.post(
            "/api/auth/login",
            json={"username": "nobody", "password": "wrong"},
            headers={"X-Real-IP": "198.51.100.10"},
        )
        assert r1.status_code == 401

        # Client A 2nd attempt is rate-limited
        r2 = client.post(
            "/api/auth/login",
            json={"username": "nobody", "password": "wrong"},
            headers={"X-Real-IP": "198.51.100.10"},
        )
        assert r2.status_code == 429

        # Client B behind the same trusted Nginx gets an independent bucket
        r3 = client.post(
            "/api/auth/login",
            json={"username": "nobody", "password": "wrong"},
            headers={"X-Real-IP": "198.51.100.11"},
        )
        assert r3.status_code == 401

    # If direct peer is NOT in trusted_proxy_ips, spoofed headers are ignored
    cfg_untrusted = dataclasses.replace(
        load_settings(data_dir=tmp_path / "data_untrusted"),
        rate_limit_auth_per_min=1,
        trust_proxy_headers=True,
        trusted_proxy_ips=("10.0.0.1",),
    )
    with TestClient(create_app(cfg_untrusted)) as client:
        assert (
            client.post(
                "/api/auth/login",
                json={"username": "nobody", "password": "wrong"},
                headers={"X-Real-IP": "198.51.100.20"},
            ).status_code
            == 401
        )
        assert (
            client.post(
                "/api/auth/login",
                json={"username": "nobody", "password": "wrong"},
                headers={"X-Real-IP": "198.51.100.21"},
            ).status_code
            == 429
        )


def test_security_headers_robots_and_disable_docs(tmp_path: Path) -> None:
    default_cfg = load_settings(data_dir=tmp_path / "data_dev")
    with TestClient(create_app(default_cfg)) as dev_client:
        robots = dev_client.get("/robots.txt")
        assert robots.status_code == 200
        assert "Disallow: /" in robots.text
        assert robots.headers["x-content-type-options"] == "nosniff"
        assert robots.headers["x-frame-options"] == "SAMEORIGIN"
        assert robots.headers["referrer-policy"] == "no-referrer"
        assert "noindex" in robots.headers["x-robots-tag"]
        assert dev_client.get("/openapi.json").status_code == 200
        assert dev_client.get("/openapi.json").json()["info"]["version"] == "1.4.1"

    prod_cfg = dataclasses.replace(
        load_settings(data_dir=tmp_path / "data_prod"),
        disable_docs=True,
    )
    with TestClient(create_app(prod_cfg)) as prod_client:
        assert prod_client.get("/docs").status_code == 404
        assert prod_client.get("/openapi.json").status_code == 404
        assert prod_client.get("/api/health").status_code == 200


def make_noisy_jpeg(width: int = 1200, height: int = 1200, seed: int = 1) -> bytes:
    rng = random.Random(seed)
    raw = rng.randbytes(width * height * 3)
    img = Image.frombytes("RGB", (width, height), raw)
    buf = io.BytesIO()
    img.save(buf, format="JPEG", quality=92)
    return buf.getvalue()


def test_storage_policy_defaults_auth_validation_and_manual_vacuum(tmp_path: Path) -> None:
    data_dir = tmp_path / "data"
    settings = load_settings(data_dir=data_dir)
    assert settings.storage_auto_cleanup_enabled is True
    assert settings.storage_cleanup_interval_minutes == 60
    assert settings.storage_image_max_age_days == 90
    assert settings.storage_max_uploads_mb == 10240
    assert settings.storage_min_free_disk_mb == 4096
    assert settings.storage_hard_stop_free_disk_mb == 1024
    assert settings.storage_message_max_age_days == 180

    with TestClient(create_app(settings)) as client:
        admin_tok, _ = login_user(client, "0000", "0000")
        member_tok, _ = register_user(client, "morgana", "pass1234", "摩尔加纳")

        # Member must be rejected with 403 on all admin storage/stats routes
        assert client.get("/api/admin/storage", headers=auth_headers(member_tok)).status_code == 403
        assert (
            client.put(
                "/api/admin/storage",
                headers=auth_headers(member_tok),
                json={"image_max_age_days": 30},
            ).status_code
            == 403
        )
        assert (
            client.post("/api/admin/storage/cleanup", headers=auth_headers(member_tok)).status_code
            == 403
        )
        assert client.get("/api/admin/stats", headers=auth_headers(member_tok)).status_code == 403

        # /api/admin/stats includes disk and WAL fields
        stats_res = client.get("/api/admin/stats", headers=auth_headers(admin_tok))
        assert stats_res.status_code == 200
        stats = stats_res.json()
        for key in (
            "disk_total_bytes",
            "disk_used_bytes",
            "disk_free_bytes",
            "disk_used_percent",
            "wal_size_bytes",
            "last_cleanup",
        ):
            assert key in stats

        # /api/admin/storage returns expected default policy and stats
        st_res = client.get("/api/admin/storage", headers=auth_headers(admin_tok))
        assert st_res.status_code == 200
        st_body = st_res.json()
        assert st_body["policy"] == {
            "auto_cleanup_enabled": True,
            "cleanup_interval_minutes": 60,
            "image_max_age_days": 90,
            "max_uploads_mb": 10240,
            "min_free_disk_mb": 4096,
            "hard_stop_free_disk_mb": 1024,
            "message_max_age_days": 180,
        }
        assert st_body["stats"]["disk_total_bytes"] > 0

        # Invalid type / bool-as-int / range / cross-field rejections must be atomic (no partial writes)
        invalid_payloads = [
            {"auto_cleanup_enabled": "yes", "image_max_age_days": 30},
            {"image_max_age_days": True},
            {"cleanup_interval_minutes": 1, "image_max_age_days": 30},
            {"message_max_age_days": -1},
            {"min_free_disk_mb": 1000, "hard_stop_free_disk_mb": 2000},
        ]
        for bad in invalid_payloads:
            bad_res = client.put(
                "/api/admin/storage",
                headers=auth_headers(admin_tok),
                json=bad,
            )
            assert bad_res.status_code == 400, f"Expected 400 for {bad}, got {bad_res.status_code}"
            current = client.get("/api/admin/storage", headers=auth_headers(admin_tok)).json()["policy"]
            assert current["image_max_age_days"] == 90
            assert current["min_free_disk_mb"] == 4096
            assert current["hard_stop_free_disk_mb"] == 1024

        # Valid partial update persists across app restart
        upd = client.put(
            "/api/admin/storage",
            headers=auth_headers(admin_tok),
            json={"image_max_age_days": 45, "message_max_age_days": 120},
        )
        assert upd.status_code == 200
        assert upd.json()["policy"]["image_max_age_days"] == 45
        assert upd.json()["policy"]["message_max_age_days"] == 120

        # Empty-body POST /api/admin/storage/cleanup succeeds with defaults
        empty_cleanup = client.post(
            "/api/admin/storage/cleanup",
            headers=auth_headers(admin_tok),
        )
        assert empty_cleanup.status_code == 200, empty_cleanup.text
        c_body = empty_cleanup.json()
        assert c_body["ok"] is True
        assert c_body["report"]["wal_checkpointed"] >= 0
        assert c_body["last_cleanup"] is not None

        # Invalid override_image_max_age_days -> 400
        bad_override = client.post(
            "/api/admin/storage/cleanup",
            headers=auth_headers(admin_tok),
            json={"override_image_max_age_days": -5},
        )
        assert bad_override.status_code == 400

        # Manual VACUUM triggers wal_checkpointed == 1 and vacuumed == 1
        vac = client.post(
            "/api/admin/storage/cleanup",
            headers=auth_headers(admin_tok),
            json={"include_orphans": False, "vacuum": True},
        )
        assert vac.status_code == 200, vac.text
        assert vac.json()["report"]["wal_checkpointed"] == 1
        assert vac.json()["report"]["vacuumed"] == 1

    # Restart app -> app_settings remains authoritative
    with TestClient(create_app(settings)) as restarted:
        admin_tok2, _ = login_user(restarted, "0000", "0000")
        persisted = restarted.get("/api/admin/storage", headers=auth_headers(admin_tok2)).json()["policy"]
        assert persisted["image_max_age_days"] == 45
        assert persisted["message_max_age_days"] == 120


def test_storage_age_based_image_expiration(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, _ = login_user(client, "0000", "0000")
        tok, _ = register_user(client, "futaba", "pass1234", "佐仓双叶")

        old_img = client.post(
            "/api/messages/image",
            headers=auth_headers(tok),
            files={"file": ("old.png", make_test_image(400, 300, (200, 0, 0)), "image/png")},
            data={"caption": "老图"},
        ).json()["message"]

        new_img = client.post(
            "/api/messages/image",
            headers=auth_headers(tok),
            files={"file": ("new.png", make_test_image(400, 300, (0, 200, 0)), "image/png")},
            data={"caption": "新图"},
        ).json()["message"]

        reply_msg = client.post(
            "/api/messages/text",
            headers=auth_headers(tok),
            json={"content": "回复老图", "reply_to_id": old_img["id"]},
        ).json()["message"]

        old_full = settings.image_dir / Path(old_img["image_url"]).name
        old_thumb = settings.image_dir / Path(old_img["thumb_url"]).name
        new_full = settings.image_dir / Path(new_img["image_url"]).name
        new_thumb = settings.image_dir / Path(new_img["thumb_url"]).name
        assert old_full.exists() and old_thumb.exists()
        assert new_full.exists() and new_thumb.exists()

        # Backdate old_img beyond the 90-day default
        expired_ts = now_ms() - 91 * 86_400_000
        with app.state.db._connect() as conn:
            conn.execute("UPDATE messages SET created_at = ? WHERE id = ?", (expired_ts, old_img["id"]))

        res = client.post("/api/admin/storage/cleanup", headers=auth_headers(admin_tok))
        assert res.status_code == 200, res.text
        report = res.json()["report"]
        assert report["expired_image_messages"] == 1
        assert not old_full.exists()
        assert not old_thumb.exists()
        assert new_full.exists() and new_thumb.exists()

        # Message row & reply linkage preserved with cleared image_url/thumb_url
        msgs = client.get("/api/messages?limit=20", headers=auth_headers(tok)).json()["messages"]
        by_id = {m["id"]: m for m in msgs}
        assert old_img["id"] in by_id
        assert by_id[old_img["id"]]["msg_type"] == "image"
        assert by_id[old_img["id"]]["image_url"] == ""
        assert by_id[old_img["id"]]["thumb_url"] == ""
        assert by_id[old_img["id"]]["image_w"] == 0
        assert by_id[old_img["id"]]["image_h"] == 0
        assert by_id[old_img["id"]]["content"] == "老图"

        assert by_id[new_img["id"]]["image_url"] == new_img["image_url"]
        assert client.get(new_img["image_url"]).status_code == 200

        assert by_id[reply_msg["id"]]["reply_to_id"] == old_img["id"]
        assert by_id[reply_msg["id"]]["reply_to"]["id"] == old_img["id"]
        assert by_id[reply_msg["id"]]["reply_to"]["msg_type"] == "image"


def test_storage_uploads_quota_fifo_and_missing_file_resilience(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, _ = login_user(client, "0000", "0000")
        tok, _ = register_user(client, "yusuke", "pass1234", "喜多川祐介")

        # Upload 5 noisy JPEGs (~250-350 KB/pair each) to exceed 1 MB quota while leaving newest <= 90%
        uploaded = []
        for idx in range(5):
            r = client.post(
                "/api/messages/image",
                headers=auth_headers(tok),
                files={"file": (f"big_{idx}.jpg", make_noisy_jpeg(640, 640, seed=10 + idx), "image/jpeg")},
            )
            assert r.status_code == 201, r.text
            uploaded.append(r.json()["message"])

        # Delete the oldest image's files manually to verify missing-file resilience in FIFO loop
        first_full = settings.image_dir / Path(uploaded[0]["image_url"]).name
        first_thumb = settings.image_dir / Path(uploaded[0]["thumb_url"]).name
        first_full.unlink()
        first_thumb.unlink()

        # Set max_uploads_mb = 1 MB
        put_res = client.put(
            "/api/admin/storage",
            headers=auth_headers(admin_tok),
            json={"max_uploads_mb": 1},
        )
        assert put_res.status_code == 200

        before_bytes = put_res.json()["stats"]["upload_total_bytes"]
        assert before_bytes > 1024 * 1024

        cleanup_res = client.post("/api/admin/storage/cleanup", headers=auth_headers(admin_tok))
        assert cleanup_res.status_code == 200, cleanup_res.text
        c_body = cleanup_res.json()
        assert c_body["report"]["quota_expired_messages"] >= 2
        assert c_body["stats"]["upload_total_bytes"] <= int(1024 * 1024 * 0.90)

        # Oldest row (missing files) and older rows were expired; newest image stays intact
        msgs = client.get("/api/messages?limit=20", headers=auth_headers(tok)).json()["messages"]
        by_id = {m["id"]: m for m in msgs}
        assert by_id[uploaded[0]["id"]]["image_url"] == ""
        assert by_id[uploaded[0]["id"]]["thumb_url"] == ""
        assert by_id[uploaded[-1]["id"]]["image_url"] != ""
        assert (settings.image_dir / Path(uploaded[-1]["image_url"]).name).exists()


def test_storage_message_retention_180_days_and_disable_zero(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, _ = login_user(client, "0000", "0000")
        tok, _ = register_user(client, "haru", "pass1234", "奥村春")

        # Default message_max_age_days is 180
        policy = client.get("/api/admin/storage", headers=auth_headers(admin_tok)).json()["policy"]
        assert policy["message_max_age_days"] == 180

        old_text = client.post(
            "/api/messages/text",
            headers=auth_headers(tok),
            json={"content": "181天前的文字"},
        ).json()["message"]

        old_img = client.post(
            "/api/messages/image",
            headers=auth_headers(tok),
            files={"file": ("old_ret.png", make_test_image(300, 300), "image/png")},
        ).json()["message"]

        newer_reply = client.post(
            "/api/messages/text",
            headers=auth_headers(tok),
            json={"content": "10天前的回复", "reply_to_id": old_text["id"]},
        ).json()["message"]

        old_img_file = settings.image_dir / Path(old_img["image_url"]).name
        old_thumb_file = settings.image_dir / Path(old_img["thumb_url"]).name
        assert old_img_file.exists() and old_thumb_file.exists()

        expired_msg_ts = now_ms() - 181 * 86_400_000
        recent_msg_ts = now_ms() - 10 * 86_400_000
        with app.state.db._connect() as conn:
            conn.execute(
                "UPDATE messages SET created_at = ? WHERE id IN (?, ?)",
                (expired_msg_ts, old_text["id"], old_img["id"]),
            )
            conn.execute(
                "UPDATE messages SET created_at = ? WHERE id = ?",
                (recent_msg_ts, newer_reply["id"]),
            )

        res = client.post("/api/admin/storage/cleanup", headers=auth_headers(admin_tok))
        assert res.status_code == 200, res.text
        assert res.json()["report"]["deleted_messages"] == 2
        assert not old_img_file.exists()
        assert not old_thumb_file.exists()

        msgs = client.get("/api/messages?limit=20", headers=auth_headers(tok)).json()["messages"]
        assert [m["id"] for m in msgs] == [newer_reply["id"]]
        assert msgs[0]["reply_to_id"] is None
        assert msgs[0]["reply_to"] is None

        # Setting message_max_age_days = 0 disables message deletion
        upd = client.put(
            "/api/admin/storage",
            headers=auth_headers(admin_tok),
            json={"message_max_age_days": 0},
        )
        assert upd.status_code == 200
        assert upd.json()["policy"]["message_max_age_days"] == 0

        very_old_ts = now_ms() - 400 * 86_400_000
        with app.state.db._connect() as conn:
            conn.execute("UPDATE messages SET created_at = ? WHERE id = ?", (very_old_ts, newer_reply["id"]))

        res2 = client.post("/api/admin/storage/cleanup", headers=auth_headers(admin_tok))
        assert res2.status_code == 200
        assert res2.json()["report"]["deleted_messages"] == 0

        msgs2 = client.get("/api/messages?limit=20", headers=auth_headers(tok)).json()["messages"]
        assert [m["id"] for m in msgs2] == [newer_reply["id"]]


def test_storage_orphan_file_gc(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        admin_tok, _ = login_user(client, "0000", "0000")
        tok, _ = register_user(client, "makoto", "pass1234", "新岛真")

        av_url = client.post(
            "/api/me/avatar",
            headers=auth_headers(tok),
            files={"file": ("av.png", make_test_image(300, 300), "image/png")},
        ).json()["user"]["avatar_url"]
        img_msg = client.post(
            "/api/messages/image",
            headers=auth_headers(tok),
            files={"file": ("ref.png", make_test_image(300, 300), "image/png")},
        ).json()["message"]

        ref_avatar = settings.avatar_dir / Path(av_url).name
        ref_image = settings.image_dir / Path(img_msg["image_url"]).name
        ref_thumb = settings.image_dir / Path(img_msg["thumb_url"]).name

        # Create old orphans (> 10 min) and a recent orphan (< 10 min)
        old_orphan_img = settings.image_dir / "orphan_old.jpg"
        old_orphan_av = settings.avatar_dir / "orphan_old_av.jpg"
        fresh_orphan_img = settings.image_dir / "orphan_fresh.jpg"
        old_orphan_img.write_bytes(b"old-orphan-image")
        old_orphan_av.write_bytes(b"old-orphan-avatar")
        fresh_orphan_img.write_bytes(b"fresh-orphan-image")

        old_mtime = time.time() - 900  # 15 minutes ago
        for p in (old_orphan_img, old_orphan_av, ref_avatar, ref_image, ref_thumb):
            os.utime(p, (old_mtime, old_mtime))

        res = client.post(
            "/api/admin/storage/cleanup",
            headers=auth_headers(admin_tok),
            json={"include_orphans": True, "vacuum": False},
        )
        assert res.status_code == 200, res.text
        assert res.json()["report"]["orphan_files_deleted"] == 2
        assert not old_orphan_img.exists()
        assert not old_orphan_av.exists()
        assert fresh_orphan_img.exists()
        assert ref_avatar.exists()
        assert ref_image.exists()
        assert ref_thumb.exists()


def test_storage_hard_stop_507_allows_text_chat(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    real_usage = shutil.disk_usage(tmp_path)
    usage_cls = type(real_usage)

    with TestClient(create_app(settings)) as client:
        tok, _ = register_user(client, "sumire", "pass1234", "芳泽堇")

        # Mock free disk below 1024 MB hard stop (e.g., 500 MB)
        total_b = 40 * 1024 * 1024 * 1024
        free_b = 500 * 1024 * 1024
        monkeypatch.setattr(
            shutil,
            "disk_usage",
            lambda _path: usage_cls(total_b, total_b - free_b, free_b),
        )

        img_res = client.post(
            "/api/messages/image",
            headers=auth_headers(tok),
            files={"file": ("blocked.png", make_test_image(300, 300), "image/png")},
        )
        assert img_res.status_code == 507, img_res.text
        assert img_res.json()["detail"]

        # Text chat via HTTP and WebSocket must continue working normally
        txt_res = client.post(
            "/api/messages/text",
            headers=auth_headers(tok),
            json={"content": "磁盘紧张时文字照常发送"},
        )
        assert txt_res.status_code == 201, txt_res.text

        with client.websocket_connect(f"/ws?token={tok}") as ws:
            ws.receive_json()  # init
            ws.receive_json()  # presence
            ws.send_json({"type": "send_text", "content": "WS文字正常"})
            ws_msg = ws.receive_json()
            assert ws_msg["type"] == "message"
            assert ws_msg["message"]["content"] == "WS文字正常"


def test_messages_per_page_limit_enforcement(client: TestClient) -> None:
    tok, _ = register_user(client, "akechi", "pass1234", "明智")
    for idx in range(45):
        r = client.post(
            "/api/messages/text",
            headers=auth_headers(tok),
            json={"content": f"msg-{idx}"},
        )
        assert r.status_code == 201

    assert client.get("/api/messages?limit=101", headers=auth_headers(tok)).status_code == 422
    assert client.get("/api/messages?limit=0", headers=auth_headers(tok)).status_code == 422

    default_page = client.get("/api/messages", headers=auth_headers(tok))
    assert default_page.status_code == 200
    assert len(default_page.json()["messages"]) == 40
    assert default_page.json()["has_more"] is True

    max_page = client.get("/api/messages?limit=100", headers=auth_headers(tok))
    assert max_page.status_code == 200
    assert len(max_page.json()["messages"]) == 45
    assert max_page.json()["has_more"] is False


def test_apk_config_and_download(tmp_path: Path) -> None:
    settings = load_settings(data_dir=tmp_path / "data")
    app = create_app(settings)
    with TestClient(app) as client:
        # No APK present initially
        cfg_empty = client.get("/api/config")
        assert cfg_empty.status_code == 200
        body = cfg_empty.json()
        assert body["apk"]["available"] is False
        assert body["apk"]["filename"] == ""
        assert body["apk"]["size_bytes"] == 0
        assert client.get("/api/download/apk").status_code == 404

        # Place two APK files; latest mtime should be selected
        older = settings.releases_dir / "phantom-chat-v1.4.0.apk"
        newer = settings.releases_dir / "phantom-chat-v1.4.1.apk"
        older.write_bytes(b"OLD_APK_BYTES")
        newer.write_bytes(b"NEW_APK_PAYLOAD_12345")
        os.utime(older, (1700000000, 1700000000))
        os.utime(newer, (1700000500, 1700000500))

        cfg_ready = client.get("/api/config")
        assert cfg_ready.status_code == 200
        apk_info = cfg_ready.json()["apk"]
        assert apk_info["available"] is True
        assert apk_info["filename"] == "phantom-chat-v1.4.1.apk"
        assert apk_info["size_bytes"] == len(b"NEW_APK_PAYLOAD_12345")
        assert apk_info["download_url"] == "/api/download/apk"

        dl = client.get("/api/download/apk")
        assert dl.status_code == 200
        assert dl.headers["content-type"] == "application/vnd.android.package-archive"
        assert "phantom-chat-v1.4.1.apk" in dl.headers.get("content-disposition", "")
        assert dl.content == b"NEW_APK_PAYLOAD_12345"
