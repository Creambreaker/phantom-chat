from __future__ import annotations

import asyncio
import re
import sqlite3
import time
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from pathlib import Path
from typing import Any

from fastapi import (
    Body,
    Depends,
    FastAPI,
    File,
    Form,
    Header,
    HTTPException,
    Query,
    Request,
    UploadFile,
    WebSocket,
    WebSocketDisconnect,
    status,
)
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, JSONResponse, PlainTextResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel, Field

from .auth import (
    generate_token,
    hash_password,
    validate_nickname,
    validate_password,
    validate_username,
    verify_password,
)
from .config import Settings, load_settings
from .db import ChatDB, now_ms
from .media import delete_upload_url, save_avatar_image, save_chat_image
from .storage import InsufficientStorageError, StorageManager
from .ws_manager import ConnectionManager

_AT_TRIGGER_RE = re.compile(r"(?<![a-zA-Z0-9_])@")
_ASCII_WORD_RE = re.compile(r"^[a-zA-Z0-9_]+$")
_ASCII_WORD_CHAR_RE = re.compile(r"[a-zA-Z0-9_]")


class RateLimiter:
    def __init__(self, max_requests: int, window_seconds: float = 60.0) -> None:
        self.max_requests = max_requests
        self.window_seconds = window_seconds
        self._hits: dict[str, deque[float]] = defaultdict(deque)

    def allow(self, key: str) -> bool:
        if self.max_requests <= 0:
            return True
        now = time.monotonic()
        cutoff = now - self.window_seconds
        q = self._hits[key]
        while q and q[0] <= cutoff:
            q.popleft()
        if len(q) >= self.max_requests:
            return False
        q.append(now)
        return True


class RegisterRequest(BaseModel):
    username: str
    password: str
    nickname: str
    invite_code: str = ""


class LoginRequest(BaseModel):
    username: str
    password: str


class ProfileUpdateRequest(BaseModel):
    nickname: str


class PasswordChangeRequest(BaseModel):
    old_password: str
    new_password: str


class SendTextRequest(BaseModel):
    content: str
    reply_to_id: int | None = None
    mentions: list[int] = Field(default_factory=list)


class AdminSettingsRequest(BaseModel):
    invite_code: str = ""


class AdminUpdateUserRequest(BaseModel):
    username: str | None = None
    nickname: str | None = None
    password: str | None = None
    is_banned: bool | None = None


class AdminStoragePolicyUpdateRequest(BaseModel):
    auto_cleanup_enabled: Any = None
    cleanup_interval_minutes: Any = None
    image_max_age_days: Any = None
    max_uploads_mb: Any = None
    min_free_disk_mb: Any = None
    hard_stop_free_disk_mb: Any = None
    message_max_age_days: Any = None


class AdminStorageCleanupRequest(BaseModel):
    include_orphans: bool = True
    vacuum: bool = False
    override_image_max_age_days: Any = None


def create_app(settings: Settings | None = None) -> FastAPI:
    cfg = settings or load_settings()
    cfg.ensure_dirs()

    db = ChatDB(cfg.db_path)
    db.seed_setting("invite_code", cfg.default_invite_code)
    if not db.has_admin():
        db.ensure_admin_account(
            username=cfg.default_admin_username,
            password_hash=hash_password(cfg.default_admin_password),
            nickname=cfg.default_admin_nickname,
        )

    ws_manager = ConnectionManager()
    storage_manager = StorageManager(cfg, db)
    auth_limiter = RateLimiter(cfg.rate_limit_auth_per_min, 60.0)
    msg_limiter = RateLimiter(cfg.rate_limit_msg_per_min, 60.0)

    def build_presence_payload() -> dict[str, Any]:
        online_ids = ws_manager.online_user_ids()
        online_users = db.get_users_by_ids(online_ids)
        return {
            "type": "presence",
            "online_count": len(online_users),
            "online_users": online_users,
        }

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        async def _stale_ws_pruner() -> None:
            while True:
                await asyncio.sleep(20)
                try:
                    pruned = await ws_manager.prune_stale_sockets(
                        cfg.ws_heartbeat_timeout_seconds
                    )
                    if pruned:
                        await ws_manager.broadcast(build_presence_payload())
                except Exception:
                    pass

        async def _storage_maintenance_loop() -> None:
            await asyncio.sleep(30)
            while True:
                interval_minutes = 60
                try:
                    policy = storage_manager.get_policy()
                    interval_minutes = max(5, int(policy["cleanup_interval_minutes"]))
                    if policy["auto_cleanup_enabled"]:
                        await storage_manager.run_cleanup(
                            trigger="scheduled",
                            include_orphans=True,
                            vacuum=False,
                        )
                except asyncio.CancelledError:
                    raise
                except Exception:
                    pass
                await asyncio.sleep(interval_minutes * 60)

        pruner_task = asyncio.create_task(_stale_ws_pruner())
        storage_task = asyncio.create_task(_storage_maintenance_loop())
        try:
            yield
        finally:
            pruner_task.cancel()
            storage_task.cancel()
            for task in (pruner_task, storage_task):
                try:
                    await task
                except asyncio.CancelledError:
                    pass

    app = FastAPI(
        title="Phantom Chat",
        version="1.4.1",
        lifespan=lifespan,
        root_path=cfg.root_path,
        docs_url=None if cfg.disable_docs else "/docs",
        redoc_url=None if cfg.disable_docs else "/redoc",
        openapi_url=None if cfg.disable_docs else "/openapi.json",
    )
    app.state.settings = cfg
    app.state.db = db
    app.state.ws_manager = ws_manager
    app.state.storage_manager = storage_manager
    app.state.auth_limiter = auth_limiter
    app.state.msg_limiter = msg_limiter

    app.add_middleware(
        CORSMiddleware,
        allow_origins=list(cfg.cors_origins),
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    @app.middleware("http")
    async def add_security_headers(request: Request, call_next):
        response = await call_next(request)
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("X-Frame-Options", "SAMEORIGIN")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        response.headers.setdefault("X-Robots-Tag", "noindex, nofollow, noarchive")
        return response

    def _client_ip(request: Request) -> str:
        direct_ip = (
            request.client.host
            if (request.client and request.client.host)
            else "unknown"
        )
        if cfg.trust_proxy_headers and (
            "*" in cfg.trusted_proxy_ips or direct_ip in cfg.trusted_proxy_ips
        ):
            real_ip = request.headers.get("x-real-ip", "").strip()
            if real_ip:
                return real_ip
            xff = request.headers.get("x-forwarded-for", "").strip()
            if xff:
                return xff.split(",")[0].strip()
        return direct_ip

    def _check_auth_rate(request: Request) -> None:
        if not auth_limiter.allow(_client_ip(request)):
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="请求过于频繁，请稍后再试",
            )

    def _check_msg_rate(user_id: int) -> None:
        if not msg_limiter.allow(str(user_id)):
            raise HTTPException(
                status_code=status.HTTP_429_TOO_MANY_REQUESTS,
                detail="请求过于频繁，请稍后再试",
            )

    def _extract_token(authorization: str | None) -> str:
        if not authorization:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="未登录或缺少凭证",
            )
        parts = authorization.strip().split(" ", 1)
        if len(parts) == 2 and parts[0].lower() == "bearer":
            return parts[1].strip()
        return authorization.strip()

    def get_current_user(
        authorization: str | None = Header(default=None),
    ) -> tuple[dict[str, Any], str]:
        token = _extract_token(authorization)
        user = db.get_user_by_token(token)
        if user is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="登录已失效，请重新登录",
            )
        if user["is_banned"]:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="该账号已被管理员封禁",
            )
        return user, token

    def require_admin(
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> tuple[dict[str, Any], str]:
        user, token = auth_ctx
        if user["role"] != "admin":
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="仅管理员可执行此操作",
            )
        return user, token

    def resolve_mentions(
        content: str,
        explicit_mentions: list[int] | None = None,
    ) -> list[int]:
        members = db.list_all_members()
        valid_ids = {int(m["id"]) for m in members}
        resolved: list[int] = []
        seen: set[int] = set()

        for uid in explicit_mentions or []:
            try:
                uid_int = int(uid)
            except (TypeError, ValueError):
                continue
            if uid_int in valid_ids and uid_int not in seen:
                seen.add(uid_int)
                resolved.append(uid_int)

        if "@" in content and members:
            candidates: list[tuple[str, int, bool]] = []
            for m in members:
                uid = int(m["id"])
                nick = str(m["nickname"]).strip().lower()
                uname = str(m["username"]).strip().lower()
                if nick:
                    candidates.append((nick, uid, bool(_ASCII_WORD_RE.match(nick))))
                if uname and uname != nick:
                    candidates.append((uname, uid, True))
            # Match longer names before shorter prefixes.
            candidates.sort(key=lambda item: len(item[0]), reverse=True)

            content_lower = content.lower()
            for match in _AT_TRIGGER_RE.finditer(content):
                start = match.end()
                tail = content_lower[start:]
                for name_lower, uid, is_ascii_word in candidates:
                    if not tail.startswith(name_lower):
                        continue
                    end_idx = start + len(name_lower)
                    if is_ascii_word and end_idx < len(content):
                        next_ch = content[end_idx]
                        if _ASCII_WORD_CHAR_RE.match(next_ch):
                            continue
                    if uid not in seen:
                        seen.add(uid)
                        resolved.append(uid)
                    break

        return resolved

    def resolve_apk_file() -> Path | None:
        if cfg.apk_path is not None and cfg.apk_path.is_file():
            return cfg.apk_path
        if cfg.releases_dir.is_dir():
            candidates: list[tuple[float, str, Path]] = []
            for entry in cfg.releases_dir.iterdir():
                if (
                    entry.is_file()
                    and not entry.name.startswith(".")
                    and entry.suffix.lower() == ".apk"
                ):
                    try:
                        mtime = entry.stat().st_mtime
                    except OSError:
                        mtime = 0.0
                    candidates.append((mtime, entry.name, entry))
            if candidates:
                candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
                return candidates[0][2]
        return None

    # --- Public & Auth ---

    @app.get("/api/health")
    def health() -> dict[str, Any]:
        return {
            "ok": True,
            "app": "phantom-chat",
            "online_count": ws_manager.online_count(),
            "server_time_ms": now_ms(),
        }

    @app.get("/api/config")
    def get_public_config() -> dict[str, Any]:
        invite_code = db.get_setting("invite_code", "")
        apk_file = resolve_apk_file()
        apk_info: dict[str, Any] = {
            "available": False,
            "filename": "",
            "size_bytes": 0,
            "download_url": "/api/download/apk",
        }
        if apk_file is not None:
            try:
                apk_info = {
                    "available": True,
                    "filename": apk_file.name,
                    "size_bytes": int(apk_file.stat().st_size),
                    "download_url": "/api/download/apk",
                }
            except OSError:
                pass
        return {
            "invite_required": bool(invite_code),
            "recall_window_seconds": cfg.recall_window_seconds,
            "max_image_bytes": cfg.max_image_bytes,
            "app_version": app.version,
            "apk": apk_info,
        }

    @app.get("/api/download/apk")
    def download_apk():
        apk_file = resolve_apk_file()
        if apk_file is None or not apk_file.is_file():
            raise HTTPException(
                status_code=status.HTTP_404_NOT_FOUND,
                detail="暂无可下载的 Android 安装包",
            )
        return FileResponse(
            path=str(apk_file),
            media_type="application/vnd.android.package-archive",
            filename=apk_file.name,
            headers={"Cache-Control": "no-cache"},
        )

    @app.post("/api/auth/register", status_code=status.HTTP_201_CREATED)
    def register(req: RegisterRequest, request: Request) -> dict[str, Any]:
        _check_auth_rate(request)

        required_code = db.get_setting("invite_code", "")
        if required_code and req.invite_code.strip() != required_code:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="邀请码错误或未填写",
            )

        try:
            username = validate_username(req.username)
            password = validate_password(req.password)
            nickname = validate_nickname(req.nickname)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        pw_hash = hash_password(password)
        try:
            user = db.create_user(username=username, password_hash=pw_hash, nickname=nickname)
        except sqlite3.IntegrityError as exc:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="该用户名已被注册，请换一个或直接登录",
            ) from exc

        token = generate_token()
        db.create_session(user["id"], token)
        return {"token": token, "user": user}

    @app.post("/api/auth/login")
    def login(req: LoginRequest, request: Request) -> dict[str, Any]:
        _check_auth_rate(request)

        username = req.username.strip().lower()
        row = db.get_user_auth_by_username(username)
        if row is None or not verify_password(req.password, row["password_hash"]):
            raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="用户名或密码错误")

        if row["is_banned"]:
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail="该账号已被管理员封禁",
            )

        user = {k: v for k, v in row.items() if k != "password_hash"}
        token = generate_token()
        db.create_session(user["id"], token)
        return {"token": token, "user": user}

    @app.post("/api/auth/logout")
    def logout(auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user)) -> dict[str, Any]:
        _, token = auth_ctx
        db.delete_session(token)
        return {"ok": True}

    # --- Profile & Members ---

    @app.get("/api/me")
    def get_me(auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user)) -> dict[str, Any]:
        user, _ = auth_ctx
        return {"user": user}

    @app.patch("/api/me/profile")
    async def update_profile(
        req: ProfileUpdateRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, _ = auth_ctx
        try:
            nickname = validate_nickname(req.nickname)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        updated = db.update_user_profile(user["id"], nickname=nickname)
        await ws_manager.broadcast({"type": "profile_updated", "user": updated})
        await ws_manager.broadcast(build_presence_payload())
        return {"user": updated}

    @app.post("/api/me/avatar")
    async def upload_avatar(
        file: UploadFile = File(...),
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, _ = auth_ctx
        old_avatar_url = str(user.get("avatar_url") or "")
        raw = await file.read(cfg.max_image_bytes + 1)
        try:
            avatar_url = save_avatar_image(raw, cfg, user["id"])
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        updated = db.update_user_profile(user["id"], avatar_url=avatar_url)
        if old_avatar_url and old_avatar_url != avatar_url:
            delete_upload_url(old_avatar_url, cfg)
        await ws_manager.broadcast({"type": "profile_updated", "user": updated})
        await ws_manager.broadcast(build_presence_payload())
        return {"user": updated}

    @app.patch("/api/me/password")
    def change_password(
        req: PasswordChangeRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, token = auth_ctx
        auth_row = db.get_user_auth_by_id(user["id"])
        if auth_row is None or not verify_password(req.old_password, auth_row["password_hash"]):
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="原密码错误")

        try:
            new_password = validate_password(req.new_password)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        db.update_user_password(
            user["id"],
            hash_password(new_password),
            keep_token=token,
        )
        return {"ok": True}

    @app.get("/api/members")
    def list_members(
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        _ = auth_ctx
        return {"members": db.list_all_members()}

    @app.get("/api/online")
    def get_online(auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user)) -> dict[str, Any]:
        _ = auth_ctx
        payload = build_presence_payload()
        return {
            "online_count": payload["online_count"],
            "users": payload["online_users"],
        }

    # --- Messages ---

    @app.get("/api/messages")
    def list_messages(
        before_id: int | None = Query(default=None, ge=1),
        after_id: int | None = Query(default=None, ge=0),
        limit: int = Query(default=40, ge=1, le=100),
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        _ = auth_ctx
        items, has_more = db.list_messages(
            before_id=before_id,
            after_id=after_id,
            limit=limit,
        )
        return {"messages": items, "has_more": has_more}

    @app.post("/api/messages/text", status_code=status.HTTP_201_CREATED)
    async def send_text_http(
        req: SendTextRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, _ = auth_ctx
        _check_msg_rate(user["id"])

        content = req.content.strip()
        if not content:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail="消息内容不能为空")
        if len(content) > cfg.max_text_length:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=f"单条消息不能超过 {cfg.max_text_length} 字",
            )

        if req.reply_to_id is not None:
            if req.reply_to_id < 1 or db.get_message_by_id(req.reply_to_id) is None:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="回复的消息不存在")

        mentions = resolve_mentions(content, req.mentions)
        msg = db.create_message(
            user["id"],
            "text",
            content=content,
            reply_to_id=req.reply_to_id,
            mentions=mentions,
        )
        await ws_manager.broadcast({"type": "message", "message": msg})
        return {"message": msg}

    @app.post("/api/messages/image", status_code=status.HTTP_201_CREATED)
    async def send_image(
        file: UploadFile = File(...),
        caption: str = Form(default=""),
        reply_to_id: str | None = Form(default=None),
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, _ = auth_ctx
        _check_msg_rate(user["id"])

        parsed_reply_id: int | None = None
        if reply_to_id is not None and reply_to_id.strip() != "":
            try:
                parsed_reply_id = int(reply_to_id.strip())
            except ValueError as exc:
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="无效的回复消息 ID",
                ) from exc
            if parsed_reply_id < 1 or db.get_message_by_id(parsed_reply_id) is None:
                raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="回复的消息不存在")

        raw = await file.read(cfg.max_image_bytes + 1)
        try:
            await storage_manager.ensure_space_for_upload(len(raw))
        except InsufficientStorageError as exc:
            raise HTTPException(
                status_code=status.HTTP_507_INSUFFICIENT_STORAGE,
                detail=str(exc),
            ) from exc

        try:
            saved = save_chat_image(raw, cfg)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        cleaned_caption = caption.strip()[:300]
        mentions = resolve_mentions(cleaned_caption, None)
        msg = db.create_message(
            user["id"],
            "image",
            content=cleaned_caption,
            image_url=saved.image_url,
            thumb_url=saved.thumb_url,
            image_w=saved.width,
            image_h=saved.height,
            reply_to_id=parsed_reply_id,
            mentions=mentions,
        )
        await ws_manager.broadcast({"type": "message", "message": msg})
        return {"message": msg}

    @app.post("/api/messages/{message_id}/recall")
    async def recall_message(
        message_id: int,
        auth_ctx: tuple[dict[str, Any], str] = Depends(get_current_user),
    ) -> dict[str, Any]:
        user, _ = auth_ctx
        msg = db.get_message_by_id(message_id)
        if msg is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="消息不存在")

        is_admin = user["role"] == "admin"
        is_owner = msg["user_id"] == user["id"]
        if not is_admin and not is_owner:
            raise HTTPException(status_code=status.HTTP_403_FORBIDDEN, detail="无权撤回他人消息")

        if msg["recalled_at"] is not None:
            return {"ok": True, "message": msg}

        if not is_admin and (now_ms() - msg["created_at"] > cfg.recall_window_seconds * 1000):
            raise HTTPException(
                status_code=status.HTTP_403_FORBIDDEN,
                detail=f"超过 {cfg.recall_window_seconds} 秒，无法撤回该消息",
            )

        recalled_ts = now_ms()
        updated_msg, (old_img, old_thumb) = db.recall_message(message_id, recalled_ts)
        assert updated_msg is not None

        if old_img:
            delete_upload_url(old_img, cfg)
        if old_thumb:
            delete_upload_url(old_thumb, cfg)

        await ws_manager.broadcast(
            {
                "type": "message_recalled",
                "message_id": message_id,
                "recalled_at": updated_msg["recalled_at"],
                "user_id": updated_msg["user_id"],
                "nickname": updated_msg["nickname"],
            }
        )
        return {"ok": True, "message": updated_msg}

    # --- Admin ---

    @app.get("/api/admin/settings")
    def admin_get_settings(
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        invite_code = db.get_setting("invite_code", "")
        return {
            "invite_code": invite_code,
            "invite_required": bool(invite_code),
            "recall_window_seconds": cfg.recall_window_seconds,
        }

    @app.put("/api/admin/settings")
    def admin_update_settings(
        req: AdminSettingsRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        cleaned = req.invite_code.strip()[:64]
        db.set_setting("invite_code", cleaned)
        return {
            "invite_code": cleaned,
            "invite_required": bool(cleaned),
            "recall_window_seconds": cfg.recall_window_seconds,
        }

    @app.get("/api/admin/stats")
    def admin_stats(
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        db_stats = db.get_stats()
        storage_status = storage_manager.get_status()
        disk_usage = storage_status["stats"]
        return {
            "user_count": db_stats["user_count"],
            "banned_count": db_stats["banned_count"],
            "session_count": db_stats["session_count"],
            "message_count": db_stats["message_count"],
            "online_count": ws_manager.online_count(),
            "db_size_bytes": disk_usage["db_size_bytes"],
            "wal_size_bytes": disk_usage["wal_size_bytes"],
            "avatar_count": disk_usage["avatar_count"],
            "avatar_bytes": disk_usage["avatar_bytes"],
            "image_count": disk_usage["image_count"],
            "image_bytes": disk_usage["image_bytes"],
            "upload_file_count": disk_usage["upload_file_count"],
            "upload_total_bytes": disk_usage["upload_total_bytes"],
            "total_disk_bytes": (
                disk_usage["db_size_bytes"]
                + disk_usage["avatar_bytes"]
                + disk_usage["image_bytes"]
            ),
            "disk_total_bytes": disk_usage["disk_total_bytes"],
            "disk_used_bytes": disk_usage["disk_used_bytes"],
            "disk_free_bytes": disk_usage["disk_free_bytes"],
            "disk_used_percent": disk_usage["disk_used_percent"],
            "last_cleanup": storage_status["last_cleanup"],
        }

    @app.get("/api/admin/storage")
    def admin_get_storage(
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        return storage_manager.get_status()

    @app.put("/api/admin/storage")
    def admin_update_storage(
        req: AdminStoragePolicyUpdateRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        updates = req.model_dump(exclude_unset=True)
        try:
            storage_manager.update_policy(updates)
        except ValueError as exc:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail=str(exc),
            ) from exc
        return storage_manager.get_status()

    @app.post("/api/admin/storage/cleanup")
    async def admin_cleanup_storage(
        req: AdminStorageCleanupRequest | None = Body(default=None),
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        params = req if req is not None else AdminStorageCleanupRequest()
        override = params.override_image_max_age_days
        if override is not None:
            if (
                not isinstance(override, int)
                or isinstance(override, bool)
                or override < 0
                or override > 3650
            ):
                raise HTTPException(
                    status_code=status.HTTP_400_BAD_REQUEST,
                    detail="override_image_max_age_days 必须在 0 到 3650 之间",
                )
        report = await storage_manager.run_cleanup(
            trigger="manual",
            include_orphans=bool(params.include_orphans),
            vacuum=bool(params.vacuum),
            override_image_max_age_days=override,
        )
        status_data = storage_manager.get_status()
        return {
            "ok": True,
            "report": report,
            **status_data,
        }

    @app.get("/api/admin/users")
    def admin_list_users(
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        _ = auth_ctx
        return {"users": db.list_users_admin()}

    @app.patch("/api/admin/users/{user_id}")
    async def admin_update_user(
        user_id: int,
        req: AdminUpdateUserRequest,
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        admin, _ = auth_ctx
        if req.is_banned is True and user_id == admin["id"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="不能封禁当前管理员账号",
            )

        target = db.get_user_by_id(user_id)
        if target is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="用户不存在")

        try:
            new_username = validate_username(req.username) if req.username is not None else None
            new_nickname = validate_nickname(req.nickname) if req.nickname is not None else None
            new_password_hash: str | None = None
            if req.password is not None and req.password != "":
                validated_pw = validate_password(req.password)
                new_password_hash = hash_password(validated_pw)
        except ValueError as exc:
            raise HTTPException(status_code=status.HTTP_400_BAD_REQUEST, detail=str(exc)) from exc

        try:
            updated = db.admin_update_user(
                user_id,
                username=new_username,
                nickname=new_nickname,
                password_hash=new_password_hash,
                is_banned=req.is_banned,
            )
        except sqlite3.IntegrityError as exc:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="该用户名已被其他账号占用",
            ) from exc

        if updated is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="用户不存在")

        kicked = new_password_hash is not None or req.is_banned is True
        profile_changed = new_username is not None or new_nickname is not None
        if kicked:
            await ws_manager.close_user_sockets(
                user_id,
                code=4403 if req.is_banned is True else 4401,
            )

        if profile_changed:
            await ws_manager.broadcast({"type": "profile_updated", "user": updated})

        if kicked or profile_changed:
            await ws_manager.broadcast(build_presence_payload())

        return {"user": updated}

    @app.delete("/api/admin/users/{user_id}")
    async def admin_delete_user(
        user_id: int,
        auth_ctx: tuple[dict[str, Any], str] = Depends(require_admin),
    ) -> dict[str, Any]:
        admin, _ = auth_ctx
        if user_id == admin["id"]:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="不能删除当前管理员账号",
            )

        target = db.get_user_by_id(user_id)
        if target is None:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="用户不存在")

        await ws_manager.close_user_sockets(user_id, code=4401)
        deleted, media_urls = db.delete_user_and_collect_media(user_id)
        if not deleted:
            raise HTTPException(status_code=status.HTTP_404_NOT_FOUND, detail="用户不存在")

        for url in media_urls:
            delete_upload_url(url, cfg)

        await ws_manager.broadcast({"type": "user_deleted", "user_id": user_id})
        await ws_manager.broadcast(build_presence_payload())
        return {"ok": True, "deleted_user_id": user_id}

    # --- WebSocket ---

    @app.websocket("/ws")
    async def websocket_endpoint(ws: WebSocket, token: str = Query(default="")) -> None:
        user = db.get_user_by_token(token.strip()) if token else None
        if user is None:
            await ws.close(code=4401)
            return
        if user["is_banned"]:
            await ws.close(code=4403)
            return

        user_id = int(user["id"])
        await ws_manager.connect(user_id, ws)
        try:
            presence = build_presence_payload()
            await ws.send_json(
                {
                    "type": "init",
                    "user": db.get_user_by_id(user_id),
                    "online_count": presence["online_count"],
                    "online_users": presence["online_users"],
                    "server_time_ms": now_ms(),
                }
            )
            await ws_manager.broadcast(presence)

            while True:
                data = await ws.receive_json()
                ws_manager.touch(ws)
                if not isinstance(data, dict):
                    continue
                msg_type = data.get("type")
                if msg_type == "ping":
                    await ws.send_json({"type": "pong", "ts": now_ms()})
                elif msg_type == "send_text":
                    if not msg_limiter.allow(str(user_id)):
                        await ws.send_json(
                            {
                                "type": "error",
                                "detail": "发送过于频繁，请稍后再试",
                            }
                        )
                        continue
                    raw_text = str(data.get("content", "")).strip()
                    if not raw_text:
                        continue
                    if len(raw_text) > cfg.max_text_length:
                        await ws.send_json(
                            {
                                "type": "error",
                                "detail": f"单条消息不能超过 {cfg.max_text_length} 字",
                            }
                        )
                        continue

                    raw_reply_id = data.get("reply_to_id")
                    reply_to_id: int | None = None
                    if raw_reply_id is not None:
                        try:
                            reply_to_id = int(raw_reply_id)
                        except (TypeError, ValueError):
                            reply_to_id = None
                        if reply_to_id is not None and (
                            reply_to_id < 1 or db.get_message_by_id(reply_to_id) is None
                        ):
                            await ws.send_json(
                                {
                                    "type": "error",
                                    "detail": "回复的消息不存在",
                                }
                            )
                            continue

                    raw_mentions = data.get("mentions")
                    explicit_mentions = raw_mentions if isinstance(raw_mentions, list) else []
                    mentions = resolve_mentions(raw_text, explicit_mentions)

                    msg = db.create_message(
                        user_id,
                        "text",
                        content=raw_text,
                        reply_to_id=reply_to_id,
                        mentions=mentions,
                    )
                    await ws_manager.broadcast({"type": "message", "message": msg})
        except WebSocketDisconnect:
            pass
        finally:
            ws_manager.disconnect(user_id, ws)
            await ws_manager.broadcast(build_presence_payload())

    app.mount("/uploads", StaticFiles(directory=str(cfg.upload_dir)), name="uploads")

    web_dir: Path = cfg.web_dir
    if web_dir.exists():
        app.mount("/static", StaticFiles(directory=str(web_dir)), name="static")

    @app.get("/robots.txt", include_in_schema=False)
    def robots_txt():
        return PlainTextResponse("User-agent: *\nDisallow: /\n")

    @app.get("/")
    def index():
        index_html = web_dir / "index.html"
        if index_html.exists():
            return FileResponse(str(index_html))
        return JSONResponse({"ok": True, "app": "phantom-chat"})

    return app


app = create_app()
