from __future__ import annotations

import asyncio
import shutil
import time
from pathlib import Path
from typing import Any

from .config import Settings
from .db import ChatDB, now_ms
from .media import dir_stats


class InsufficientStorageError(Exception):
    pass


_INT_BOUNDS: dict[str, tuple[int, int]] = {
    "cleanup_interval_minutes": (5, 10080),
    "image_max_age_days": (0, 3650),
    "max_uploads_mb": (0, 1048576),
    "min_free_disk_mb": (0, 1048576),
    "hard_stop_free_disk_mb": (0, 1048576),
    "message_max_age_days": (0, 3650),
}

_POLICY_DB_KEYS: dict[str, str] = {
    "auto_cleanup_enabled": "storage_auto_cleanup_enabled",
    "cleanup_interval_minutes": "storage_cleanup_interval_minutes",
    "image_max_age_days": "storage_image_max_age_days",
    "max_uploads_mb": "storage_max_uploads_mb",
    "min_free_disk_mb": "storage_min_free_disk_mb",
    "hard_stop_free_disk_mb": "storage_hard_stop_free_disk_mb",
    "message_max_age_days": "storage_message_max_age_days",
}


class StorageManager:
    def __init__(self, settings: Settings, db: ChatDB) -> None:
        self.settings = settings
        self.db = db
        self._lock = asyncio.Lock()
        self._last_cleanup: dict[str, Any] | None = None
        self._seed_defaults()

    def _seed_defaults(self) -> None:
        self.db.seed_setting(
            "storage_auto_cleanup_enabled",
            "1" if self.settings.storage_auto_cleanup_enabled else "0",
        )
        self.db.seed_setting(
            "storage_cleanup_interval_minutes",
            str(self.settings.storage_cleanup_interval_minutes),
        )
        self.db.seed_setting(
            "storage_image_max_age_days",
            str(self.settings.storage_image_max_age_days),
        )
        self.db.seed_setting(
            "storage_max_uploads_mb",
            str(self.settings.storage_max_uploads_mb),
        )
        self.db.seed_setting(
            "storage_min_free_disk_mb",
            str(self.settings.storage_min_free_disk_mb),
        )
        self.db.seed_setting(
            "storage_hard_stop_free_disk_mb",
            str(self.settings.storage_hard_stop_free_disk_mb),
        )
        self.db.seed_setting(
            "storage_message_max_age_days",
            str(self.settings.storage_message_max_age_days),
        )

    def _read_bool_setting(self, key: str, default: bool) -> bool:
        raw = self.db.get_setting(key, "1" if default else "0").strip().lower()
        if raw in {"1", "true", "yes", "on"}:
            return True
        if raw in {"0", "false", "no", "off"}:
            return False
        return default

    def _read_int_setting(self, key: str, default: int, policy_field: str) -> int:
        raw = self.db.get_setting(key, str(default)).strip()
        try:
            val = int(raw)
        except ValueError:
            return default
        low, high = _INT_BOUNDS[policy_field]
        if val < low or val > high:
            return default
        return val

    def get_policy(self) -> dict[str, Any]:
        return {
            "auto_cleanup_enabled": self._read_bool_setting(
                "storage_auto_cleanup_enabled",
                self.settings.storage_auto_cleanup_enabled,
            ),
            "cleanup_interval_minutes": self._read_int_setting(
                "storage_cleanup_interval_minutes",
                self.settings.storage_cleanup_interval_minutes,
                "cleanup_interval_minutes",
            ),
            "image_max_age_days": self._read_int_setting(
                "storage_image_max_age_days",
                self.settings.storage_image_max_age_days,
                "image_max_age_days",
            ),
            "max_uploads_mb": self._read_int_setting(
                "storage_max_uploads_mb",
                self.settings.storage_max_uploads_mb,
                "max_uploads_mb",
            ),
            "min_free_disk_mb": self._read_int_setting(
                "storage_min_free_disk_mb",
                self.settings.storage_min_free_disk_mb,
                "min_free_disk_mb",
            ),
            "hard_stop_free_disk_mb": self._read_int_setting(
                "storage_hard_stop_free_disk_mb",
                self.settings.storage_hard_stop_free_disk_mb,
                "hard_stop_free_disk_mb",
            ),
            "message_max_age_days": self._read_int_setting(
                "storage_message_max_age_days",
                self.settings.storage_message_max_age_days,
                "message_max_age_days",
            ),
        }

    def update_policy(self, updates: dict[str, Any]) -> dict[str, Any]:
        if not isinstance(updates, dict):
            raise ValueError("无效的存储策略格式")

        for key in updates:
            if key not in _POLICY_DB_KEYS:
                raise ValueError(f"未知的存储策略字段: {key}")

        current = self.get_policy()
        merged: dict[str, Any] = {**current, **updates}

        if not isinstance(merged["auto_cleanup_enabled"], bool):
            raise ValueError("auto_cleanup_enabled 必须为布尔值")

        for field, (low, high) in _INT_BOUNDS.items():
            val = merged[field]
            if not isinstance(val, int) or isinstance(val, bool):
                raise ValueError(f"{field} 必须为整数")
            if val < low or val > high:
                raise ValueError(f"{field} 必须在 {low} 到 {high} 之间")

        if (
            merged["min_free_disk_mb"] > 0
            and merged["hard_stop_free_disk_mb"] > merged["min_free_disk_mb"]
        ):
            raise ValueError(
                "hard_stop_free_disk_mb 不能大于 min_free_disk_mb"
            )

        for field in updates:
            db_key = _POLICY_DB_KEYS[field]
            val = merged[field]
            if field == "auto_cleanup_enabled":
                self.db.set_setting(db_key, "1" if val else "0")
            else:
                self.db.set_setting(db_key, str(val))

        return self.get_policy()

    def _resolve_upload_url(self, url: str) -> Path | None:
        if not url or not isinstance(url, str):
            return None
        prefix = "/uploads/"
        if not url.startswith(prefix):
            return None
        rel = url[len(prefix) :]
        if not rel or "\\" in rel or ".." in rel:
            return None
        parts = rel.split("/")
        if len(parts) != 2:
            return None
        subdir, filename = parts
        if subdir not in ("avatars", "images") or not filename or filename in (".", ".."):
            return None

        allowed_parent = (
            self.settings.avatar_dir.resolve()
            if subdir == "avatars"
            else self.settings.image_dir.resolve()
        )
        upload_root = self.settings.upload_dir.resolve()
        target = (allowed_parent / filename).resolve()

        if target.parent != allowed_parent:
            return None
        try:
            target.relative_to(upload_root)
        except ValueError:
            return None
        return target

    def _delete_upload_url_bytes(self, url: str) -> tuple[int, int]:
        target = self._resolve_upload_url(url)
        if target is None:
            return 0, 0
        try:
            if target.is_file():
                size = target.stat().st_size
                target.unlink(missing_ok=True)
                return 1, int(size)
        except OSError:
            pass
        return 0, 0

    def get_disk_usage(self) -> dict[str, Any]:
        usage = shutil.disk_usage(self.settings.data_dir)
        disk_total_bytes = int(usage.total)
        disk_used_bytes = int(usage.used)
        disk_free_bytes = int(usage.free)
        disk_used_percent = (
            round((disk_used_bytes / disk_total_bytes) * 100.0, 2)
            if disk_total_bytes > 0
            else 0.0
        )

        db_size_bytes = (
            self.settings.db_path.stat().st_size if self.settings.db_path.exists() else 0
        )
        wal_size_bytes = (
            self.settings.db_wal_path.stat().st_size
            if self.settings.db_wal_path.exists()
            else 0
        )
        shm_size_bytes = (
            self.settings.db_shm_path.stat().st_size
            if self.settings.db_shm_path.exists()
            else 0
        )

        avatar_count, avatar_bytes = dir_stats(self.settings.avatar_dir)
        image_count, image_bytes = dir_stats(self.settings.image_dir)
        upload_file_count = avatar_count + image_count
        upload_total_bytes = avatar_bytes + image_bytes

        policy = self.get_policy()
        uploads_quota_bytes = int(policy["max_uploads_mb"]) * 1024 * 1024
        uploads_used_percent = (
            round((upload_total_bytes / uploads_quota_bytes) * 100.0, 2)
            if uploads_quota_bytes > 0
            else 0.0
        )

        return {
            "disk_total_bytes": disk_total_bytes,
            "disk_used_bytes": disk_used_bytes,
            "disk_free_bytes": disk_free_bytes,
            "disk_used_percent": disk_used_percent,
            "db_size_bytes": int(db_size_bytes),
            "wal_size_bytes": int(wal_size_bytes),
            "shm_size_bytes": int(shm_size_bytes),
            "avatar_count": int(avatar_count),
            "avatar_bytes": int(avatar_bytes),
            "image_count": int(image_count),
            "image_bytes": int(image_bytes),
            "upload_file_count": int(upload_file_count),
            "upload_total_bytes": int(upload_total_bytes),
            "uploads_quota_bytes": int(uploads_quota_bytes),
            "uploads_used_percent": uploads_used_percent,
        }

    def get_status(self) -> dict[str, Any]:
        return {
            "policy": self.get_policy(),
            "stats": self.get_disk_usage(),
            "last_cleanup": self._last_cleanup,
        }

    def _run_cleanup_sync(
        self,
        *,
        trigger: str,
        include_orphans: bool,
        vacuum: bool,
        override_image_max_age_days: int | None,
    ) -> dict[str, Any]:
        started_mono = time.monotonic()
        policy = self.get_policy()
        effective_age_days = (
            int(policy["image_max_age_days"])
            if override_image_max_age_days is None
            else int(override_image_max_age_days)
        )

        expired_image_messages = 0
        quota_expired_messages = 0
        disk_emergency_expired_messages = 0
        orphan_files_deleted = 0
        deleted_messages = 0
        deleted_files = 0
        freed_bytes = 0
        wal_checkpointed = 0
        vacuumed = 0

        # 1. Age-based image expiration
        if effective_age_days > 0:
            cutoff_ms = now_ms() - effective_age_days * 86_400_000
            while True:
                batch = self.db.list_active_image_messages(
                    older_than_ms=cutoff_ms,
                    limit=200,
                )
                if not batch:
                    break
                batch_ids: list[int] = []
                for row in batch:
                    batch_ids.append(int(row["id"]))
                    for url_key in ("image_url", "thumb_url"):
                        url = str(row.get(url_key) or "")
                        if url:
                            fc, fb = self._delete_upload_url_bytes(url)
                            deleted_files += fc
                            freed_bytes += fb
                changed = self.db.expire_message_media(batch_ids)
                expired_image_messages += changed
                if changed == 0:
                    break

        # 2. Uploads quota FIFO (90% low-water mark)
        max_uploads_mb = int(policy["max_uploads_mb"])
        if max_uploads_mb > 0:
            quota_bytes = max_uploads_mb * 1024 * 1024
            low_water_bytes = int(quota_bytes * 0.90)
            _, avatar_bytes = dir_stats(self.settings.avatar_dir)
            _, image_bytes = dir_stats(self.settings.image_dir)
            upload_total_bytes = avatar_bytes + image_bytes
            if upload_total_bytes > quota_bytes:
                while upload_total_bytes > low_water_bytes:
                    batch = self.db.list_active_image_messages(limit=100)
                    if not batch:
                        break
                    batch_ids = []
                    for row in batch:
                        batch_ids.append(int(row["id"]))
                        row_freed = 0
                        for url_key in ("image_url", "thumb_url"):
                            url = str(row.get(url_key) or "")
                            if url:
                                fc, fb = self._delete_upload_url_bytes(url)
                                deleted_files += fc
                                freed_bytes += fb
                                row_freed += fb
                        upload_total_bytes = max(0, upload_total_bytes - row_freed)
                        if upload_total_bytes <= low_water_bytes:
                            break
                    changed = self.db.expire_message_media(batch_ids)
                    quota_expired_messages += changed
                    expired_image_messages += changed
                    if changed == 0:
                        break
                    _, avatar_bytes = dir_stats(self.settings.avatar_dir)
                    _, image_bytes = dir_stats(self.settings.image_dir)
                    upload_total_bytes = avatar_bytes + image_bytes

        # 3. Disk free emergency FIFO
        min_free_disk_mb = int(policy["min_free_disk_mb"])
        if min_free_disk_mb > 0:
            min_free_bytes = min_free_disk_mb * 1024 * 1024
            while shutil.disk_usage(self.settings.data_dir).free < min_free_bytes:
                batch = self.db.list_active_image_messages(limit=50)
                if not batch:
                    break
                batch_ids = []
                for row in batch:
                    batch_ids.append(int(row["id"]))
                    for url_key in ("image_url", "thumb_url"):
                        url = str(row.get(url_key) or "")
                        if url:
                            fc, fb = self._delete_upload_url_bytes(url)
                            deleted_files += fc
                            freed_bytes += fb
                changed = self.db.expire_message_media(batch_ids)
                disk_emergency_expired_messages += changed
                expired_image_messages += changed
                if changed == 0:
                    break

        # 4. Orphan file GC
        if include_orphans:
            referenced = self.db.list_referenced_upload_urls()
            cutoff_mtime = time.time() - 600.0
            for subdir, directory in (
                ("images", self.settings.image_dir),
                ("avatars", self.settings.avatar_dir),
            ):
                if not directory.exists():
                    continue
                dir_resolved = directory.resolve()
                for item in directory.iterdir():
                    try:
                        if not item.is_file():
                            continue
                        if item.resolve().parent != dir_resolved:
                            continue
                        st = item.stat()
                        if st.st_mtime > cutoff_mtime:
                            continue
                        url = f"/uploads/{subdir}/{item.name}"
                        if url not in referenced:
                            size = int(st.st_size)
                            item.unlink(missing_ok=True)
                            orphan_files_deleted += 1
                            deleted_files += 1
                            freed_bytes += size
                    except OSError:
                        pass

        # 5. Message retention deletion
        message_max_age_days = int(policy["message_max_age_days"])
        if message_max_age_days > 0:
            msg_cutoff_ms = now_ms() - message_max_age_days * 86_400_000
            del_count, media_urls = self.db.delete_messages_older_than(msg_cutoff_ms)
            deleted_messages += del_count
            for url in media_urls:
                fc, fb = self._delete_upload_url_bytes(url)
                deleted_files += fc
                freed_bytes += fb

        # 6. SQLite maintenance
        if vacuum or expired_image_messages > 0 or deleted_messages > 0:
            do_vacuum = bool(
                vacuum or expired_image_messages >= 50 or deleted_messages >= 50
            )
            maint = self.db.maintain_database(vacuum=do_vacuum)
            wal_checkpointed = maint["wal_checkpointed"]
            vacuumed = maint["vacuumed"]

        duration_ms = int((time.monotonic() - started_mono) * 1000)
        report: dict[str, Any] = {
            "trigger": trigger,
            "ran_at_ms": now_ms(),
            "duration_ms": duration_ms,
            "expired_image_messages": expired_image_messages,
            "quota_expired_messages": quota_expired_messages,
            "disk_emergency_expired_messages": disk_emergency_expired_messages,
            "orphan_files_deleted": orphan_files_deleted,
            "deleted_messages": deleted_messages,
            "deleted_files": deleted_files,
            "freed_bytes": freed_bytes,
            "wal_checkpointed": wal_checkpointed,
            "vacuumed": vacuumed,
        }
        self._last_cleanup = report
        return report

    async def run_cleanup(
        self,
        *,
        trigger: str = "manual",
        include_orphans: bool = True,
        vacuum: bool = False,
        override_image_max_age_days: int | None = None,
    ) -> dict[str, Any]:
        async with self._lock:
            return await asyncio.to_thread(
                self._run_cleanup_sync,
                trigger=trigger,
                include_orphans=include_orphans,
                vacuum=vacuum,
                override_image_max_age_days=override_image_max_age_days,
            )

    async def ensure_space_for_upload(self, incoming_bytes: int) -> None:
        policy = self.get_policy()
        min_free_bytes = int(policy["min_free_disk_mb"]) * 1024 * 1024
        hard_stop_bytes = int(policy["hard_stop_free_disk_mb"]) * 1024 * 1024

        free = shutil.disk_usage(self.settings.data_dir).free
        if min_free_bytes > 0 and free < min_free_bytes:
            await self.run_cleanup(
                trigger="upload_guard",
                include_orphans=True,
                vacuum=False,
            )
            free = shutil.disk_usage(self.settings.data_dir).free

        if hard_stop_bytes > 0 and (
            free < hard_stop_bytes or free - max(0, incoming_bytes) < hard_stop_bytes
        ):
            raise InsufficientStorageError(
                "服务器磁盘可用空间不足，已暂停图片上传，文字消息不受影响"
            )
