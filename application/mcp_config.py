import logging
import sys
import utils
import os
import shutil
import boto3

logging.basicConfig(
    level=logging.INFO,  # Default to INFO level
    format='%(filename)s:%(lineno)d | %(message)s',
    handlers=[
        logging.StreamHandler(sys.stderr)
    ]
)
logger = logging.getLogger("mcp-config")

script_dir = os.path.dirname(os.path.abspath(__file__))
config_path = os.path.join(script_dir, "config.json")

config = utils.load_config()

region = config.get("region", "us-west-2")
workingDir = os.path.dirname(os.path.abspath(__file__))

# Servers deployed as AgentCore Runtimes (IAM SigV4): MCP name -> runtime name.
RUNTIME_SERVERS = {
    "tavily": ("tavily-search", "tavily_search"),
    "korea-weather": ("korea-weather", "korea_weather"),
    "last30days": ("last30days", "last30days"),
    "youtube-advisor": ("youtube-advisor", "youtube_advisor"),
    "local-proxy": ("local-proxy", "local_proxy"),
    # ob-note vault over IAM SigV4 (same tools and skill as the JWT use_vault runtime).
    "use-vault": ("use-vault", "ob_note"),
}
# Names saved by earlier versions.
ALIASES = {"korea_weather": "korea-weather", "weather": "korea-weather"}
# Local stdio servers: MCP name -> (server name, script).
SCRIPT_SERVERS = {
    "trade info": ("trade-info", "mcp_server_trade_info.py"),
    "pubmed": ("pubmed", "mcp_server_pubmed.py"),
    "chembl": ("chembl", "mcp_server_chembl.py"),
    "clinicaltrial": ("clinicaltrial", "mcp_server_clinicaltrial.py"),
    "arxiv-manual": ("arxiv-manual", "mcp_server_arxiv.py"),
}


def get_runtime_mcp_url(runtime_name: str) -> str | None:
    """URL from config/env ``<name>_mcp_url``, else discovered by runtime name."""
    key = f"{runtime_name}_mcp_url"
    url = config.get(key) or os.environ.get(key.upper())
    if url:
        return url
    try:
        client = boto3.client("bedrock-agentcore-control", region_name=region)
        for page in client.get_paginator("list_agent_runtimes").paginate():
            for item in page.get("agentRuntimes", []):
                if item.get("agentRuntimeName") == runtime_name:
                    arn = item["agentRuntimeArn"].replace(":", "%3A").replace("/", "%2F")
                    return (
                        f"https://bedrock-agentcore.{region}.amazonaws.com/runtimes/"
                        f"{arn}/invocations?qualifier=DEFAULT"
                    )
    except Exception as e:
        logger.error(f"Error resolving AgentCore runtime {runtime_name}: {e}")
    return None


def get_gateway_mcp_url(gateway_name: str) -> str | None:
    """AgentCore Gateway URL: config/env ``<name>_mcp_url``, else found by name."""
    key = f"{gateway_name.replace('-', '_')}_mcp_url"
    url = config.get(key) or os.environ.get(key.upper())
    if url:
        return url
    try:
        client = boto3.client("bedrock-agentcore-control", region_name=region)
        for page in client.get_paginator("list_gateways").paginate():
            for item in page.get("items", []):
                if item.get("name") == gateway_name:
                    gateway = client.get_gateway(gatewayIdentifier=item["gatewayId"])
                    return gateway["gatewayUrl"].rstrip("/")
    except Exception as e:
        logger.error(f"Error resolving AgentCore gateway {gateway_name}: {e}")
    return None


def _stdio(name: str, command: str, args: list, env: dict | None = None) -> dict:
    server = {"command": command, "args": args}
    if env:
        server["env"] = env
    return {"mcpServers": {name: server}}


def load_config(mcp_type):
    mcp_type = ALIASES.get(mcp_type, mcp_type)

    if mcp_type in RUNTIME_SERVERS:
        name, runtime_name = RUNTIME_SERVERS[mcp_type]
        url = get_runtime_mcp_url(runtime_name)
        if not url:
            logger.info(f"{mcp_type} MCP skipped: AgentCore runtime {runtime_name} not found")
            return {}
        server = {
            "type": "streamable_http",
            "url": url,
            "auth_type": "aws_sigv4",
            "auth_region": region,
            "auth_service": "bedrock-agentcore",
        }
        key = os.environ.get("SCRAPECREATORS_API_KEY", "").strip()
        if mcp_type == "last30days" and key:
            server["headers"] = {
                "X-Amzn-Bedrock-AgentCore-Runtime-Custom-Scrapecreators-Api-Key": key
            }
        return {"mcpServers": {name: server}}

    if mcp_type == "agent-gateway":
        url = get_gateway_mcp_url("agent-gateway")
        if not url:
            logger.info("agent-gateway MCP skipped: AgentCore gateway not found")
            return {}
        return {"mcpServers": {"agent-gateway": {
            "type": "streamable_http",
            "url": url,
            "auth_type": "aws_sigv4",
            "auth_region": region,
            "auth_service": "bedrock-agentcore",
        }}}

    if mcp_type in SCRIPT_SERVERS:
        name, script = SCRIPT_SERVERS[mcp_type]
        return _stdio(name, "python", [f"{workingDir}/{script}"])

    if mcp_type == "aws-document":
        command = shutil.which("awslabs.aws-documentation-mcp-server")
        args = [] if command else ["awslabs.aws-documentation-mcp-server"]
        return _stdio(
            "awslabs.aws-documentation-mcp-server", command or "uvx", args,
            {"FASTMCP_LOG_LEVEL": "ERROR"},
        )

    if mcp_type == "notion":
        return _stdio(
            "notionApi", "npx", ["-y", "@notionhq/notion-mcp-server"],
            {"NOTION_TOKEN": utils.notion_api_key},
        )

    if mcp_type == "excalidraw":
        return {"mcpServers": {"excalidraw": {
            "type": "streamable_http", "url": "https://mcp.excalidraw.com/mcp"}}}

    return {}


def load_selected_config(mcp_servers: dict):
    logger.info(f"mcp_servers: {mcp_servers}")
    
    loaded_config = {}
    for server in mcp_servers:
        config = load_config(server)
        if config:
            loaded_config.update(config["mcpServers"])
    return {
        "mcpServers": loaded_config
    }
