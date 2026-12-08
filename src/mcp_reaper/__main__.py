"""CLI entry point for running the mcp-reaper MCP server."""

from __future__ import annotations

import argparse
import os

from mcp_reaper.server import mcp


def main() -> None:
    parser = argparse.ArgumentParser(description="MCP server for controlling REAPER DAW")
    parser.add_argument(
        "--transport",
        choices=["stdio", "sse", "streamable-http"],
        default="stdio",
        help="MCP transport protocol (default: stdio)",
    )
    parser.add_argument(
        "--ipc-dir",
        default=None,
        help="Override IPC directory shared with mcp_reaper_bridge.lua",
    )
    args = parser.parse_args()

    if args.ipc_dir:
        os.environ["MCP_REAPER_IPC_DIR"] = args.ipc_dir

    mcp.run(transport=args.transport)


if __name__ == "__main__":
    main()
