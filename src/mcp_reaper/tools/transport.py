"""Transport, project state, tempo, undo/redo, markers & regions tools."""

from __future__ import annotations

from typing import Any, Literal

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_transport_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def get_project_info() -> dict[str, Any]:
        """Get current REAPER project info: name, path, tempo, time signature, play state, cursor, loop, track count."""
        return await get_bridge().call("get_project_info")

    @mcp.tool()
    async def transport(
        command: Literal["play", "stop", "pause", "record", "toggle_repeat", "goto_start", "goto_end"],
    ) -> dict[str, Any]:
        """Control REAPER transport playback (play, stop, pause, record, toggle_repeat, goto_start, goto_end)."""
        return await get_bridge().call("transport_action", {"command": command})

    @mcp.tool()
    async def set_cursor_position(
        position_sec: float | None = None,
        position_beats: float | None = None,
        seek_play: bool = False,
    ) -> dict[str, Any]:
        """Move the REAPER edit cursor to a position in seconds or quarter-note beats."""
        params: dict[str, Any] = {"seek_play": seek_play}
        if position_sec is not None:
            params["position_sec"] = position_sec
        if position_beats is not None:
            params["position_beats"] = position_beats
        return await get_bridge().call("set_cursor_position", params)

    @mcp.tool()
    async def set_loop_points(
        start_sec: float | None = None,
        end_sec: float | None = None,
        repeat_enabled: bool | None = None,
        set_time_selection: bool = True,
    ) -> dict[str, Any]:
        """Set loop points (and optionally time selection) in seconds and toggle repeat."""
        params: dict[str, Any] = {"set_time_selection": set_time_selection}
        if start_sec is not None:
            params["start_sec"] = start_sec
        if end_sec is not None:
            params["end_sec"] = end_sec
        if repeat_enabled is not None:
            params["repeat_enabled"] = repeat_enabled
        return await get_bridge().call("set_loop_points", params)

    @mcp.tool()
    async def set_tempo(
        bpm: float,
        time_sec: float = 0.0,
        numerator: int | None = None,
        denominator: int | None = None,
    ) -> dict[str, Any]:
        """Set project tempo in BPM, optionally adding a tempo/time-signature marker at time_sec."""
        params: dict[str, Any] = {"bpm": bpm, "time_sec": time_sec}
        if numerator is not None:
            params["numerator"] = numerator
        if denominator is not None:
            params["denominator"] = denominator
        return await get_bridge().call("set_tempo", params)

    @mcp.tool()
    async def save_project(save_as: bool = False) -> dict[str, Any]:
        """Save the current REAPER project (set save_as=True to open Save As dialog)."""
        return await get_bridge().call("save_project", {"save_as": save_as})

    @mcp.tool()
    async def undo(steps: int = 1) -> dict[str, Any]:
        """Undo the last N actions in REAPER."""
        return await get_bridge().call("undo", {"steps": steps})

    @mcp.tool()
    async def redo(steps: int = 1) -> dict[str, Any]:
        """Redo the last N undone actions in REAPER."""
        return await get_bridge().call("redo", {"steps": steps})

    @mcp.tool()
    async def list_markers_and_regions() -> dict[str, Any]:
        """List all project markers and regions with their IDs, positions, end times, names, and colors."""
        return await get_bridge().call("list_markers_and_regions")

    @mcp.tool()
    async def add_marker_or_region(
        name: str,
        pos_sec: float | None = None,
        is_region: bool = False,
        end_sec: float | None = None,
        color: str | None = None,
        id: int | None = None,
    ) -> dict[str, Any]:
        """Add a marker or region at pos_sec (defaults to edit cursor). Color is optional hex like '#FF5500'."""
        params: dict[str, Any] = {"name": name, "is_region": is_region}
        if pos_sec is not None:
            params["pos_sec"] = pos_sec
        if end_sec is not None:
            params["end_sec"] = end_sec
        if color is not None:
            params["color"] = color
        if id is not None:
            params["id"] = id
        return await get_bridge().call("add_marker_or_region", params)

    @mcp.tool()
    async def delete_marker_or_region(id: int, is_region: bool = False) -> dict[str, Any]:
        """Delete a project marker or region by its displayed ID number."""
        return await get_bridge().call("delete_marker_or_region", {"id": id, "is_region": is_region})
