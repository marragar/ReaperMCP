"""Audio metering, non-destructive preview rendering, and DSP mix analysis tools."""

from __future__ import annotations

import math
import struct
import time
from pathlib import Path
from typing import Any

import numpy as np
from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge

SPECTRAL_BANDS: list[tuple[str, float, float]] = [
    ("sub_20_60hz", 20.0, 60.0),
    ("bass_60_250hz", 60.0, 250.0),
    ("low_mids_250_500hz", 250.0, 500.0),
    ("mids_500_2000hz", 500.0, 2000.0),
    ("presence_2000_6000hz", 2000.0, 6000.0),
    ("air_6000_20000hz", 6000.0, 20000.0),
]


def _lin_to_db(val: float, floor_db: float = -120.0) -> float:
    if val <= 0.0:
        return floor_db
    return max(floor_db, 20.0 * math.log10(val))


def read_wav_float(path: Path) -> tuple[int, np.ndarray]:
    """Read PCM (16/24/32-bit) or IEEE float (32/64-bit) WAV file into float64 array [frames, channels]."""
    data = path.read_bytes()
    if len(data) < 12 or data[0:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError(f"Not a valid RIFF WAVE file: {path}")

    pos = 12
    audio_format = 1
    num_channels = 2
    sample_rate = 44100
    bits_per_sample = 16
    raw_audio: bytes | None = None

    while pos + 8 <= len(data):
        chunk_id = data[pos : pos + 4]
        chunk_size = struct.unpack_from("<I", data, pos + 4)[0]
        chunk_start = pos + 8
        chunk_end = chunk_start + chunk_size

        if chunk_id == b"fmt ":
            audio_format, num_channels, sample_rate, _, _, bits_per_sample = struct.unpack_from(
                "<HHIIHH", data, chunk_start
            )
            # WAVE_FORMAT_EXTENSIBLE (0xFFFE): check SubFormat GUID first 2 bytes
            if audio_format == 0xFFFE and chunk_size >= 40:
                audio_format = struct.unpack_from("<H", data, chunk_start + 24)[0]
        elif chunk_id == b"data":
            raw_audio = data[chunk_start : min(chunk_end, len(data))]
            break

        pos = chunk_end + (chunk_size % 2)

    if raw_audio is None:
        raise ValueError(f"WAV file has no data chunk: {path}")

    if audio_format == 3:  # IEEE float
        if bits_per_sample == 32:
            samples = np.frombuffer(raw_audio, dtype="<f4").astype(np.float64)
        elif bits_per_sample == 64:
            samples = np.frombuffer(raw_audio, dtype="<f8").astype(np.float64)
        else:
            raise ValueError(f"Unsupported IEEE float bit depth: {bits_per_sample}")
    elif audio_format == 1:  # PCM
        if bits_per_sample == 16:
            samples = np.frombuffer(raw_audio, dtype="<i2").astype(np.float64) / 32768.0
        elif bits_per_sample == 24:
            n_samples = len(raw_audio) // 3
            raw_bytes = np.frombuffer(raw_audio[: n_samples * 3], dtype=np.uint8).reshape(n_samples, 3)
            padded = np.zeros((n_samples, 4), dtype=np.uint8)
            padded[:, 1:4] = raw_bytes
            samples = padded.view("<i4").reshape(n_samples).astype(np.float64) / 2147483648.0
        elif bits_per_sample == 32:
            samples = np.frombuffer(raw_audio, dtype="<i4").astype(np.float64) / 2147483648.0
        else:
            raise ValueError(f"Unsupported PCM bit depth: {bits_per_sample}")
    else:
        raise ValueError(f"Unsupported WAV audio format code: {audio_format}")

    frames = len(samples) // num_channels
    samples = samples[: frames * num_channels].reshape(frames, num_channels)
    return sample_rate, samples


def _k_weighting_gain(freqs: np.ndarray) -> np.ndarray:
    """Approximate ITU-R BS.1770 K-weighting magnitude response in frequency domain."""
    # Stage 1: High-shelf (+4 dB above ~1500 Hz)
    # Stage 2: High-pass (RLB filter around 38 Hz)
    f = np.maximum(freqs, 1.0)
    hp = (f**2) / np.sqrt((f**2 - 38.0**2) ** 2 + (54.0 * f) ** 2)
    shelf_boost = 10.0 ** (4.0 / 20.0)
    shelf = np.sqrt((1.0 + (shelf_boost * f / 1500.0) ** 2) / (1.0 + (f / 1500.0) ** 2))
    return hp * shelf


def analyze_wav_file(path: Path) -> dict[str, Any]:
    """Compute loudness, dynamics, stereo image, and 6-band FFT spectral balance for a WAV file."""
    sr, audio = read_wav_float(path)
    frames, channels = audio.shape
    duration_sec = frames / float(sr) if sr > 0 else 0.0

    if frames == 0:
        raise ValueError("Audio file contains 0 samples")

    left = audio[:, 0]
    right = audio[:, 1] if channels >= 2 else left
    mono = 0.5 * (left + right)

    peak_l = float(np.max(np.abs(left)))
    peak_r = float(np.max(np.abs(right)))
    peak_all = max(peak_l, peak_r)
    clipping_samples = int(np.sum(np.abs(audio) >= 0.9999))

    rms_l = float(np.sqrt(np.mean(left**2)))
    rms_r = float(np.sqrt(np.mean(right**2)))
    rms_all = float(np.sqrt(np.mean(audio**2)))
    peak_db = _lin_to_db(peak_all)
    rms_db = _lin_to_db(rms_all)
    crest_factor_db = round(peak_db - rms_db, 2)

    # Stereo correlation & Mid/Side width
    if channels >= 2 and rms_l > 1e-9 and rms_r > 1e-9:
        correlation = float(np.mean(left * right) / (rms_l * rms_r))
        correlation = max(-1.0, min(1.0, correlation))
        mid = 0.5 * (left + right)
        side = 0.5 * (left - right)
        mid_rms = float(np.sqrt(np.mean(mid**2)))
        side_rms = float(np.sqrt(np.mean(side**2)))
        stereo_width = round(side_rms / max(mid_rms, 1e-9), 3)
        lr_balance_db = round(_lin_to_db(rms_r) - _lin_to_db(rms_l), 2)
    else:
        correlation = 1.0
        stereo_width = 0.0
        lr_balance_db = 0.0

    # Windowed FFT spectral analysis (Welch-like average over 8192-sample frames)
    fft_size = min(8192, max(1024, 1 << (frames.bit_length() - 1)))
    hop = fft_size // 2
    window = np.hanning(fft_size)
    win_norm = float(np.sum(window**2))

    psd_accum = np.zeros(fft_size // 2 + 1, dtype=np.float64)
    k_power_accum = 0.0
    n_blocks = 0
    freqs = np.fft.rfftfreq(fft_size, d=1.0 / sr)
    k_weights_sq = _k_weighting_gain(freqs) ** 2

    if frames < fft_size:
        padded = np.zeros(fft_size, dtype=np.float64)
        padded[:frames] = mono
        spec = np.fft.rfft(padded * window)
        mag_sq = (np.abs(spec) ** 2) / (win_norm * fft_size)
        psd_accum += mag_sq
        k_power_accum += float(np.sum(mag_sq * k_weights_sq))
        n_blocks = 1
    else:
        for start in range(0, frames - fft_size + 1, hop):
            block_l = left[start : start + fft_size] * window
            block_r = right[start : start + fft_size] * window
            spec_l = np.fft.rfft(block_l)
            spec_r = np.fft.rfft(block_r)
            # Power spectrum averaged across channels (parseval-scaled for rfft)
            p_l = (np.abs(spec_l) ** 2) / (win_norm * fft_size)
            p_r = (np.abs(spec_r) ** 2) / (win_norm * fft_size)
            # Double non-DC/Nyquist bins for one-sided Parseval conservation
            p_l[1:-1] *= 2.0
            p_r[1:-1] *= 2.0
            psd_accum += 0.5 * (p_l + p_r)
            k_power_accum += float(np.sum((p_l + p_r) * k_weights_sq))
            n_blocks += 1

    psd = psd_accum / max(n_blocks, 1)
    mean_k_power = k_power_accum / max(n_blocks, 1)
    # ITU-R BS.1770 LUFS offset (-0.691 dB)
    approx_lufs = round(-0.691 + 10.0 * math.log10(max(mean_k_power, 1e-12)), 2)

    total_band_energy = 0.0
    band_energies: dict[str, float] = {}
    for name, f_lo, f_hi in SPECTRAL_BANDS:
        mask = (freqs >= f_lo) & (freqs < f_hi)
        energy = float(np.sum(psd[mask]))
        band_energies[name] = energy
        total_band_energy += energy

    spectral_bands: dict[str, dict[str, float]] = {}
    for name, _, _ in SPECTRAL_BANDS:
        energy = band_energies[name]
        pct = (100.0 * energy / total_band_energy) if total_band_energy > 0 else 0.0
        band_db = 10.0 * math.log10(max(energy, 1e-12))
        spectral_bands[name] = {
            "level_db": round(band_db, 2),
            "energy_pct": round(pct, 1),
        }

    # Find top 5 prominent frequencies between 40 Hz and 16 kHz
    valid_mask = (freqs >= 40.0) & (freqs <= 16000.0)
    valid_freqs = freqs[valid_mask]
    valid_psd = psd[valid_mask]
    top_peaks: list[dict[str, float]] = []
    if len(valid_psd) > 0:
        order = np.argsort(valid_psd)[::-1]
        for idx in order:
            f_val = float(valid_freqs[idx])
            if all(abs(f_val - p["freq_hz"]) > max(40.0, f_val * 0.15) for p in top_peaks):
                top_peaks.append(
                    {
                        "freq_hz": round(f_val, 1),
                        "level_db": round(10.0 * math.log10(max(float(valid_psd[idx]), 1e-12)), 2),
                    }
                )
            if len(top_peaks) >= 5:
                break

    # Objective mixing observations
    notes: list[str] = []
    if clipping_samples > 0:
        notes.append(f"Clipping detected ({clipping_samples} samples at >= 0 dBFS). Lower master or track levels.")
    elif peak_db > -0.5:
        notes.append(f"Peak is very hot ({peak_db:.2f} dBFS); leave at least -1.0 dB headroom.")
    if correlation < 0.2:
        notes.append(f"Low stereo correlation ({correlation:.2f}); check for phase cancellation in mono.")
    if abs(lr_balance_db) > 1.5:
        side_str = "right" if lr_balance_db > 0 else "left"
        notes.append(f"Stereo tilt of {abs(lr_balance_db):.1f} dB toward the {side_str} channel.")
    if crest_factor_db < 6.5:
        notes.append(f"Low crest factor ({crest_factor_db:.1f} dB): mix may sound over-compressed.")
    if spectral_bands["low_mids_250_500hz"]["energy_pct"] > 35.0:
        notes.append("Heavy energy in 250-500 Hz (low-mids): mix may sound muddy/boxy.")
    if spectral_bands["presence_2000_6000hz"]["energy_pct"] > 22.0:
        notes.append("High energy in 2-6 kHz (presence): guitars/vocals may sound harsh or fatiguing.")
    if spectral_bands["air_6000_20000hz"]["energy_pct"] < 1.0:
        notes.append("Very little energy above 6 kHz: mix may sound dull or muffled.")

    return {
        "file_path": str(path),
        "sample_rate": sr,
        "channels": channels,
        "duration_sec": round(duration_sec, 2),
        "loudness": {
            "approx_lufs": approx_lufs,
            "rms_db": round(rms_db, 2),
            "peak_db": round(peak_db, 2),
            "peak_l_db": round(_lin_to_db(peak_l), 2),
            "peak_r_db": round(_lin_to_db(peak_r), 2),
            "crest_factor_db": crest_factor_db,
            "clipping_samples": clipping_samples,
        },
        "stereo": {
            "correlation": round(correlation, 3),
            "width_side_mid_ratio": stereo_width,
            "lr_balance_db": lr_balance_db,
        },
        "spectral_bands": spectral_bands,
        "top_resonant_peaks": top_peaks,
        "observations": notes,
    }


def register_analysis_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def get_track_meters(track_index: int | None = None) -> dict[str, Any]:
        """Read live L/R peak meters (in dBFS) and clipping flags for Master and all tracks (or one track_index)."""
        params: dict[str, Any] = {}
        if track_index is not None:
            params["track_index"] = track_index
        return await get_bridge().call("get_track_meters", params)

    @mcp.tool()
    async def render_preview_clip(
        marker_name: str | None = None,
        start_sec: float | None = None,
        duration_sec: float = 10.0,
        track_index: int | None = None,
    ) -> dict[str, Any]:
        """Render a short WAV preview clip (preserving all REAPER render & solo settings) for listening or inspection.
        Provide marker_name (e.g. 'Estribillo 1') or start_sec (defaults to edit cursor).
        Set track_index (0-based) to solo and render only that track; omit to render the Master mix.
        """
        params: dict[str, Any] = {
            "duration_sec": duration_sec,
            "file_pattern": f"preview_{int(time.time())}",
        }
        if marker_name is not None:
            params["marker_name"] = marker_name
        if start_sec is not None:
            params["start_sec"] = start_sec
        if track_index is not None:
            params["track_index"] = track_index
        return await get_bridge().call("render_preview", params, timeout=90.0)

    @mcp.tool()
    async def analyze_mix(
        marker_name: str | None = None,
        start_sec: float | None = None,
        duration_sec: float = 10.0,
        track_index: int | None = None,
        wav_path: str | None = None,
        keep_file: bool = True,
    ) -> dict[str, Any]:
        """Render a preview clip (or analyze an existing wav_path) and return full DSP mixing metrics:
        approx LUFS, RMS, Peak, Crest Factor, clipping, stereo correlation/width/balance, 6-band FFT spectrum,
        top resonant frequencies, and objective mixing observations.
        """
        rendered_meta: dict[str, Any] | None = None
        if wav_path:
            target_path = Path(wav_path)
        else:
            params: dict[str, Any] = {
                "duration_sec": duration_sec,
                "file_pattern": f"analyze_{int(time.time())}",
            }
            if marker_name is not None:
                params["marker_name"] = marker_name
            if start_sec is not None:
                params["start_sec"] = start_sec
            if track_index is not None:
                params["track_index"] = track_index
            rendered_meta = await get_bridge().call("render_preview", params, timeout=90.0)
            target_path = Path(rendered_meta["file_path"])

        report = analyze_wav_file(target_path)
        if rendered_meta is not None:
            report["render_range"] = {
                "start_sec": rendered_meta["start_sec"],
                "end_sec": rendered_meta["end_sec"],
                "track_index": rendered_meta.get("track_index"),
            }
            if not keep_file:
                target_path.unlink(missing_ok=True)
                report["file_deleted"] = True
        return report
