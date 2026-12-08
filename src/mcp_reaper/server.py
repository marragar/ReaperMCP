"""FastMCP server wiring all REAPER tools and live resources."""

from __future__ import annotations

import json

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge
from mcp_reaper.tools.analysis import register_analysis_tools
from mcp_reaper.tools.automation import register_automation_tools
from mcp_reaper.tools.fx import register_fx_tools
from mcp_reaper.tools.midi_items import register_midi_item_tools
from mcp_reaper.tools.scripting import register_scripting_tools
from mcp_reaper.tools.tracks import register_track_tools
from mcp_reaper.tools.transport import register_transport_tools


def create_server() -> MCPServer:
    """Create and configure the REAPER MCP server."""
    mcp = MCPServer(
        "mcp-reaper",
        instructions=(
            "Control REAPER DAW via a local Lua ReaScript bridge. "
            "Track indices are 0-based (use -1 for the Master track). "
            "Call ping_reaper first if you are unsure whether REAPER and the Lua bridge are running. "
            "For advanced REAPER operations not covered by dedicated tools, use run_action or execute_lua."
        ),
    )

    register_scripting_tools(mcp)
    register_transport_tools(mcp)
    register_track_tools(mcp)
    register_midi_item_tools(mcp)
    register_fx_tools(mcp)
    register_automation_tools(mcp)
    register_analysis_tools(mcp)

    @mcp.resource("reaper://project/info")
    async def project_info_resource() -> str:
        """Live JSON snapshot of the active REAPER project."""
        data = await get_bridge().call("get_project_info")
        return json.dumps(data, indent=2)

    @mcp.resource("reaper://tracks")
    async def tracks_resource() -> str:
        """Live JSON list of all tracks and mixer state in the active REAPER project."""
        data = await get_bridge().call("list_tracks")
        return json.dumps(data, indent=2)

    return mcp


mcp = create_server()
