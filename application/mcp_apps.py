"""MCP Apps host support: which tools have a UI, and the proxy the UI calls.

Only the servers listed in ALLOWED are rendered. Each entry names the ``ui://``
prefix the host may read and the tools the app view may call.
"""

import json
import logging
from typing import Any

from fastmcp import Client
from mcp.client import advertise

logger = logging.getLogger("mcp_apps")

MIME_TYPE = "text/html;profile=mcp-app"
GATEWAY = "agent-gateway"

ALLOWED: dict[str, dict[str, Any]] = {
    "korea-weather": {
        "uri_prefix": "ui://korea-weather/",
        "tools": {"get_weather", "get_short_term_forecast", "get_metropolitan_weather"},
    },
    "youtube-advisor": {
        "uri_prefix": "ui://youtube-advisor/",
        "tools": {"get_transcript"},
    },
}

# tool name -> {resourceUri, mcpServer, tool}. Kept across runs: agents are cached.
_APPS: dict[str, dict[str, str]] = {}


def client_extension():
    """Tell servers that this host renders MCP Apps."""
    return advertise("io.modelcontextprotocol/ui", {"mimeTypes": [MIME_TYPE]})


def register_tools(server_name: str, tools: list) -> None:
    for tool in tools:
        _APPS.pop(tool.name, None)
        server, name = server_name, tool.name
        # Gateway tools are "<target>___<tool>". Their UI is served by the MCP
        # server of the same name, so the view talks to that server directly.
        if server_name == GATEWAY and "___" in name:
            server, name = name.split("___", 1)
        allowed = ALLOWED.get(server)
        if not allowed or name not in allowed["tools"]:
            continue
        meta = (((tool.metadata or {}).get("mcp") or {}).get("tool") or {}).get("_meta") or {}
        uri = (meta.get("ui") or {}).get("resourceUri") or meta.get("ui/resourceUri")
        if isinstance(uri, str) and uri.startswith(allowed["uri_prefix"]):
            _APPS[tool.name] = {"resourceUri": uri, "mcpServer": server, "tool": name}


def _result_text(content: Any) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "\n".join(
            block.get("text", "") if isinstance(block, dict) else str(block)
            for block in content
        )
    return str(content)


def build_app_payload(
    tool_name: str, content: Any, artifact: Any = None, tool_input: Any = None
) -> dict[str, Any] | None:
    """Data the app view needs to draw one tool result, or None without a UI."""
    app = _APPS.get(tool_name)
    if not app:
        return None
    text = _result_text(content)
    structured = None
    if isinstance(artifact, dict):
        structured = artifact.get("structured_content") or artifact.get("structuredContent")
    if structured is None:
        try:
            structured = json.loads(text)
        except ValueError:
            structured = None
    result: dict[str, Any] = {"content": [{"type": "text", "text": text}]}
    if isinstance(structured, dict):
        result["structuredContent"] = structured
    payload: dict[str, Any] = {**app, "toolResult": result}
    if isinstance(tool_input, str):
        try:
            tool_input = json.loads(tool_input)
        except ValueError:
            tool_input = None
    if isinstance(tool_input, dict):
        payload["toolInput"] = tool_input
    return payload


def _client(server: str) -> Client:
    import langgraph_agent
    import mcp_config

    params = langgraph_agent.load_multiple_mcp_server_parameters(
        mcp_config.load_selected_config([server])
    )
    if server not in params:
        raise LookupError(f"MCP server is not available: {server}")
    return Client({"mcpServers": {server: params[server]}}, extensions=[client_extension()])


async def read_resource(server: str, uri: str) -> dict[str, Any]:
    allowed = ALLOWED.get(server)
    if not allowed or not uri.startswith(allowed["uri_prefix"]):
        raise PermissionError(f"Resource is not allowed: {server} {uri}")
    async with _client(server) as client:
        contents = await client.read_resource(uri)
    for item in contents:
        text = getattr(item, "text", None)
        if text:
            ui = (getattr(item, "meta", None) or {}).get("ui") or {}
            return {"html": text, "csp": ui.get("csp") or {}}
    raise LookupError(f"Empty resource: {uri}")


async def call_tool(server: str, tool: str, arguments: dict[str, Any]) -> dict[str, Any]:
    allowed = ALLOWED.get(server)
    if not allowed or tool not in allowed["tools"]:
        raise PermissionError(f"Tool is not allowed for apps: {server} {tool}")
    async with _client(server) as client:
        result = await client.call_tool_mcp(tool, arguments)
    return result.model_dump(by_alias=True, exclude_none=True, mode="json")
