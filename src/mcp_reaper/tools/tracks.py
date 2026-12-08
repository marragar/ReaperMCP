"""Tracks, mixer controls, and routing/sends tools."""

from __future__ import annotations

from typing import Any

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_track_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def list_tracks() -> dict[str, Any]:
        """List all tracks in the project (plus Master track) with volume_db, pan, mute, solo, arm, FX and item counts."""
        return await get_bridge().call("list_tracks")

    @mcp.tool()
    async def create_track(
        name: str | None = None,
        index: int | None = None,
        volume_db: float | None = None,
        pan: float | None = None,
        color: str | None = None,
    ) -> dict[str, Any]:
        """Create a new track at index (0-based; appends to end if omitted). Pan is -1.0 (L) to 1.0 (R), color is '#RRGGBB'."""
        params: dict[str, Any] = {}
        if name is not None:
            params["name"] = name
        if index is not None:
            params["index"] = index
        if volume_db is not None:
            params["volume_db"] = volume_db
        if pan is not None:
            params["pan"] = pan
        if color is not None:
            params["color"] = color
        return await get_bridge().call("create_track", params)

    @mcp.tool()
    async def delete_track(track_index: int) -> dict[str, Any]:
        """Delete a track by 0-based track_index."""
        return await get_bridge().call("delete_track", {"track_index": track_index})

    @mcp.tool()
    async def set_track_properties(
        track_index: int,
        name: str | None = None,
        volume_db: float | None = None,
        pan: float | None = None,
        mute: bool | None = None,
        solo: bool | None = None,
        rec_arm: bool | None = None,
        color: str | None = None,
        folder_depth: int | None = None,
        selected: bool | None = None,
    ) -> dict[str, Any]:
        """Update track mixer/metadata properties. Use track_index=-1 for Master track.
        folder_depth: 1=start folder, 0=normal, -1=end folder.
        """
        params: dict[str, Any] = {"track_index": track_index}
        for key, val in [
            ("name", name),
            ("volume_db", volume_db),
            ("pan", pan),
            ("mute", mute),
            ("solo", solo),
            ("rec_arm", rec_arm),
            ("color", color),
            ("folder_depth", folder_depth),
            ("selected", selected),
        ]:
            if val is not None:
                params[key] = val
        return await get_bridge().call("set_track_properties", params)

    @mcp.tool()
    async def get_track_sends(track_index: int) -> dict[str, Any]:
        """List all routing sends from a track."""
        return await get_bridge().call("get_track_sends", {"track_index": track_index})

    @mcp.tool()
    async def create_track_send(
        src_track_index: int,
        dst_track_index: int,
        volume_db: float = 0.0,
        pan: float = 0.0,
        mute: bool = False,
        send_mode: int = 0,
    ) -> dict[str, Any]:
        """Create an audio/MIDI send from src_track_index to dst_track_index.
        send_mode: 0=post-fader, 1=pre-FX, 3=post-FX (pre-fader).
        """
        return await get_bridge().call(
            "create_track_send",
            {
                "src_track_index": src_track_index,
                "dst_track_index": dst_track_index,
                "volume_db": volume_db,
                "pan": pan,
                "mute": mute,
                "send_mode": send_mode,
            },
        )

    @mcp.tool()
    async def delete_track_send(track_index: int, send_index: int) -> dict[str, Any]:
        """Remove a send from a track by its 0-based send_index."""
        return await get_bridge().call(
            "delete_track_send",
            {"track_index": track_index, "send_index": send_index},
        )
