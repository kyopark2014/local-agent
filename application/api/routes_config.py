import logging
import os
import threading

from fastapi import APIRouter
from pydantic import BaseModel

try:
    from application import utils
except ImportError:
    import utils

logger = logging.getLogger("routes_config")

router = APIRouter(prefix="/api/config", tags=["config"])

_APPLICATION_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

MODELS = [
    "Claude 5.6 Opus",
    "Claude 5.6 Sonnet",
    "Claude 5.5 Opus",
    "Claude 5.5 Sonnet",
    "Claude 5.0 Sonnet",
    "Claude 5.0 Opus",
    "Claude 4.6 Sonnet",
    "Claude Fable 5",
    "Claude Fable 5.1",
    "Claude Fable 5.2",
    "Claude 4.8 Opus",
    "Claude 4.7 Opus",
    "Claude 4.6 Opus",
    "Claude 4.5 Opus",
    "Claude 4.5 Sonnet",
    "Claude 5.5 Haiku",
    "Claude 4.5 Haiku",
    "OpenAI GPT 5.4",
    "OpenAI GPT 5.5",
    "OpenAI GPT 6.3 Astra",
    "OpenAI GPT 6.2 Astra",
    "OpenAI GPT 6.2 Sol",
    "OpenAI GPT 6 Astra",
    "OpenAI GPT 6.1 Sol",
    "OpenAI GPT 6 Sol",
    "OpenAI GPT 6 Luna",
    "OpenAI GPT 5.6 Sol",
    "OpenAI GPT 5.6 Terra",
    "OpenAI GPT 5.6 Luna",
    "OpenAI OSS 120B",
    "OpenAI OSS 20B",
]

DEFAULT_MODEL = "Claude 5.0 Sonnet"


def load_capability_list(filename: str) -> list[str]:
    path = os.path.join(_APPLICATION_DIR, filename)
    try:
        with open(path, "r", encoding="utf-8") as f:
            return sorted(
                (
                    line.strip()
                    for line in f
                    if line.strip() and not line.strip().startswith("#")
                ),
                key=str.lower,
            )
    except FileNotFoundError:
        logger.warning("Capability list not found: %s", path)
        return []


class DefaultsPatch(BaseModel):
    default_skills: list[str] | None = None
    default_mcp_servers: list[str] | None = None
    default_model: str | None = None


@router.get("")
def get_config():
    skill_options = load_capability_list("skills.list")
    mcp_options = load_capability_list("mcp.list")
    default_skills, default_mcp = utils.get_initial_tool_defaults()
    default_skills = [s for s in default_skills if s in skill_options]
    default_mcp = [m for m in default_mcp if m in mcp_options]
    never_saved = not os.path.exists(utils.favorite_tools_path)
    if never_saved and "skill-creator" in skill_options:
        default_skills = ["skill-creator"]
    if not default_mcp:
        logger.info("No initial MCP defaults matched current capability list")
    config = utils.load_config()
    default_model = config.get("default_model") or DEFAULT_MODEL
    if default_model not in MODELS:
        default_model = DEFAULT_MODEL
    return {
        "projectName": config.get("projectName", "agent"),
        "skills": skill_options,
        "mcp_servers": mcp_options,
        "models": MODELS,
        "default_model": default_model,
        "default_skills": default_skills,
        "default_mcp_servers": default_mcp,
    }


_defaults_lock = threading.Lock()


@router.patch("/defaults")
def patch_defaults(body: DefaultsPatch):
    with _defaults_lock:
        _save_defaults(body)
    return {"ok": True}


def _save_defaults(body: DefaultsPatch) -> None:
    config = utils.load_config()
    utils.save_favorite_tools(
        skills=body.default_skills,
        mcp_servers=body.default_mcp_servers,
    )
    if body.default_model is not None:
        config["default_model"] = body.default_model
        utils.save_config(config)
