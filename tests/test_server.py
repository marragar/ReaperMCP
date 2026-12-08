"""Tests for MCP server tool registration and end-to-end tool execution."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path

import pytest

from mcp_reaper.bridge import ReaperBridge, set_bridge
from mcp_reaper.server import create_server


EXPECTED_TOOLS = {
    "ping_reaper",
    "run_action",
    "execute_lua",
    "get_project_info",
    "transport",
    "set_cursor_position",
    "set_loop_points",
    "set_tempo",
    "save_project",
    "undo",
    "redo",
    "list_markers_and_regions",
    "add_marker_or_region",
    "delete_marker_or_region",
    "list_tracks",
    "create_track",
    "delete_track",
    "set_track_properties",
    "get_track_sends",
    "create_track_send",
    "delete_track_send",
    "list_items",
    "create_midi_item",
    "insert_audio_file",
    "modify_item",
    "split_item",
    "get_midi_notes",
    "insert_midi_notes",
    "clear_midi_notes",
    "insert_midi_cc",
    "get_midi_cc",
    "list_track_fx",
    "add_track_fx",
    "remove_track_fx",
    "set_fx_enabled",
    "list_fx_params",
    "set_fx_param",
    "set_fx_preset",
    "show_fx_ui",
    "list_track_envelopes",
    "get_envelope_points",
    "add_envelope_points",
    "clear_envelope_points",
    "render_project",
    "get_track_meters",
    "render_preview_clip",
    "analyze_mix",
}


async def test_all_expected_tools_are_registered():
    server = create_server()
    tools = await server.list_tools()
    tool_names = {t.name for t in tools}
    missing = EXPECTED_TOOLS - tool_names
    assert not missing, f"Missing tools: {missing}"


async def test_resources_are_registered():
    server = create_server()
    resources = await server.list_resources()
    uris = {str(r.uri) for r in resources}
    assert "reaper://project/info" in uris
    assert "reaper://tracks" in uris


async def test_tool_call_end_to_end(tmp_path: Path):
    bridge = ReaperBridge(ipc_dir=tmp_path, default_timeout=2.0, poll_interval=0.01)
    set_bridge(bridge)
    server = create_server()

    received: list[dict] = []

    async def responder():
        while True:
            for req_file in sorted(tmp_path.glob("req_*.json")):
                req = json.loads(req_file.read_text(encoding="utf-8"))
                req_file.unlink(missing_ok=True)
                received.append(req)
                res = {"id": req["id"], "ok": True, "result": {"index": 0, "name": req["params"].get("name")}}
                (tmp_path / f"res_{req['id']}.json").write_text(json.dumps(res), encoding="utf-8")
            await asyncio.sleep(0.01)

    task = asyncio.create_task(responder())
    try:
        result = await server.call_tool("create_track", {"name": "Synth Lead", "volume_db": -6.0})
        assert received[0]["action"] == "create_track"
        assert received[0]["params"] == {"name": "Synth Lead", "volume_db": -6.0}
        text = result.content[0].text if hasattr(result, "content") else result[0][0].text
        assert "Synth Lead" in text
    finally:
        task.cancel()
        with pytest.raises(asyncio.CancelledError):
            await task
        set_bridge(None)


def test_analyze_wav_file_sine(tmp_path: Path):
    import struct
    import wave

    import numpy as np

    from mcp_reaper.tools.analysis import analyze_wav_file

    sr = 44100
    t = np.linspace(0.0, 1.0, sr, endpoint=False)
    # 1 kHz stereo sine at -6 dBFS
    amp = 0.5
    sine = (amp * np.sin(2.0 * np.pi * 1000.0 * t) * 32767.0).astype("<i2")
    stereo = np.column_stack([sine, sine]).reshape(-1)

    wav_path = tmp_path / "sine_1k.wav"
    with wave.open(str(wav_path), "wb") as wf:
        wf.setnchannels(2)
        wf.setsampwidth(2)
        wf.setframerate(sr)
        wf.writeframes(struct.pack(f"<{len(stereo)}h", *stereo))

    report = analyze_wav_file(wav_path)
    assert report["sample_rate"] == 44100
    assert report["channels"] == 2
    assert -6.5 <= report["loudness"]["peak_db"] <= -5.5
    assert report["stereo"]["correlation"] > 0.99
    assert report["spectral_bands"]["mids_500_2000hz"]["energy_pct"] > 90.0
    assert 980.0 <= report["top_resonant_peaks"][0]["freq_hz"] <= 1020.0
