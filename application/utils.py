import logging
import sys
import json
import traceback
import boto3
import os
import shutil
import tempfile
import threading
import unicodedata
import mimetypes
from urllib import parse

logging.basicConfig(
    level=logging.INFO,  # Default to INFO level
    format='%(filename)s:%(lineno)d | %(message)s',
    handlers=[
        logging.StreamHandler(sys.stderr)
    ]
)
logger = logging.getLogger("utils")

aws_access_key = os.environ.get('AWS_ACCESS_KEY_ID')
aws_secret_key = os.environ.get('AWS_SECRET_ACCESS_KEY')
aws_session_token = os.environ.get('AWS_SESSION_TOKEN')

workingDir = os.path.dirname(os.path.abspath(__file__))
config_path = os.path.join(workingDir, "config.json")
favorite_tools_path = os.path.join(workingDir, "favorite_tools.json")
# Local session root for per-user durable DBs (and artifacts when used).
SESSION_STORAGE_DIR = os.environ.get(
    "SESSION_STORAGE_DIR",
    os.path.join(workingDir, ".session_storage"),
)

UPLOAD_SUBDIR = "upload"
LOAD_FILE_MAX_BYTES = 2 * 1024 * 1024 * 1024  # 2 GiB (large DXF)
LOAD_FILE_ALLOWED_EXTENSIONS = {
    ".pdf",
    ".txt",
    ".md",
    ".markdown",
    ".csv",
    ".doc",
    ".docx",
    ".ppt",
    ".pptx",
    ".xls",
    ".xlsx",
    ".html",
    ".htm",
    ".json",
    ".py",
    ".js",
    ".ts",
    ".tsx",
    ".jsx",
    ".yml",
    ".yaml",
    ".xml",
    ".rst",
    ".dxf",
    ".dwg",
    ".png",
    ".jpg",
    ".jpeg",
    ".webp",
    ".gif",
}


def sanitize_user_path_segment(user_id: str | None) -> str | None:
    """Return a safe single path segment for per-user workspace folders, or None."""
    if not user_id:
        return None
    raw = str(user_id).strip()
    # Never treat opaque signed session cookies as folder names.
    if raw.startswith("v1.") and raw.count(".") >= 2:
        logger.warning("Refusing signed session token as path segment")
        return None
    if len(raw) > 128:
        logger.warning("Refusing oversized user_id as path segment")
        return None
    segment = (
        raw
        .replace("/", "_")
        .replace("\\", "_")
        .replace("..", "_").lower()
    )
    return segment or None


def get_user_db_path(user_id: str | None) -> str:
    """Durable per-user tasks/messages DB: {SESSION_STORAGE_DIR}/{user_id}/{user_id}.db."""
    segment = sanitize_user_path_segment(user_id) or "default"
    return os.path.join(SESSION_STORAGE_DIR, segment, f"{segment}.db")


def get_user_upload_dir(user_id: str | None) -> str:
    """Absolute path to {SESSION_STORAGE_DIR}/{user_id}/upload (does not create)."""
    segment = sanitize_user_path_segment(user_id) or "default"
    return os.path.join(SESSION_STORAGE_DIR, segment, UPLOAD_SUBDIR)


def ensure_user_upload_dir(user_id: str | None) -> str:
    """Create {SESSION_STORAGE_DIR}/{user_id}/upload if needed and return it."""
    segment = sanitize_user_path_segment(user_id)
    if not segment:
        raise ValueError(
            "Invalid user_id for upload path; expected a plain user id, "
            "not a signed session cookie"
        )
    upload_dir = os.path.join(SESSION_STORAGE_DIR, segment, UPLOAD_SUBDIR)
    os.makedirs(upload_dir, exist_ok=True)
    logger.info("user upload dir ready: %s", upload_dir)
    return upload_dir


def sanitize_load_filename(filename: str) -> str:
    """Validate Load-files extension and return a safe basename (overwrite-safe).

    macOS gives decomposed Hangul (NFD). Store the name as NFC so Linux and
    the agent look up the same path.
    """
    name = unicodedata.normalize("NFC", os.path.basename(filename or "").strip()) or "upload.bin"
    if name in {".", ".."} or "/" in name or "\\" in name:
        name = "upload.bin"
    name = name.replace("\x00", "_") or "upload.bin"
    ext = os.path.splitext(name)[1].lower()
    if ext not in LOAD_FILE_ALLOWED_EXTENSIONS:
        raise ValueError(f"Unsupported file type: {ext or '(none)'}")
    return name


def save_session_upload(
    filename: str,
    data: bytes,
    *,
    user_id: str | None = None,
) -> dict[str, object]:
    """Write a Load-files attachment under ``.session_storage/{user}/upload/``.

    Returns absolute ``workspace_path`` for chat ``files`` delivery.
    Same basename overwrites the previous file.
    """
    if data is None or len(data) == 0:
        raise ValueError("Empty file")
    if len(data) > LOAD_FILE_MAX_BYTES:
        raise ValueError("File exceeds the 2 GiB upload limit")

    safe_name = sanitize_load_filename(filename)
    upload_dir = ensure_user_upload_dir(user_id)
    dest = os.path.abspath(os.path.join(upload_dir, safe_name))
    # Ensure dest stays inside upload_dir (basename already sanitized).
    if os.path.commonpath([dest, os.path.abspath(upload_dir)]) != os.path.abspath(
        upload_dir
    ):
        raise ValueError("Invalid upload target")

    with open(dest, "wb") as f:
        f.write(data)

    content_type = mimetypes.guess_type(safe_name)[0] or "application/octet-stream"
    logger.info(
        "Load-file saved: user=%s file=%s path=%s bytes=%s",
        sanitize_user_path_segment(user_id) or "default",
        safe_name,
        dest,
        len(data),
    )
    return {
        "ok": True,
        "file_name": safe_name,
        "workspace_path": dest,
        "path": dest,
        "bytes": len(data),
        "content_type": content_type,
    }


_last_good_config: dict = {}


def save_config(config: dict) -> None:
    """Write config.json atomically so readers never see a partial file."""
    global _last_good_config
    fd, tmp_path = tempfile.mkstemp(
        prefix="config.json.", suffix=".tmp", dir=os.path.dirname(config_path)
    )
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(config, f, indent=2, ensure_ascii=False)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_path, config_path)
    finally:
        if os.path.exists(tmp_path):
            os.remove(tmp_path)
    _last_good_config = dict(config)


def _default_config() -> dict:
    config = {
        "region": boto3.Session().region_name or "us-west-2",
        "projectName": "local-agent",
    }
    try:
        config["accountId"] = boto3.client("sts").get_caller_identity()["Account"]
    except Exception as sts_err:
        logger.warning(f"Could not resolve accountId: {sts_err}")
    return config


def load_config():
    """Read config.json. A missing file is created; a broken one is kept aside."""
    global _last_good_config

    try:
        with open(config_path, "r", encoding="utf-8") as f:
            config = json.load(f)
        if not isinstance(config, dict):
            raise ValueError("config.json is not a JSON object")
        _last_good_config = dict(config)
        return config
    except FileNotFoundError:
        config = dict(_last_good_config) or _default_config()
        save_config(config)
        return config
    except (OSError, ValueError) as e:
        # Keep a copy: a later save would otherwise destroy what is left.
        backup_path = f"{config_path}.corrupt"
        try:
            if os.path.getsize(config_path) > 0:
                shutil.copy2(config_path, backup_path)
        except OSError as backup_err:
            logger.warning(f"Could not back up config.json: {backup_err}")
        logger.error(f"Error loading config: {e}")
        return dict(_last_good_config) or _default_config()


def load_favorite_tools() -> dict[str, list[str]]:
    fallback = {"MCP": [], "SKILL": []}
    try:
        with open(favorite_tools_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except FileNotFoundError:
        logger.warning("favorite_tools.json not found: %s", favorite_tools_path)
        return fallback
    except Exception as e:
        logger.warning("Failed to load favorite_tools.json: %s", e)
        return fallback

    if not isinstance(data, dict):
        return fallback

    favorites: dict[str, list[str]] = {}
    for key in ("MCP", "SKILL"):
        values = data.get(key, [])
        if isinstance(values, list):
            favorites[key] = [v for v in values if isinstance(v, str) and v.strip()]
        else:
            favorites[key] = []
    return favorites


# Requests are handled in parallel; each save reads the file before rewriting it.
_favorites_lock = threading.Lock()


def save_favorite_tools(
    *, skills: list[str] | None = None, mcp_servers: list[str] | None = None
) -> dict[str, list[str]]:
    with _favorites_lock:
        favorites = load_favorite_tools()
        if skills is not None:
            favorites["SKILL"] = [v for v in skills if isinstance(v, str) and v.strip()]
        if mcp_servers is not None:
            favorites["MCP"] = [v for v in mcp_servers if isinstance(v, str) and v.strip()]

        fd, tmp_path = tempfile.mkstemp(
            prefix="favorite_tools.", suffix=".tmp", dir=os.path.dirname(favorite_tools_path)
        )
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(favorites, f, ensure_ascii=False, indent=2)
            os.replace(tmp_path, favorite_tools_path)
        finally:
            if os.path.exists(tmp_path):
                os.remove(tmp_path)
    return favorites


def get_initial_tool_defaults() -> tuple[list[str], list[str]]:
    favorite_tools = load_favorite_tools()
    default_skills = favorite_tools.get("SKILL") or []
    default_mcp_servers = [m for m in (favorite_tools.get("MCP") or []) if str(m).strip().lower() != "memory"]
    return default_skills, default_mcp_servers

config = load_config()

accountId = config.get('accountId')
if not accountId:
    sts = boto3.client("sts")
    response = sts.get_caller_identity()
    accountId = response["Account"]
    config['accountId'] = accountId
    save_config(config)

bedrock_region = config.get('region', 'us-west-2')
logger.info(f"bedrock_region: {bedrock_region}")
projectName = config.get('projectName', 'mop')
logger.info(f"projectName: {projectName}")


def persist_config_updates(updates):
    """Merge values fetched from Secrets Manager into config and write config.json."""
    global config
    if not updates:
        return
    changed = False
    for key, value in updates.items():
        if value is None:
            continue
        s = value.strip() if isinstance(value, str) else str(value)
        if not s:
            continue
        if config.get(key) != s:
            config[key] = s
            changed = True
    if not changed:
        return
    try:
        save_config(config)
        logger.info(
            "Saved Secrets Manager values to config.json: %s",
            ", ".join(str(k) for k in updates if updates.get(k)),
        )
    except Exception as e:
        logger.warning("Failed to write config.json: %s", e)


def get_contents_type(file_name):
    lower = file_name.lower()
    if lower.endswith((".jpg", ".jpeg")):
        content_type = "image/jpeg"
    elif lower.endswith(".png"):
        content_type = "image/png"
    elif lower.endswith(".webp"):
        content_type = "image/webp"
    elif lower.endswith(".gif"):
        content_type = "image/gif"
    elif lower.endswith(".pdf"):
        content_type = "application/pdf"
    elif lower.endswith(".txt"):
        content_type = "text/plain"
    elif lower.endswith(".csv"):
        content_type = "text/csv"
    elif lower.endswith((".ppt", ".pptx")):
        content_type = "application/vnd.ms-powerpoint"
    elif lower.endswith((".doc", ".docx")):
        content_type = "application/msword"
    elif lower.endswith((".xls", ".xlsx")):
        content_type = "application/vnd.ms-excel"
    elif lower.endswith(".py"):
        content_type = "text/x-python"
    elif lower.endswith(".js"):
        content_type = "application/javascript"
    elif lower.endswith(".md"):
        content_type = "text/markdown"
    else:
        content_type = "no info"
    return content_type

def load_mcp_env():
    script_dir = os.path.dirname(os.path.abspath(__file__))
    mcp_env_path = os.path.join(script_dir, "mcp.env")
    
    with open(mcp_env_path, "r", encoding="utf-8") as f:
        mcp_env = json.load(f)
    return mcp_env

def save_mcp_env(mcp_env):
    script_dir = os.path.dirname(os.path.abspath(__file__))
    mcp_env_path = os.path.join(script_dir, "mcp.env")
    
    with open(mcp_env_path, "w", encoding="utf-8") as f:
        json.dump(mcp_env, f)

# api key to get information in agent
if aws_access_key and aws_secret_key:
    secretsmanager = boto3.client(
        service_name='secretsmanager',
        region_name=bedrock_region,
        aws_access_key_id=aws_access_key,
        aws_secret_access_key=aws_secret_key,
        aws_session_token=aws_session_token,
    )
else:
    secretsmanager = boto3.client(
        service_name='secretsmanager',
        region_name=bedrock_region
    )

# Tavily Search API key: prefer config.json, else Secrets Manager
tavily_key = (config.get("tavily_api_key") or "").strip()
if tavily_key:
    os.environ["TAVILY_API_KEY"] = tavily_key
else:
    try:
        get_tavily_api_secret = secretsmanager.get_secret_value(
            SecretId="tavilyapikey"
        )
        secret = json.loads(get_tavily_api_secret["SecretString"])

        if "tavily_api_key" in secret:
            tavily_key = (secret["tavily_api_key"] or "").strip()

        if tavily_key:
            os.environ["TAVILY_API_KEY"] = tavily_key
            persist_config_updates({"tavily_api_key": tavily_key})
        else:
            logger.info("tavily_key is required.")
    except Exception as e:
        logger.info(f"Tavily credential is required: {e}")
        pass

# Notion API key: prefer config.json, else Secrets Manager
notion_api_key = (config.get("notion_api_key") or "").strip()
if notion_api_key:
    os.environ["NOTION_API_KEY"] = notion_api_key
else:
    try:
        get_notion_api_secret = secretsmanager.get_secret_value(
            SecretId="notionapikey"
        )
        secret = json.loads(get_notion_api_secret["SecretString"])

        if "notion_api_key" in secret:
            notion_api_key = (secret["notion_api_key"] or "").strip()

        if notion_api_key:
            os.environ["NOTION_API_KEY"] = notion_api_key
            persist_config_updates({"notion_api_key": notion_api_key})
        else:
            logger.info("notion_api_key is required.")
    except Exception as e:
        logger.info(f"Notion credential is required: {e}")
        pass

# Telegram API key: prefer config.json, else Secrets Manager
telegram_api_key = (config.get("telegram_api_key") or "").strip()
if telegram_api_key:
    os.environ["TELEGRAM_API_KEY"] = telegram_api_key
else:
    try:
        get_telegram_api_secret = secretsmanager.get_secret_value(
            SecretId="telegramapikey"
        )
        secret = json.loads(get_telegram_api_secret["SecretString"])

        if "telegram_api_key" in secret:
            telegram_api_key = (secret["telegram_api_key"] or "").strip()

        if telegram_api_key:
            os.environ["TELEGRAM_API_KEY"] = telegram_api_key
            persist_config_updates({"telegram_api_key": telegram_api_key})
        else:
            logger.info("telegram_api_key is required.")
    except Exception as e:
        logger.info(f"Telegram credential is required: {e}")
        pass

# Discord bot token: prefer config.json, else Secrets Manager
discord_bot_token = (config.get("discord_bot_token") or "").strip()
if discord_bot_token:
    os.environ["DISCORD_BOT_TOKEN"] = discord_bot_token
else:
    try:
        get_discord_secret = secretsmanager.get_secret_value(
            SecretId="discordapikey"
        )
        secret = json.loads(get_discord_secret["SecretString"])

        if "discord_bot_token" in secret:
            discord_bot_token = (secret["discord_bot_token"] or "").strip()

        if discord_bot_token:
            os.environ["DISCORD_BOT_TOKEN"] = discord_bot_token
            persist_config_updates({"discord_bot_token": discord_bot_token})
        else:
            logger.info("discord_bot_token is required.")
    except Exception as e:
        logger.info(f"Discord credential is required: {e}")
        pass

# Slack: prefer config.json; any missing fields are filled from Secrets Manager
slack_bot_token = (config.get("slack_bot_token") or "").strip()
slack_team_id = (config.get("slack_team_id") or "").strip()
slack_token_from_config = bool(slack_bot_token)
slack_team_from_config = bool(slack_team_id)
if slack_bot_token:
    os.environ["SLACK_BOT_TOKEN"] = slack_bot_token
if slack_team_id:
    os.environ["SLACK_TEAM_ID"] = slack_team_id

if not slack_bot_token or not slack_team_id:
    try:
        get_slack_secret = secretsmanager.get_secret_value(
            SecretId="slackapikey"
        )
        secret = json.loads(get_slack_secret["SecretString"])
        if not slack_bot_token:
            slack_bot_token = (secret.get("slack_bot_token") or "").strip()
            if slack_bot_token:
                os.environ["SLACK_BOT_TOKEN"] = slack_bot_token
        if not slack_team_id:
            slack_team_id = (secret.get("slack_team_id") or "").strip()
            if slack_team_id:
                os.environ["SLACK_TEAM_ID"] = slack_team_id
        slack_persist = {}
        if not slack_token_from_config and slack_bot_token:
            slack_persist["slack_bot_token"] = slack_bot_token
        if not slack_team_from_config and slack_team_id:
            slack_persist["slack_team_id"] = slack_team_id
        persist_config_updates(slack_persist)
    except Exception as e:
        logger.info(f"Slack credential is required: {e}")
        pass

def sanitize_data_source_name(name):
    """
    Sanitize a name to comply with AWS Bedrock data source name pattern:
    ([0-9a-zA-Z][_-]?){1,100}
    - Pattern means: alphanumeric, optionally followed by underscore or hyphen, repeated 1-100 times
    - Cannot have consecutive underscores or hyphens
    - Must start with alphanumeric
    """
    import re
    # Remove any characters that are not alphanumeric, underscore, or hyphen
    sanitized = re.sub(r'[^0-9a-zA-Z_-]', '', name)
    
    # Replace consecutive underscores/hyphens with single hyphen
    # This ensures the pattern [0-9a-zA-Z][_-]? is followed correctly
    sanitized = re.sub(r'[_-]{2,}', '-', sanitized)
    
    # Ensure it starts with alphanumeric character
    if sanitized and not sanitized[0].isalnum():
        sanitized = 'ds' + sanitized
    
    # Remove trailing hyphens/underscores (they must be followed by alphanumeric per pattern)
    sanitized = sanitized.rstrip('_-')
    
    # Ensure it's not empty and limit to 100 characters
    if not sanitized:
        sanitized = 'datasource'
    
    # Final validation: ensure it matches the pattern exactly
    pattern = re.compile(r'^([0-9a-zA-Z][_-]?){1,100}$')
    if not pattern.match(sanitized):
        # If still doesn't match, create a safe default name
        # Use project name or create a simple alphanumeric name
        safe_name = re.sub(r'[^0-9a-zA-Z]', '', name.lower())
        if not safe_name:
            safe_name = 'datasource'
        sanitized = safe_name[:100]
    
    return sanitized[:100]

knowledge_base_id = config.get('knowledge_base_id')
data_source_id = config.get('data_source_id')
region = config.get('region', 'us-west-2')
s3_bucket = config.get(
    's3_bucket',
    f'storage-for-rag-project-{accountId}-{region}' if accountId else '',
)
sharing_url = config.get('sharing_url', '')


def update_rag_info():
    """Resolve knowledge_base_id / data_source_id from Bedrock Agent API and persist."""
    global knowledge_base_id, data_source_id, s3_bucket
    kb_id = config.get('knowledge_base_id')
    ds_id = None
    try:
        client = boto3.client(
            service_name='bedrock-agent',
            region_name=region
        )

        response = client.list_knowledge_bases(maxResults=50)
        logger.info(f"(list_knowledge_bases) response: {response}")

        knowledge_base_name = config.get("knowledge_base_name") or config.get("projectName") or "rag-project"
        if not kb_id and "knowledgeBaseSummaries" in response:
            for summary in response["knowledgeBaseSummaries"]:
                if summary["name"] == knowledge_base_name:
                    kb_id = summary["knowledgeBaseId"]
                    logger.info(f"knowledge_base_id: {kb_id}")
                    break

        if not kb_id:
            logger.warning(
                "Knowledge Base not found for name=%s; set knowledge_base_id in config.json",
                knowledge_base_name,
            )
            return None, None

        bucket = s3_bucket or config.get('s3_bucket')
        if not bucket and accountId:
            bucket = f'storage-for-rag-project-{accountId}-{region}'
            s3_bucket = bucket

        if not bucket:
            logger.warning("s3_bucket is not configured, skipping data source lookup")
            config['knowledge_base_id'] = kb_id
            save_config(config)
            return kb_id, None

        response = client.list_data_sources(
            knowledgeBaseId=kb_id,
            maxResults=10,
        )
        logger.info(f"(list_data_sources) response: {response}")

        data_source_name = sanitize_data_source_name(bucket)
        if 'dataSourceSummaries' in response:
            for data_source in response['dataSourceSummaries']:
                logger.info(f"data_source: {data_source}")
                if data_source['name'] == data_source_name:
                    ds_id = data_source['dataSourceId']
                    logger.info(f"data_source_id: {ds_id}")
                    break
            # Fallback: use the first ACTIVE data source if name mismatch
            if not ds_id:
                for data_source in response['dataSourceSummaries']:
                    if data_source.get('status') == 'AVAILABLE':
                        ds_id = data_source['dataSourceId']
                        logger.info(f"using first AVAILABLE data_source_id: {ds_id}")
                        break

        config['knowledge_base_id'] = kb_id
        if ds_id:
            config['data_source_id'] = ds_id
        config['s3_bucket'] = bucket
        config['region'] = region
        config['projectName'] = projectName
        if accountId:
            config['accountId'] = accountId
        save_config(config)

        knowledge_base_id = kb_id
        data_source_id = ds_id
        s3_bucket = bucket
        return kb_id, ds_id

    except Exception:
        err_msg = traceback.format_exc()
        logger.info(f"error message: {err_msg}")
        return kb_id, None


if not knowledge_base_id or not data_source_id:
    knowledge_base_id, data_source_id = update_rag_info()


def save_upload_locally(file_bytes: bytes, file_name: str) -> dict | None:
    """Save a file under application/uploads/ and return metadata (chat attachments)."""
    try:
        uploads_dir = os.path.join(workingDir, "uploads")
        os.makedirs(uploads_dir, exist_ok=True)
        safe_name = os.path.basename(file_name)
        dest = os.path.join(uploads_dir, safe_name)
        content_type = get_contents_type(file_name)
        with open(dest, "wb") as f:
            f.write(file_bytes)
        logger.info("saved upload locally: %s", dest)
        return {
            "file_name": safe_name,
            "path": dest,
            "content_type": content_type,
            "url": dest,
        }
    except Exception:
        logger.error("Error saving upload locally: %s", traceback.format_exc())
        return None


ACTIVE_INGESTION_STATUSES = ("STARTING", "IN_PROGRESS")


class IngestionInProgressError(Exception):
    """Raised when Bedrock rejects start_ingestion_job because a sync is already running."""


def _bedrock_agent_client():
    return boto3.client(
        service_name="bedrock-agent",
        region_name=bedrock_region,
    )


def get_active_ingestion_job() -> dict | None:
    """Return an in-flight ingestion job if Knowledge Base sync is already running."""
    if not knowledge_base_id or not data_source_id:
        logger.error("knowledge_base_id or data_source_id is not configured")
        return None

    try:
        bedrock_client = _bedrock_agent_client()
        for status in ACTIVE_INGESTION_STATUSES:
            response = bedrock_client.list_ingestion_jobs(
                knowledgeBaseId=knowledge_base_id,
                dataSourceId=data_source_id,
                filters=[
                    {
                        "attribute": "STATUS",
                        "operator": "EQ",
                        "values": [status],
                    }
                ],
                maxResults=1,
                sortBy={
                    "attribute": "STARTED_AT",
                    "order": "DESCENDING",
                },
            )
            summaries = response.get("ingestionJobSummaries") or []
            if not summaries:
                continue
            job = summaries[0]
            logger.info("Active ingestion job found: %s", job)
            return {
                "ingestion_job_id": job.get("ingestionJobId"),
                "status": job.get("status"),
                "started_at": str(job["startedAt"]) if job.get("startedAt") else None,
            }
        return None
    except Exception:
        logger.error("Error listing ingestion jobs: %s", traceback.format_exc())
        raise


def sync_data_source() -> dict | None:
    """Start a Knowledge Base ingestion job for the configured data source."""
    global knowledge_base_id, data_source_id
    if not knowledge_base_id or not data_source_id:
        knowledge_base_id, data_source_id = update_rag_info()
    if not knowledge_base_id or not data_source_id:
        logger.error("knowledge_base_id or data_source_id is not configured")
        return None

    try:
        bedrock_client = _bedrock_agent_client()
        response = bedrock_client.start_ingestion_job(
            knowledgeBaseId=knowledge_base_id,
            dataSourceId=data_source_id,
        )
        logger.info("start_ingestion_job response: %s", response)
        job = response.get("ingestionJob", {})
        return {
            "ingestion_job_id": job.get("ingestionJobId"),
            "status": job.get("status"),
        }
    except Exception as e:
        # Concurrent sync: Bedrock ConflictException → same UX as active-job 409
        error_name = type(e).__name__
        error_code = ""
        if hasattr(e, "response") and isinstance(getattr(e, "response", None), dict):
            error_code = (
                e.response.get("Error", {}).get("Code")
                or e.response.get("Error", {}).get("errorCode")
                or ""
            )
        msg = str(e).lower()
        if (
            error_name == "ConflictException"
            or error_code in ("ConflictException", "Conflict")
            or "conflict" in msg
            or "already in progress" in msg
            or "ingestion job" in msg and "progress" in msg
        ):
            logger.warning("Ingestion already in progress: %s", e)
            raise IngestionInProgressError(str(e)) from e
        logger.error("Error syncing data source: %s", traceback.format_exc())
        return None

def upload_to_s3(file_bytes: bytes, file_name: str) -> dict | None:
    """Upload a file to S3 under docs/ (or images/) and return upload metadata."""
    global s3_bucket
    if not s3_bucket:
        s3_bucket = config.get('s3_bucket') or (
            f'storage-for-rag-project-{accountId}-{region}' if accountId else ''
        )
    if not s3_bucket:
        logger.error("s3_bucket is not configured")
        return None

    try:
        s3_client = boto3.client(service_name="s3", region_name=bedrock_region)
        content_type = get_contents_type(file_name)
        logger.info("content_type: %s", content_type)

        prefix = "images" if content_type.startswith("image/") else "docs"
        s3_key = f"{prefix}/{file_name}"
        user_meta = {"content_type": content_type}

        put_params = {
            "Bucket": s3_bucket,
            "Key": s3_key,
            "Metadata": user_meta,
            "Body": file_bytes,
        }
        if content_type != "no info":
            put_params["ContentType"] = content_type
        if content_type == "application/pdf":
            put_params["ContentDisposition"] = "inline"

        response = s3_client.put_object(**put_params)
        logger.info("upload response: %s", response)

        # Prefer CloudFront/sharing URL; fall back to s3:// so chat can still pass a ref
        if sharing_url:
            url = f"{sharing_url.rstrip('/')}/{prefix}/{parse.quote(file_name)}"
        else:
            url = f"s3://{s3_bucket}/{s3_key}"

        return {
            "file_name": file_name,
            "s3_key": s3_key,
            "content_type": content_type,
            "url": url,
            "bucket": s3_bucket,
        }
    except Exception:
        logger.error("Error uploading to S3: %s", traceback.format_exc())
        return None
