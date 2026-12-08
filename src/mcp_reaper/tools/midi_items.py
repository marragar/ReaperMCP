"""Media items, audio insertion, MIDI notes, and MIDI CC tools."""

from __future__ import annotations

from typing import Any

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_midi_item_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def list_items(track_index: int | None = None) -> dict[str, Any]:
        """List media/MIDI items on a specific track (0-based) or across all tracks if track_index is omitted."""
        params: dict[str, Any] = {}
        if track_index is not None:
            params["track_index"] = track_index
        return await get_bridge().call("list_items", params)

    @mcp.tool()
    async def create_midi_item(
        track_index: int,
        start_beats: float | None = None,
        length_beats: float | None = None,
        start_sec: float | None = None,
        length_sec: float | None = None,
        name: str | None = None,
    ) -> dict[str, Any]:
        """Create a new MIDI item on track_index. Provide either start_beats/length_beats or start_sec/length_sec."""
        params: dict[str, Any] = {"track_index": track_index}
        if start_beats is not None:
            params["start_beats"] = start_beats
            params["length_beats"] = length_beats if length_beats is not None else 4.0
        else:
            params["start_sec"] = start_sec if start_sec is not None else 0.0
            params["length_sec"] = length_sec if length_sec is not None else 4.0
        if name is not None:
            params["name"] = name
        return await get_bridge().call("create_midi_item", params)

    @mcp.tool()
    async def insert_audio_file(
        track_index: int,
        file_path: str,
        position_sec: float | None = None,
    ) -> dict[str, Any]:
        """Insert an audio or MIDI file from disk onto track_index at position_sec (defaults to edit cursor)."""
        params: dict[str, Any] = {"track_index": track_index, "file_path": file_path}
        if position_sec is not None:
            params["position_sec"] = position_sec
        return await get_bridge().call("insert_audio_file", params)

    @mcp.tool()
    async def modify_item(
        track_index: int,
        item_index: int,
        position_sec: float | None = None,
        length_sec: float | None = None,
        muted: bool | None = None,
        name: str | None = None,
        fade_in_sec: float | None = None,
        fade_out_sec: float | None = None,
        gain_db: float | None = None,
        delete: bool = False,
    ) -> dict[str, Any]:
        """Move, resize, rename, mute, adjust fades/gain, or delete a media item."""
        params: dict[str, Any] = {
            "track_index": track_index,
            "item_index": item_index,
            "delete": delete,
        }
        for key, val in [
            ("position_sec", position_sec),
            ("length_sec", length_sec),
            ("muted", muted),
            ("name", name),
            ("fade_in_sec", fade_in_sec),
            ("fade_out_sec", fade_out_sec),
            ("gain_db", gain_db),
        ]:
            if val is not None:
                params[key] = val
        return await get_bridge().call("modify_item", params)

    @mcp.tool()
    async def split_item(
        track_index: int,
        item_index: int,
        split_position_sec: float,
    ) -> dict[str, Any]:
        """Split a media item at split_position_sec (absolute project time in seconds)."""
        return await get_bridge().call(
            "split_item",
            {
                "track_index": track_index,
                "item_index": item_index,
                "split_position_sec": split_position_sec,
            },
        )

    @mcp.tool()
    async def get_midi_notes(track_index: int, item_index: int) -> dict[str, Any]:
        """Read all MIDI notes from a MIDI item (pitch 0-127, velocity, channel, start_beats, length_beats, start_sec)."""
        return await get_bridge().call(
            "get_midi_notes",
            {"track_index": track_index, "item_index": item_index},
        )

    @mcp.tool()
    async def insert_midi_notes(
        track_index: int,
        item_index: int,
        notes: list[dict[str, Any]],
        clear_existing: bool = False,
    ) -> dict[str, Any]:
        """Batch-insert MIDI notes into a MIDI item.
        Each note dict supports: pitch (0-127, C4=60), start_beats & length_beats (relative to item start)
        OR start_sec & length_sec, velocity (1-127, default 100), channel (0-15, default 0), muted (bool).
        """
        return await get_bridge().call(
            "insert_midi_notes",
            {
                "track_index": track_index,
                "item_index": item_index,
                "notes": notes,
                "clear_existing": clear_existing,
            },
        )

    @mcp.tool()
    async def clear_midi_notes(
        track_index: int,
        item_index: int,
        pitch: int | None = None,
    ) -> dict[str, Any]:
        """Clear all MIDI notes from a MIDI item, or only notes matching a specific MIDI pitch (0-127)."""
        params: dict[str, Any] = {"track_index": track_index, "item_index": item_index}
        if pitch is not None:
            params["pitch"] = pitch
        return await get_bridge().call("clear_midi_notes", params)

    @mcp.tool()
    async def insert_midi_cc(
        track_index: int,
        item_index: int,
        events: list[dict[str, Any]],
    ) -> dict[str, Any]:
        """Batch-insert MIDI CC events into a MIDI item.
        Each event dict supports: cc_num (0-127), value (0-127), pos_beats (or pos_sec), channel (0-15, default 0).
        """
        return await get_bridge().call(
            "insert_midi_cc",
            {"track_index": track_index, "item_index": item_index, "events": events},
        )

    @mcp.tool()
    async def get_midi_cc(track_index: int, item_index: int) -> dict[str, Any]:
        """Read all MIDI CC events from a MIDI item."""
        return await get_bridge().call(
            "get_midi_cc",
            {"track_index": track_index, "item_index": item_index},
        )
