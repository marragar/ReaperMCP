"""Async file-based JSON IPC client for communicating with mcp_reaper_bridge.lua."""

from __future__ import annotations

import asyncio
import json
import os
import platform
import tempfile
import time
import uuid
from pathlib import Path
from typing import Any


class ReaperBridgeError(Exception):
    """Base error for REAPER bridge communication."""


class ReaperConnectionError(ReaperBridgeError):
    """Raised when REAPER or the Lua bridge script is not responding."""


class ReaperActionError(ReaperBridgeError):
    """Raised when REAPER returns an error while executing an action."""


def get_default_ipc_dir() -> Path:
    """Resolve the IPC directory matching lua/mcp_reaper_bridge.lua."""
    env_dir = os.environ.get("MCP_REAPER_IPC_DIR")
    if env_dir:
        return Path(env_dir)
    if platform.system() == "Windows":
        return Path(tempfile.gettempdir()) / "mcp_reaper_ipc"
    return Path("/tmp/mcp_reaper_ipc")


class ReaperBridge:
    """Async client that sends JSON commands to the REAPER Lua bridge."""

    def __init__(
        self,
        ipc_dir: Path | str | None = None,
        default_timeout: float = 10.0,
        poll_interval: float = 0.015,
    ) -> None:
        self.ipc_dir = Path(ipc_dir) if ipc_dir is not None else get_default_ipc_dir()
        self.default_timeout = default_timeout
        self.poll_interval = poll_interval
        self.ipc_dir.mkdir(parents=True, exist_ok=True)

    def read_heartbeat(self) -> dict[str, Any] | None:
        """Read heartbeat.json if present and valid."""
        hb_path = self.ipc_dir / "heartbeat.json"
        if not hb_path.exists():
            return None
        try:
            data = json.loads(hb_path.read_text(encoding="utf-8"))
            if isinstance(data, dict):
                return data
        except (OSError, json.JSONDecodeError):
            return None
        return None

    def is_bridge_alive(self, max_age_sec: float = 5.0) -> bool:
        """Return True if heartbeat.json was updated recently."""
        hb = self.read_heartbeat()
        if not hb or not hb.get("alive"):
            return False
        ts = hb.get("timestamp")
        if not isinstance(ts, (int, float)):
            return False
        return (time.time() - float(ts)) <= max_age_sec

    async def call(
        self,
        action: str,
        params: dict[str, Any] | None = None,
        timeout: float | None = None,
    ) -> Any:
        """Send an action to the REAPER Lua bridge and await its JSON response."""
        self.ipc_dir.mkdir(parents=True, exist_ok=True)
        req_id = f"{int(time.time() * 1000)}_{uuid.uuid4().hex[:8]}"
        req_path = self.ipc_dir / f"req_{req_id}.json"
        tmp_path = self.ipc_dir / f"req_{req_id}.json.tmp"
        res_path = self.ipc_dir / f"res_{req_id}.json"

        payload = {
            "id": req_id,
            "action": action,
            "params": params or {},
        }

        tmp_path.write_text(json.dumps(payload, ensure_ascii=False), encoding="utf-8")
        os.replace(tmp_path, req_path)

        effective_timeout = timeout if timeout is not None else self.default_timeout
        deadline = time.monotonic() + effective_timeout

        try:
            while time.monotonic() < deadline:
                if res_path.exists():
                    raw = res_path.read_text(encoding="utf-8", errors="replace")
                    try:
                        res_path.unlink(missing_ok=True)
                    except OSError:
                        pass
                    try:
                        data = json.loads(raw)
                    except json.JSONDecodeError as exc:
                        raise ReaperBridgeError(f"Malformed JSON response from REAPER: {exc}") from exc

                    if not data.get("ok"):
                        raise ReaperActionError(str(data.get("error", "Unknown REAPER error")))
                    return data.get("result")

                await asyncio.sleep(self.poll_interval)
        finally:
            req_path.unlink(missing_ok=True)
            tmp_path.unlink(missing_ok=True)

        hint = (
            "Make sure REAPER is open and 'mcp_reaper_bridge.lua' is running "
            f"(IPC dir: {self.ipc_dir}). Run 'mcp-reaper-install' to install the Lua bridge."
        )
        raise ReaperConnectionError(
            f"Timed out after {effective_timeout:.1f}s waiting for REAPER on action '{action}'. {hint}"
        )


_default_bridge: ReaperBridge | None = None


def get_bridge() -> ReaperBridge:
    """Return the singleton ReaperBridge instance."""
    global _default_bridge
    if _default_bridge is None:
        _default_bridge = ReaperBridge()
    return _default_bridge


def set_bridge(bridge: ReaperBridge | None) -> None:
    """Override the singleton ReaperBridge (useful for tests)."""
    global _default_bridge
    _default_bridge = bridge
