"""Tests for the file-based IPC ReaperBridge and the Lua bridge installer."""

from __future__ import annotations

import asyncio
import json
import time
from pathlib import Path

import pytest

from mcp_reaper.bridge import ReaperActionError, ReaperBridge, ReaperConnectionError
from mcp_reaper.installer import STARTUP_MARKER_START, install_bridge


async def _mock_lua_responder(ipc_dir: Path, handler):
    """Simulate mcp_reaper_bridge.lua polling req_*.json and writing res_*.json."""
    while True:
        for req_file in sorted(ipc_dir.glob("req_*.json")):
            raw = req_file.read_text(encoding="utf-8")
            req_file.unlink(missing_ok=True)
            req = json.loads(raw)
            res = handler(req)
            res_file = ipc_dir / f"res_{req['id']}.json"
            res_file.write_text(json.dumps(res), encoding="utf-8")
        await asyncio.sleep(0.01)


async def test_bridge_roundtrip_success(tmp_path: Path):
    bridge = ReaperBridge(ipc_dir=tmp_path, default_timeout=2.0, poll_interval=0.01)

    def handle(req: dict):
        return {"id": req["id"], "ok": True, "result": {"echo": req["action"], "params": req["params"]}}

    task = asyncio.create_task(_mock_lua_responder(tmp_path, handle))
    try:
        result = await bridge.call("ping", {"hello": "reaper"})
        assert result == {"echo": "ping", "params": {"hello": "reaper"}}
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task


async def test_bridge_action_error(tmp_path: Path):
    bridge = ReaperBridge(ipc_dir=tmp_path, default_timeout=2.0, poll_interval=0.01)

    def handle(req: dict):
        return {"id": req["id"], "ok": False, "error": "Track index out of range"}

    task = asyncio.create_task(_mock_lua_responder(tmp_path, handle))
    try:
        with pytest.raises(ReaperActionError, match="Track index out of range"):
            await bridge.call("delete_track", {"track_index": 99})
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task


async def test_bridge_timeout_cleans_up_request(tmp_path: Path):
    bridge = ReaperBridge(ipc_dir=tmp_path, default_timeout=0.15, poll_interval=0.01)

    with pytest.raises(ReaperConnectionError, match="Timed out"):
        await bridge.call("ping")

    assert list(tmp_path.glob("req_*.json")) == []


def test_bridge_heartbeat(tmp_path: Path):
    bridge = ReaperBridge(ipc_dir=tmp_path)
    assert bridge.is_bridge_alive() is False

    hb_path = tmp_path / "heartbeat.json"
    hb_path.write_text(json.dumps({"alive": True, "timestamp": time.time()}), encoding="utf-8")
    assert bridge.is_bridge_alive() is True

    hb_path.write_text(json.dumps({"alive": True, "timestamp": time.time() - 30}), encoding="utf-8")
    assert bridge.is_bridge_alive(max_age_sec=5.0) is False


def test_installer_copies_lua_and_autostart_is_idempotent(tmp_path: Path):
    dest = install_bridge(tmp_path, autostart=True)
    assert dest.is_file()
    assert "BRIDGE_VERSION" in dest.read_text(encoding="utf-8")

    startup = tmp_path / "Scripts" / "__startup.lua"
    assert startup.is_file()
    content1 = startup.read_text(encoding="utf-8")
    assert STARTUP_MARKER_START in content1

    # Running a second time must not duplicate the startup hook
    install_bridge(tmp_path, autostart=True)
    content2 = startup.read_text(encoding="utf-8")
    assert content2.count(STARTUP_MARKER_START) == 1
