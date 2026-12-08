"""REAPER connection healthcheck, Action ID runner, and arbitrary Lua ReaScript execution."""

from __future__ import annotations

from typing import Any, Literal

from mcp.server.mcpserver import MCPServer

from mcp_reaper.bridge import get_bridge


def register_scripting_tools(mcp: MCPServer) -> None:
    @mcp.tool()
    async def ping_reaper() -> dict[str, Any]:
        """Check connection to REAPER and return REAPER version, OS, active project, and bridge status."""
        return await get_bridge().call("ping")

    @mcp.tool()
    async def run_action(
        action: int | str,
        section: Literal["main", "midi"] = "main",
    ) -> dict[str, Any]:
        """Trigger any REAPER Action by numeric command ID (e.g. 40044) or named command string (e.g. '_SWS_...')."""
        return await get_bridge().call("run_action", {"action": action, "section": section})

    @mcp.tool()
    async def execute_lua(code: str) -> dict[str, Any]:
        """Execute arbitrary Lua ReaScript code inside REAPER with full access to the `reaper.*` API.
        Use `return <value>` to return structured data (tables, strings, numbers, booleans) and `print(...)` for logs.
        """
        return await get_bridge().call("execute_lua", {"code": code})
