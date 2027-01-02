import asyncio
from types import SimpleNamespace

import pytest

import mcp_apps


def _tool(name, uri):
    return SimpleNamespace(
        name=name, metadata={"mcp": {"tool": {"_meta": {"ui": {"resourceUri": uri}}}}}
    )


def test_payload_only_for_allowed_ui_tools():
    mcp_apps.register_tools("korea-weather", [
        _tool("get_weather", "ui://korea-weather/weather.html"),
        _tool("other_tool", "ui://korea-weather/weather.html"),
    ])
    app = mcp_apps.build_app_payload(
        "get_weather", [{"type": "text", "text": '{"ok": true}'}], None, '{"location": "서울"}'
    )
    assert app["mcpServer"] == "korea-weather"
    assert app["toolInput"] == {"location": "서울"}
    assert app["toolResult"]["structuredContent"] == {"ok": True}
    assert mcp_apps.build_app_payload("other_tool", "x") is None


def test_ui_from_unlisted_server_or_foreign_uri_is_ignored():
    mcp_apps.register_tools("unknown", [_tool("get_transcript", "ui://youtube-advisor/a.html")])
    mcp_apps.register_tools("youtube-advisor", [_tool("get_transcript", "ui://vault/viewer.html")])
    assert mcp_apps.build_app_payload("get_transcript", "x") is None


def test_gateway_tool_uses_the_target_server():
    mcp_apps.register_tools("agent-gateway", [
        _tool("korea-weather___get_weather", "ui://korea-weather/weather.html"),
        _tool("hr-advisor___query_hr", "ui://hr/a.html"),
    ])
    app = mcp_apps.build_app_payload("korea-weather___get_weather", "x")
    assert (app["mcpServer"], app["tool"]) == ("korea-weather", "get_weather")
    assert mcp_apps.build_app_payload("hr-advisor___query_hr", "x") is None


@pytest.mark.parametrize("server,name", [("korea-weather", "recall_home_location"), ("use-vault", "vault_write")])
def test_app_cannot_call_other_tools(server, name):
    with pytest.raises(PermissionError):
        asyncio.run(mcp_apps.call_tool(server, name, {}))


def test_app_cannot_read_other_resources():
    with pytest.raises(PermissionError):
        asyncio.run(mcp_apps.read_resource("korea-weather", "file:///etc/passwd"))
