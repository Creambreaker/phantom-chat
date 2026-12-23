from __future__ import annotations

import time
from collections import defaultdict
from typing import Any

from fastapi import WebSocket


class ConnectionManager:
    def __init__(self) -> None:
        self._sockets_by_user: dict[int, set[WebSocket]] = defaultdict(set)
        self.last_activity: dict[WebSocket, float] = {}

    def touch(self, ws: WebSocket) -> None:
        self.last_activity[ws] = time.monotonic()

    async def connect(self, user_id: int, ws: WebSocket) -> bool:
        await ws.accept()
        was_online = bool(self._sockets_by_user.get(user_id))
        self._sockets_by_user[user_id].add(ws)
        self.touch(ws)
        return not was_online

    def disconnect(self, user_id: int, ws: WebSocket) -> bool:
        self.last_activity.pop(ws, None)
        sockets = self._sockets_by_user.get(user_id)
        if not sockets:
            return False
        sockets.discard(ws)
        if not sockets:
            self._sockets_by_user.pop(user_id, None)
            return True
        return False

    async def close_user_sockets(self, user_id: int, code: int = 4401) -> None:
        sockets = list(self._sockets_by_user.pop(user_id, ()))
        for ws in sockets:
            self.last_activity.pop(ws, None)
            try:
                await ws.close(code=code)
            except Exception:
                pass

    async def prune_stale_sockets(self, timeout_seconds: float) -> bool:
        now = time.monotonic()
        stale: list[tuple[int, WebSocket]] = []
        for user_id, sockets in list(self._sockets_by_user.items()):
            for ws in list(sockets):
                last = self.last_activity.get(ws, now)
                if now - last > timeout_seconds:
                    stale.append((user_id, ws))

        if not stale:
            return False

        for user_id, ws in stale:
            self.disconnect(user_id, ws)
            try:
                await ws.close(code=4408)
            except Exception:
                pass
        return True

    def online_user_ids(self) -> list[int]:
        return sorted(self._sockets_by_user.keys())

    def online_count(self) -> int:
        return len(self._sockets_by_user)

    async def broadcast(self, payload: dict[str, Any]) -> None:
        stale: list[tuple[int, WebSocket]] = []
        for user_id, sockets in list(self._sockets_by_user.items()):
            for ws in list(sockets):
                try:
                    await ws.send_json(payload)
                except Exception:
                    stale.append((user_id, ws))

        for user_id, ws in stale:
            self.disconnect(user_id, ws)
