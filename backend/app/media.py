from __future__ import annotations

import io
import uuid
from dataclasses import dataclass
from pathlib import Path

from PIL import Image, ImageOps, UnidentifiedImageError

from .config import Settings

ALLOWED_FORMATS = {"JPEG", "PNG", "WEBP", "GIF"}


@dataclass(frozen=True)
class SavedChatImage:
    image_url: str
    thumb_url: str
    width: int
    height: int


def _open_and_normalize(raw_bytes: bytes, max_bytes: int) -> Image.Image:
    if not raw_bytes:
        raise ValueError("图片文件为空")
    if len(raw_bytes) > max_bytes:
        mb = max_bytes / (1024 * 1024)
        raise ValueError(f"图片体积超过上限（最大 {mb:.0f} MB）")

    try:
        img = Image.open(io.BytesIO(raw_bytes))
        img.verify()
    except (UnidentifiedImageError, OSError) as exc:
        raise ValueError("不支持的图片格式或文件已损坏") from exc

    img = Image.open(io.BytesIO(raw_bytes))
    if img.format not in ALLOWED_FORMATS:
        raise ValueError("仅支持 JPG / PNG / WebP / GIF 格式图片")

    # Apply EXIF orientation so phone portrait photos stay upright.
    img = ImageOps.exif_transpose(img)

    # Convert palette / alpha images onto a clean dark panel background for JPEG output.
    if img.mode in ("RGBA", "LA") or (img.mode == "P" and "transparency" in img.info):
        rgba = img.convert("RGBA")
        bg = Image.new("RGBA", rgba.size, (28, 28, 28, 255))
        bg.alpha_composite(rgba)
        return bg.convert("RGB")
    if img.mode != "RGB":
        return img.convert("RGB")
    return img


def save_avatar_image(raw_bytes: bytes, settings: Settings, user_id: int) -> str:
    img = _open_and_normalize(raw_bytes, settings.max_image_bytes)
    cropped = ImageOps.fit(
        img,
        (settings.avatar_size, settings.avatar_size),
        method=Image.Resampling.LANCZOS,
    )
    filename = f"u{user_id}_{uuid.uuid4().hex[:12]}.jpg"
    dest: Path = settings.avatar_dir / filename
    cropped.save(dest, format="JPEG", quality=88, optimize=True)
    return f"/uploads/avatars/{filename}"


def save_chat_image(raw_bytes: bytes, settings: Settings) -> SavedChatImage:
    img = _open_and_normalize(raw_bytes, settings.max_image_bytes)

    full = img.copy()
    full.thumbnail(
        (settings.full_max_side, settings.full_max_side),
        Image.Resampling.LANCZOS,
    )

    thumb = full.copy()
    thumb.thumbnail(
        (settings.thumb_max_side, settings.thumb_max_side),
        Image.Resampling.LANCZOS,
    )

    stem = uuid.uuid4().hex[:16]
    full_name = f"{stem}.jpg"
    thumb_name = f"{stem}_thumb.jpg"

    full.save(settings.image_dir / full_name, format="JPEG", quality=86, optimize=True)
    thumb.save(settings.image_dir / thumb_name, format="JPEG", quality=78, optimize=True)

    return SavedChatImage(
        image_url=f"/uploads/images/{full_name}",
        thumb_url=f"/uploads/images/{thumb_name}",
        width=full.width,
        height=full.height,
    )


def delete_upload_url(url: str, settings: Settings) -> None:
    if not url or not isinstance(url, str):
        return
    prefix = "/uploads/"
    if not url.startswith(prefix):
        return
    rel = url[len(prefix) :]
    if not rel or "\\" in rel or ".." in rel:
        return
    parts = rel.split("/")
    if len(parts) != 2:
        return
    subdir, filename = parts
    if subdir not in ("avatars", "images") or not filename or filename in (".", ".."):
        return

    allowed_parent = (
        settings.avatar_dir.resolve()
        if subdir == "avatars"
        else settings.image_dir.resolve()
    )
    upload_root = settings.upload_dir.resolve()
    target = (allowed_parent / filename).resolve()

    if target.parent != allowed_parent:
        return
    try:
        target.relative_to(upload_root)
    except ValueError:
        return

    try:
        if target.is_file():
            target.unlink(missing_ok=True)
    except OSError:
        pass


def dir_stats(path: Path) -> tuple[int, int]:
    if not path.exists():
        return 0, 0
    file_count = 0
    total_bytes = 0
    for item in path.rglob("*"):
        if item.is_file():
            file_count += 1
            try:
                total_bytes += item.stat().st_size
            except OSError:
                pass
    return file_count, total_bytes
