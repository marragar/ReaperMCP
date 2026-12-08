"""Automation envelopes and project rendering tools."""

from __future__ import annotations

from typing import Any, Literal

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_automation_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def list_track_envelopes(track_index: int) -> dict[str, Any]:
        """List all active automation envelopes on a track (use track_index=-1 for Master)."""
        return await get_bridge().call("list_track_envelopes", {"track_index": track_index})

    @mcp.tool()
    async def get_envelope_points(
        track_index: int,
        envelope_name: str | None = None,
        fx_index: int | None = None,
        param_index: int | None = None,
    ) -> dict[str, Any]:
        """Read automation points from a track envelope (e.g. 'Volume', 'Pan', 'Mute') or FX param envelope."""
        params: dict[str, Any] = {"track_index": track_index}
        if envelope_name is not None:
            params["envelope_name"] = envelope_name
        if fx_index is not None:
            params["fx_index"] = fx_index
        if param_index is not None:
            params["param_index"] = param_index
        return await get_bridge().call("get_envelope_points", params)

    @mcp.tool()
    async def add_envelope_points(
        track_index: int,
        points: list[dict[str, Any]],
        envelope_name: str | None = None,
        fx_index: int | None = None,
        param_index: int | None = None,
        clear_existing: bool = False,
    ) -> dict[str, Any]:
        """Add automation points to a track envelope ('Volume', 'Pan', 'Mute') or FX parameter envelope.
        Each point dict: {time_sec, value (or value_db for Volume), shape (0=linear, 1=square, 2=slow start/end, 5=bezier), tension}.
        """
        params: dict[str, Any] = {
            "track_index": track_index,
            "points": points,
            "clear_existing": clear_existing,
        }
        if envelope_name is not None:
            params["envelope_name"] = envelope_name
        if fx_index is not None:
            params["fx_index"] = fx_index
        if param_index is not None:
            params["param_index"] = param_index
        return await get_bridge().call("add_envelope_points", params)

    @mcp.tool()
    async def clear_envelope_points(
        track_index: int,
        envelope_name: str | None = None,
        fx_index: int | None = None,
        param_index: int | None = None,
        start_sec: float | None = None,
        end_sec: float | None = None,
    ) -> dict[str, Any]:
        """Delete automation points in a time range (or all points if start_sec/end_sec omitted)."""
        params: dict[str, Any] = {"track_index": track_index}
        if envelope_name is not None:
            params["envelope_name"] = envelope_name
        if fx_index is not None:
            params["fx_index"] = fx_index
        if param_index is not None:
            params["param_index"] = param_index
        if start_sec is not None:
            params["start_sec"] = start_sec
        if end_sec is not None:
            params["end_sec"] = end_sec
        return await get_bridge().call("clear_envelope_points", params)

    @mcp.tool()
    async def render_project(
        output_dir: str | None = None,
        file_pattern: str | None = None,
        bounds: Literal["custom", "entire_project", "time_selection", "regions", "selected_items"] | None = None,
        source: Literal["master", "master_and_stems", "stems"] | None = None,
        start_sec: float | None = None,
        end_sec: float | None = None,
        sample_rate: int | None = None,
        channels: int | None = None,
        trigger: bool = True,
    ) -> dict[str, Any]:
        """Configure REAPER render settings (master mix or stems) and trigger rendering.
        Set trigger=False to configure settings without starting the render immediately.
        """
        params: dict[str, Any] = {"trigger": trigger}
        for key, val in [
            ("output_dir", output_dir),
            ("file_pattern", file_pattern),
            ("bounds", bounds),
            ("source", source),
            ("start_sec", start_sec),
            ("end_sec", end_sec),
            ("sample_rate", sample_rate),
            ("channels", channels),
        ]:
            if val is not None:
                params[key] = val
        # Rendering can take significantly longer than normal commands
        return await get_bridge().call("render_project", params, timeout=120.0)
