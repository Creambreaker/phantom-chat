from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path


BACKEND_ROOT = Path(__file__).resolve().parent.parent


def _env_bool(name: str, default: bool = False) -> bool:
    raw = os.environ.get(name)
    if raw is None:
        return default
    return raw.strip().lower() in {"1", "true", "yes", "on"}


def _env_csv(name: str, default: tuple[str, ...]) -> tuple[str, ...]:
    raw = os.environ.get(name)
    if raw is None or not raw.strip():
        return default
    items = tuple(part.strip() for part in raw.split(",") if part.strip())
    return items or default


@dataclass(frozen=True)
class Settings:
    host: str
    port: int
    data_dir: Path
    web_dir: Path
    max_image_bytes: int = 6 * 1024 * 1024  # 6 MB upload cap
    avatar_size: int = 256
    thumb_max_side: int = 480
    full_max_side: int = 1600
    max_text_length: int = 2000
    recall_window_seconds: int = 120
    default_invite_code: str = ""
    default_admin_username: str = "0000"
    default_admin_nickname: str = "KING"
    default_admin_password: str = "0000"
    ws_heartbeat_timeout_seconds: int = 75
    rate_limit_auth_per_min: int = 20
    rate_limit_msg_per_min: int = 60
    trust_proxy_headers: bool = False
    trusted_proxy_ips: tuple[str, ...] = ("127.0.0.1", "::1")
    root_path: str = ""
    disable_docs: bool = False
    cors_origins: tuple[str, ...] = ("*",)

    @property
    def db_path(self) -> Path:
        return self.data_dir / "chat.db"

    @property
    def upload_dir(self) -> Path:
        return self.data_dir / "uploads"

    @property
    def avatar_dir(self) -> Path:
        return self.upload_dir / "avatars"

    @property
    def image_dir(self) -> Path:
        return self.upload_dir / "images"

    def ensure_dirs(self) -> None:
        self.data_dir.mkdir(parents=True, exist_ok=True)
        self.avatar_dir.mkdir(parents=True, exist_ok=True)
        self.image_dir.mkdir(parents=True, exist_ok=True)


def load_settings(data_dir: Path | None = None) -> Settings:
    resolved_data = (
        Path(data_dir)
        if data_dir is not None
        else Path(os.environ.get("PHANTOM_DATA_DIR", str(BACKEND_ROOT / "data")))
    )
    return Settings(
        host=os.environ.get("PHANTOM_HOST", "0.0.0.0"),
        port=int(os.environ.get("PHANTOM_PORT", "8000")),
        data_dir=resolved_data,
        web_dir=BACKEND_ROOT / "web",
        default_invite_code=os.environ.get("PHANTOM_INVITE_CODE", "").strip(),
        default_admin_password=os.environ.get("PHANTOM_ADMIN_PASSWORD", "0000"),
        trust_proxy_headers=_env_bool("PHANTOM_TRUST_PROXY_HEADERS", False),
        trusted_proxy_ips=_env_csv("PHANTOM_TRUSTED_PROXY_IPS", ("127.0.0.1", "::1")),
        root_path=os.environ.get("PHANTOM_ROOT_PATH", "").strip(),
        disable_docs=_env_bool("PHANTOM_DISABLE_DOCS", False),
        cors_origins=_env_csv("PHANTOM_CORS_ORIGINS", ("*",)),
    )
