"""Endpoints the Mac app uses to show MCP Apps."""

import logging
from typing import Any

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field

from application.api.routes_auth import require_user_id
import mcp_apps

logger = logging.getLogger("routes_mcp_apps")
router = APIRouter(prefix="/api/mcp-apps", tags=["mcp-apps"])


class CallToolRequest(BaseModel):
    server: str
    tool: str
    arguments: dict[str, Any] = Field(default_factory=dict)


async def _guard(operation):
    try:
        return await operation
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc))
    except LookupError as exc:
        raise HTTPException(status_code=404, detail=str(exc))
    except Exception:
        logger.exception("MCP App request failed")
        raise HTTPException(status_code=502, detail="MCP App request failed")


@router.get("/resource")
async def resource(server: str, uri: str, request: Request):
    require_user_id(request)
    return await _guard(mcp_apps.read_resource(server, uri))


@router.post("/call-tool")
async def call_tool(body: CallToolRequest, request: Request):
    require_user_id(request)
    return await _guard(mcp_apps.call_tool(body.server, body.tool, body.arguments))
