"""Installer CLI to copy mcp_reaper_bridge.lua into REAPER's Scripts directory."""

from __future__ import annotations

import argparse
import os
import platform
import shutil
import sys
from pathlib import Path

STARTUP_MARKER_START = "-- [mcp_reaper auto-start begin]"
STARTUP_MARKER_END = "-- [mcp_reaper auto-start end]"


def detect_reaper_resource_dir() -> Path | None:
    """Return the default REAPER resource directory for the current OS if it exists."""
    system = platform.system()
    candidates: list[Path] = []
    if system == "Linux":
        xdg = os.environ.get("XDG_CONFIG_HOME")
        if xdg:
            candidates.append(Path(xdg) / "REAPER")
        candidates.append(Path.home() / ".config" / "REAPER")
    elif system == "Darwin":
        candidates.append(Path.home() / "Library" / "Application Support" / "REAPER")
    elif system == "Windows":
        appdata = os.environ.get("APPDATA")
        if appdata:
            candidates.append(Path(appdata) / "REAPER")

    for path in candidates:
        if path.is_dir():
            return path
    return candidates[0] if candidates else None


def find_bridge_source() -> Path:
    """Locate mcp_reaper_bridge.lua in either the installed package or repo layout."""
    pkg_path = Path(__file__).resolve().parent / "lua" / "mcp_reaper_bridge.lua"
    if pkg_path.is_file():
        return pkg_path
    repo_path = Path(__file__).resolve().parents[2] / "lua" / "mcp_reaper_bridge.lua"
    if repo_path.is_file():
        return repo_path
    raise FileNotFoundError("Could not locate mcp_reaper_bridge.lua")


def install_bridge(reaper_dir: Path, autostart: bool = False) -> Path:
    """Copy the Lua bridge script into REAPER/Scripts/mcp_reaper/ and optionally hook __startup.lua."""
    src = find_bridge_source()
    scripts_dir = reaper_dir / "Scripts"
    dest_dir = scripts_dir / "mcp_reaper"
    dest_dir.mkdir(parents=True, exist_ok=True)
    dest = dest_dir / "mcp_reaper_bridge.lua"
    shutil.copy2(src, dest)

    if autostart:
        startup_file = scripts_dir / "__startup.lua"
        existing = startup_file.read_text(encoding="utf-8") if startup_file.exists() else ""
        if STARTUP_MARKER_START not in existing:
            snippet = (
                f"\n{STARTUP_MARKER_START}\n"
                'dofile(reaper.GetResourcePath() .. "/Scripts/mcp_reaper/mcp_reaper_bridge.lua")\n'
                f"{STARTUP_MARKER_END}\n"
            )
            startup_file.write_text(existing + snippet, encoding="utf-8")

    return dest


def main() -> None:
    parser = argparse.ArgumentParser(description="Install mcp_reaper_bridge.lua into REAPER")
    parser.add_argument(
        "--reaper-dir",
        type=Path,
        default=None,
        help="Path to REAPER resource directory (auto-detected if omitted)",
    )
    parser.add_argument(
        "--autostart",
        action="store_true",
        help="Also add auto-start hook to Scripts/__startup.lua so the bridge starts with REAPER",
    )
    args = parser.parse_args()

    reaper_dir = args.reaper_dir or detect_reaper_resource_dir()
    if reaper_dir is None:
        print("Could not detect REAPER directory. Pass --reaper-dir explicitly.", file=sys.stderr)
        sys.exit(1)

    dest = install_bridge(reaper_dir, autostart=args.autostart)
    print(f"Installed Lua bridge to: {dest}")
    if args.autostart:
        print(f"Auto-start enabled in: {reaper_dir / 'Scripts' / '__startup.lua'}")
    print(
        "\nNext step in REAPER:\n"
        "  1. Open Actions -> Show action list (?)\n"
        "  2. Click 'New action...' -> 'Load ReaScript...' and select:\n"
        f"     {dest}\n"
        "  3. Run the script once (or restart REAPER if you used --autostart)."
    )


if __name__ == "__main__":
    main()
