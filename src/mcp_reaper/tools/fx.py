"""FX, plugins (VST/AU/CLAP/JSFX), parameters, and presets tools."""

from __future__ import annotations

from typing import Any

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_fx_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def list_track_fx(track_index: int) -> dict[str, Any]:
        """List all FX plugins on a track (use track_index=-1 for Master track)."""
        return await get_bridge().call("list_track_fx", {"track_index": track_index})

    @mcp.tool()
    async def add_track_fx(
        track_index: int,
        fx_name: str,
        position: int | None = None,
    ) -> dict[str, Any]:
        """Add an FX plugin by name (e.g. 'ReaEQ', 'ReaComp', 'JS:Delay', 'VST3:Vital') to a track (-1 for Master)."""
        params: dict[str, Any] = {"track_index": track_index, "fx_name": fx_name}
        if position is not None:
            params["position"] = position
        return await get_bridge().call("add_track_fx", params)

    @mcp.tool()
    async def remove_track_fx(track_index: int, fx_index: int) -> dict[str, Any]:
        """Remove an FX plugin from a track by 0-based fx_index."""
        return await get_bridge().call(
            "remove_track_fx",
            {"track_index": track_index, "fx_index": fx_index},
        )

    @mcp.tool()
    async def set_fx_enabled(track_index: int, fx_index: int, enabled: bool) -> dict[str, Any]:
        """Enable (True) or bypass (False) an FX plugin on a track."""
        return await get_bridge().call(
            "set_fx_enabled",
            {"track_index": track_index, "fx_index": fx_index, "enabled": enabled},
        )

    @mcp.tool()
    async def list_fx_params(
        track_index: int,
        fx_index: int,
        offset: int = 0,
        limit: int = 100,
    ) -> dict[str, Any]:
        """List parameters of an FX plugin with normalized (0.0-1.0) and formatted values."""
        return await get_bridge().call(
            "list_fx_params",
            {
                "track_index": track_index,
                "fx_index": fx_index,
                "offset": offset,
                "limit": limit,
            },
        )

    @mcp.tool()
    async def set_fx_param(
        track_index: int,
        fx_index: int,
        value: float,
        param_index: int | None = None,
        param_name: str | None = None,
    ) -> dict[str, Any]:
        """Set an FX parameter to a normalized value (0.0 to 1.0), targeting by param_index or substring param_name."""
        params: dict[str, Any] = {
            "track_index": track_index,
            "fx_index": fx_index,
            "value": value,
        }
        if param_index is not None:
            params["param_index"] = param_index
        if param_name is not None:
            params["param_name"] = param_name
        return await get_bridge().call("set_fx_param", params)

    @mcp.tool()
    async def set_fx_preset(
        track_index: int,
        fx_index: int,
        preset_name: str | None = None,
        preset_index: int | None = None,
        navigate: int | None = None,
    ) -> dict[str, Any]:
        """Load an FX preset by name, 0-based index, or relative navigation (+1 next / -1 previous)."""
        params: dict[str, Any] = {"track_index": track_index, "fx_index": fx_index}
        if preset_name is not None:
            params["preset_name"] = preset_name
        if preset_index is not None:
            params["preset_index"] = preset_index
        if navigate is not None:
            params["navigate"] = navigate
        return await get_bridge().call("set_fx_preset", params)

    @mcp.tool()
    async def show_fx_ui(track_index: int, fx_index: int, show: bool = True) -> dict[str, Any]:
        """Open (show=True) or close (show=False) the floating UI window for an FX plugin."""
        return await get_bridge().call(
            "show_fx_ui",
            {"track_index": track_index, "fx_index": fx_index, "show": show},
        )
