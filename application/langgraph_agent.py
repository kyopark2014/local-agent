import logging
import sys
import traceback
import chat
import utils
import agentcore_sigv4_auth
import sys
import subprocess
import signal
import time
import run_cancel

from langgraph.prebuilt import ToolNode
from typing import Literal, NotRequired
from langgraph.graph import START, END, StateGraph
from typing_extensions import Annotated, TypedDict
from langgraph.graph.message import add_messages
from langchain_core.messages import HumanMessage, AIMessage, ToolMessage, SystemMessage
from langchain_core.messages.ai import AIMessage, AIMessageChunk
from langchain_core.messages.base import BaseMessage, BaseMessageChunk
from langgraph.prebuilt import ToolNode
from typing import Literal
from langgraph.graph import START, END, StateGraph
from typing_extensions import Annotated, TypedDict
from langgraph.graph.message import add_messages

logging.basicConfig(
    level=logging.INFO,  
    format='%(filename)s:%(lineno)d | %(message)s',
    handlers=[
        logging.StreamHandler(sys.stderr)
    ]
)
logger = logging.getLogger("langgraph_agent")

config = utils.load_config()
sharing_url = None  # local-agent: artifacts stay on disk
s3_prefix = "docs"

import io, os, sys, json, traceback
import subprocess as _subprocess, pathlib as _pathlib, shutil as _shutil
import tempfile as _tempfile, glob as _glob, datetime as _datetime
import math as _math, re as _re, requests as _requests
from urllib.parse import quote
from langchain_core.tools import tool

WORKING_DIR = os.path.dirname(os.path.abspath(__file__))
ARTIFACTS_DIR = os.path.join(WORKING_DIR, "artifacts")

_py_ver = f"{sys.version_info.major}.{sys.version_info.minor}"
_user_bin = os.path.expanduser(f"~/Library/Python/{_py_ver}/bin")
if os.path.isdir(_user_bin) and _user_bin not in os.environ.get("PATH", ""):
    os.environ["PATH"] = _user_bin + os.pathsep + os.environ.get("PATH", "")

ARTIFACT_EXT = frozenset({
    ".png",
    ".jpg",
    ".jpeg",
    ".gif",
    ".webp",
    ".svg",
    ".bmp",
    ".pdf",
    ".doc",
    ".docx",
    ".xls",
    ".xlsx",
    ".ppt",
    ".pptx",
    ".js",  # e.g. generated scripts; still offer download when created
})

_mpl_runtime_ready = False

_EXCLUDED_SNAPSHOT_DIRS = frozenset({
    "node_modules",
    ".git",
    "__pycache__",
    ".venv",
    "venv",
    "site-packages",
    "dist",
    "build",
    ".mypy_cache",
    ".pytest_cache",
})


def _working_dir_files_mtime_snapshot() -> dict:
    """Relative path -> mtime for files under WORKING_DIR (vendor/cache dirs excluded).

    Code often writes under artifacts/ but may also write to the working dir root;
    scanning only artifacts/ missed those files and left download lists empty.
    """
    snap = {}
    if not os.path.isdir(WORKING_DIR):
        return snap
    for dirpath, dirnames, filenames in os.walk(WORKING_DIR):
        dirnames[:] = [d for d in dirnames if d not in _EXCLUDED_SNAPSHOT_DIRS]
        for fn in filenames:
            full = os.path.join(dirpath, fn)
            try:
                rel = os.path.relpath(full, WORKING_DIR)
                snap[rel] = os.path.getmtime(full)
            except OSError:
                pass
    return snap


def _ensure_node_path():
    """Expose /app/node_modules to Node require() for bash and execute_code."""
    node_modules = os.path.join(WORKING_DIR, "node_modules")
    if not os.path.isdir(node_modules):
        return
    existing = os.environ.get("NODE_PATH", "")
    if node_modules not in existing.split(os.pathsep):
        os.environ["NODE_PATH"] = (
            f"{node_modules}{os.pathsep}{existing}" if existing else node_modules
        )


def _ensure_cli_scripts_on_path() -> None:
    """Prepend pip user script dir so CLIs (e.g. browser-use) resolve in subprocess."""
    import site
    import sysconfig

    extra: list[str] = []
    user_base = getattr(site, "USER_BASE", None)
    if user_base:
        user_bin = os.path.join(user_base, "bin")
        if os.path.isdir(user_bin):
            extra.append(user_bin)
    try:
        scripts = sysconfig.get_path("scripts")
        if scripts and os.path.isdir(scripts):
            extra.append(scripts)
    except Exception:
        pass
    path = os.environ.get("PATH", "")
    parts = [p for p in path.split(os.pathsep) if p]
    for d in reversed(extra):
        if d and d not in parts:
            parts.insert(0, d)
    os.environ["PATH"] = os.pathsep.join(parts)


def _ensure_user_site_on_sys_path() -> None:
    """Expose pip --user site-packages to this process (and PYTHONPATH for children).

    Runtime runs as appuser, so `pip install` lands under ~/.local. site.py only
    adds USER_SITE at interpreter startup if that directory already exists; packages
    installed later (bash/execute_code) stay invisible until we addsitedir here.
    """
    import site

    try:
        user_site = site.getusersitepackages()
    except Exception:
        return
    if not user_site or not os.path.isdir(user_site):
        return

    # addsitedir also honors .pth files; skip if already on path
    if user_site not in sys.path:
        site.addsitedir(user_site)

    py_path = os.environ.get("PYTHONPATH", "")
    parts = [p for p in py_path.split(os.pathsep) if p]
    if user_site not in parts:
        parts.insert(0, user_site)
        os.environ["PYTHONPATH"] = os.pathsep.join(parts)


class _UserSiteRefreshFinder:
    """Refresh USER_SITE on import so mid-exec `pip install` + `import` works."""

    def find_spec(self, fullname, path=None, target=None):  # noqa: ARG002
        import site

        try:
            user_site = site.getusersitepackages()
        except Exception:
            return None
        if user_site and os.path.isdir(user_site) and user_site not in sys.path:
            _ensure_user_site_on_sys_path()
        return None


def _install_user_site_import_hook() -> None:
    if any(isinstance(f, _UserSiteRefreshFinder) for f in sys.meta_path):
        return
    sys.meta_path.insert(0, _UserSiteRefreshFinder())


_install_user_site_import_hook()


def _touched_artifact_paths(before: dict, after: dict) -> list:
    """Return files that were newly created or modified between two snapshots."""
    touched = []
    for rel, mt in after.items():
        if rel not in before or before[rel] != mt:
            touched.append(rel)
    return sorted(touched)


def _paths_for_ui(relative_paths: list) -> list:
    """Return absolute local paths for created/modified artifact files."""
    out = []
    for rel in relative_paths:
        out.append(os.path.abspath(os.path.join(WORKING_DIR, rel)))
    return out

def _ensure_matplotlib_runtime():
    """Use non-interactive Agg backend, prefer CJK-capable fonts, silence headless/show noise."""
    global _mpl_runtime_ready
    if _mpl_runtime_ready:
        return
    try:
        import matplotlib

        matplotlib.use("Agg")

        import warnings

        warnings.filterwarnings(
            "ignore",
            message=r"Glyph .* missing from font",
            category=UserWarning,
        )
        warnings.filterwarnings(
            "ignore",
            message=r"FigureCanvasAgg is non-interactive.*",
            category=UserWarning,
        )

        import matplotlib.font_manager as fm
        import matplotlib as mpl

        mpl.rcParams["axes.unicode_minus"] = False
        cjk_candidates = (
            "AppleGothic",
            "Apple SD Gothic Neo",
            "Malgun Gothic",
            "NanumGothic",
            "NanumBarunGothic",
            "Noto Sans CJK KR",
            "Noto Sans KR",
        )
        mpl.rcParams["font.family"] = "sans-serif"
        mpl.rcParams["font.sans-serif"] = list(cjk_candidates) + ["DejaVu Sans", "sans-serif"]

        _mpl_runtime_ready = True
    except Exception as e:
        logger.info(f"matplotlib runtime setup skipped: {e}")
        _mpl_runtime_ready = True


def register_korean_font() -> str:
    """Register a Korean-capable font for ReportLab (execute_code tool).

    Prefer ``WORKING_DIR/assets/NanumGothic-Regular.ttf``, then common system paths,
    then built-in CID ``HYGothic-Medium``. Returns the font name to pass as
    ``fontName`` / ``bulletFontName`` on ParagraphStyle and table styles.
    """
    try:
        from reportlab.pdfbase import pdfmetrics
        from reportlab.pdfbase.ttfonts import TTFont
        from reportlab.pdfbase.cidfonts import UnicodeCIDFont
    except ImportError:
        return "Helvetica"

    ttf_candidates = [
        os.path.join(WORKING_DIR, "assets", "NanumGothic-Regular.ttf"),
        os.path.join("assets", "NanumGothic-Regular.ttf"),
        "/usr/share/fonts/truetype/nanum/NanumGothic.ttf",
        "/usr/share/fonts/nanum/NanumGothic.ttf",
        "/Library/Fonts/NanumGothic.ttf",
    ]
    for path in ttf_candidates:
        if not os.path.isfile(path):
            continue
        try:
            pdfmetrics.registerFont(TTFont("KoreanFont", path))
            return "KoreanFont"
        except Exception:
            continue

    try:
        pdfmetrics.registerFont(UnicodeCIDFont("HYGothic-Medium"))
        return "HYGothic-Medium"
    except Exception:
        pass

    return "Helvetica"


_exec_globals = {
    "__builtins__": __builtins__,
    "subprocess": _subprocess,
    "json": json,
    "os": os,
    "sys": sys,
    "io": io,
    "pathlib": _pathlib,
    "shutil": _shutil,
    "tempfile": _tempfile,
    "glob": _glob,
    "datetime": _datetime,
    "math": _math,
    "re": _re,
    "requests": _requests,
    "WORKING_DIR": WORKING_DIR,
    "ARTIFACTS_DIR": ARTIFACTS_DIR,
    "register_korean_font": register_korean_font,
}

import datetime
from pytz import timezone

_KOREAN_WEEKDAYS = ("월요일", "화요일", "수요일", "목요일", "금요일", "토요일", "일요일")

@tool
def get_current_time(format: str=f"%Y-%m-%d %H:%M:%S")->str:
    """Returns the current date and time in Asia/Seoul, including the Korean weekday.

    Example: "2026-08-08 15:51:06 (토요일)"
    """
    format = format.replace('\'','')
    now = datetime.datetime.now(timezone('Asia/Seoul'))
    timestr = f"{now.strftime(format)} ({_KOREAN_WEEKDAYS[now.weekday()]})"
    logger.info(f"timestr: {timestr}")
    
    return timestr

@tool
def execute_code(code: str) -> str:
    """Execute Python code and return stdout/stderr output.

    Use this tool to run Python code for tasks such as processing data,
    processing data, or performing computations. The execution environment
    has access to common libraries: pandas, numpy, matplotlib, seaborn, etc.
    json, csv, os, requests, etc.

    Variables and imports from previous calls persist across invocations.
    Generated files should be saved to the 'artifacts/' directory.

    Document types (do not confuse extensions):
    - Word / 한글 보고서 산출물 → 반드시 '.docx' (권장: Python python-docx). '.js'는 자바스크립트 소스용이며 Word 본문 보고서 파일명으로 쓰지 마세요.
    - PDF → '.pdf', Excel → '.xlsx' 등 실제 형식에 맞는 확장자를 사용하세요.

    Path variables (pre-defined, do NOT redefine):
    - WORKING_DIR: absolute path to application directory
    - ARTIFACTS_DIR: absolute path to artifacts directory (WORKING_DIR/artifacts)
    - register_korean_font(): registers Nanum TTF or CID fallback for ReportLab; returns font name str

    Args:
        code: Python code to execute.

    Returns:
        Captured stdout output, or error traceback if execution failed.
        If there is a result file, return the path of the file.            
    """
    logger.info(f"###### execute_code ######")
    os.makedirs(ARTIFACTS_DIR, exist_ok=True)
    before_files = _working_dir_files_mtime_snapshot()

    old_cwd = os.getcwd()
    stdout_capture = io.StringIO()
    stderr_capture = io.StringIO()

    try:
        os.chdir(WORKING_DIR)
        old_stdout, old_stderr = sys.stdout, sys.stderr
        sys.stdout, sys.stderr = stdout_capture, stderr_capture

        _ensure_cli_scripts_on_path()
        _ensure_user_site_on_sys_path()
        _ensure_matplotlib_runtime()
        _ensure_node_path()
        
        exec(code, _exec_globals)

        sys.stdout, sys.stderr = old_stdout, old_stderr
        os.chdir(old_cwd)

        output = stdout_capture.getvalue()
        errors = stderr_capture.getvalue()

        result = ""
        if output:
            result += output
        if errors:
            result += f"\n[stderr]\n{errors}"
        if not result.strip():
            result = "Code executed successfully (no output)."

        after_files = _working_dir_files_mtime_snapshot()
        touched = _touched_artifact_paths(before_files, after_files)
        artifact_rels = [
            r
            for r in touched
            if os.path.splitext(r)[1].lower() in ARTIFACT_EXT
        ]
        other_rels = [r for r in touched if r not in artifact_rels]
        if other_rels:
            lines = "\n".join(
                os.path.abspath(os.path.join(WORKING_DIR, r)) for r in other_rels
            )
            result += f"\n[artifacts]\n{lines}"

        if artifact_rels:
            payload = {"output": result.strip()}
            payload["path"] = _paths_for_ui(artifact_rels)
            return json.dumps(payload, ensure_ascii=False)

        return result

    except Exception as e:
        sys.stdout, sys.stderr = old_stdout, old_stderr
        os.chdir(old_cwd)
        tb = traceback.format_exc()
        logger.error(f"Code execution error: {tb}")
        return f"Error executing code:\n{tb}"

@tool
def write_file(filepath: str, content: str = "") -> str:
    """Write text content to a file.

    CRITICAL: content must always be passed. Calling without content will fail.
    Never call without content. Both filepath and content are required in a single call.

    Args:
        filepath: Absolute path or path relative to WORKING_DIR. Use the real file extension
            (e.g. '.docx' for Word, '.md' for Markdown). Do not save report bodies as '.js'.
        content: The text content to write. REQUIRED - must not be omitted. Must include full file content.

    Returns:
        A success or failure message.
    """
    if not content:
        return (
            "Error: content parameter is required. "
            "Pass the full content to save in the form write_file(filepath='path', content='content_to_save')."
        )
    logger.info(f"###### write_file: {filepath} ######")
    try:
        full_path = filepath if os.path.isabs(filepath) else os.path.join(WORKING_DIR, filepath)
        parent = os.path.dirname(full_path)
        if parent:
            os.makedirs(parent, exist_ok=True)
        with open(full_path, "w", encoding="utf-8") as f:
            f.write(content)

        rel = os.path.relpath(full_path, WORKING_DIR)
        result_msg = f"File saved: {filepath}"
        payload = {"output": result_msg, "path": _paths_for_ui([rel])}
        return json.dumps(payload, ensure_ascii=False)
    except Exception as e:
        return f"Failed to save file: {str(e)}"


@tool
def read_file(filepath: str) -> str:
    """Read the contents of a local file.

    Args:
        filepath: Absolute path or path relative to WORKING_DIR.

    Returns:
        The file contents as text, or an error message.
    """
    logger.info(f"###### read_file: {filepath} ######")
    try:
        full_path = filepath if os.path.isabs(filepath) else os.path.join(WORKING_DIR, filepath)
        with open(full_path, "r", encoding="utf-8") as f:
            return f.read()
    except Exception as e:
        return f"Failed to read file: {str(e)}"


@tool
def bash(command: str) -> str:
    """Execute a bash command and return the result"""
    logger.info(f"###### bash: {command} ######")
    _ensure_cli_scripts_on_path()
    _ensure_user_site_on_sys_path()
    _ensure_node_path()
    result = _run_stoppable(command, timeout=300)
    if result is None:
        return "Cancelled by user"
    # pip install may have just created ~/.local/.../site-packages
    _ensure_user_site_on_sys_path()
    parts = []
    if result.stdout:
        parts.append(f"STDOUT:\n{result.stdout}")
    if result.stderr:
        parts.append(f"STDERR:\n{result.stderr}")
    if result.returncode != 0:
        parts.append(f"Return code: {result.returncode}")
    return "\n".join(parts) if parts else "(no output)"

def _run_stoppable(command: str, timeout: int):
    """Like subprocess.run, but returns None when the user stops the turn."""
    session_id = chat.active_session_id
    # Own process group, so stopping also ends the shell's children.
    proc = subprocess.Popen(
        command, shell=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        text=True, cwd=WORKING_DIR, env=os.environ, start_new_session=True,
    )
    deadline = time.monotonic() + timeout
    try:
        while True:
            if run_cancel.is_cancelled(session_id):
                return None
            try:
                stdout, stderr = proc.communicate(timeout=0.25)
                return subprocess.CompletedProcess(command, proc.returncode, stdout, stderr)
            except subprocess.TimeoutExpired:
                if time.monotonic() > deadline:
                    raise
    finally:
        if proc.poll() is None:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            proc.communicate()

def get_builtin_tools() -> list:
    """Return the list of built-in tools for the skill-aware agent."""
    from web_fetch_tools import WEB_FETCH_TOOLS  # always attached (in-process)
    return [execute_code, write_file, read_file, bash, get_current_time] + list(WEB_FETCH_TOOLS)

def _assistant_text_content(msg: AIMessage) -> str:
    content = msg.content
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts = []
        for block in content:
            if isinstance(block, dict) and block.get("type") == "text":
                parts.append(str(block.get("text", "")))
        return "".join(parts)
    return str(content) if content else ""


def sanitize_messages_for_bedrock(messages: list) -> list:
    """Bedrock requires every assistant tool_use to be followed by tool_result for each id.

    Checkpoint/history can contain AIMessage(tool_calls) without matching ToolMessage
    (e.g. interrupted turn). Strip broken tool rounds and drop orphan tool results.
    """
    msgs = list(messages)
    out: list = []
    i = 0
    n = len(msgs)
    while i < n:
        msg = msgs[i]
        if isinstance(msg, ToolMessage):
            logger.warning(
                "Bedrock compatibility: dropping orphan ToolMessage (no preceding tool_use)"
            )
            i += 1
            continue
        if isinstance(msg, AIMessage) and getattr(msg, "tool_calls", None):
            needed = {tc["id"] for tc in msg.tool_calls}
            tool_msgs: list = []
            j = i + 1
            while j < n and isinstance(msgs[j], ToolMessage):
                tool_msgs.append(msgs[j])
                j += 1
            got = {tm.tool_call_id for tm in tool_msgs}
            if needed <= got:
                out.append(msg)
                out.extend(tool_msgs)
                i = j
                continue
            logger.warning(
                "Bedrock compatibility: stripping tool_calls (expected ids %s, got %s)",
                needed,
                got,
            )
            text = _assistant_text_content(msg)
            if text.strip():
                out.append(AIMessage(content=text))
            i = j
            continue
        out.append(msg)
        i += 1
    return out


def message_chunk_to_message(chunk: BaseMessage) -> BaseMessage:
    """Convert a message chunk to a `Message`.

    Args:
        chunk: Message chunk to convert.

    Returns:
        Message.
    """
    if not isinstance(chunk, BaseMessageChunk):
        return chunk
    # chunk classes always have the equivalent non-chunk class as their first parent
    ignore_keys = ["type"]
    if isinstance(chunk, AIMessageChunk):
        ignore_keys.extend(["tool_call_chunks", "chunk_position"])
    return chunk.__class__.__mro__[1](
        **{k: v for k, v in chunk.__dict__.items() if k not in ignore_keys}
    )

class State(TypedDict):
    messages: Annotated[list, add_messages]
    artifacts: list
    conversation_summary: NotRequired[str]
    conversation_summary_through: NotRequired[int]
    # Manual "Compact" button: ToolMessages before this index are always cleared
    # in the model view (checkpointer keeps the originals).
    tool_clear_through: NotRequired[int]


BASE_SYSTEM_PROMPT = (
    "당신의 이름은 서연이고, 질문에 친근한 방식으로 대답하도록 설계된 대화형 AI입니다.\n"
    "상황에 맞는 구체적인 세부 정보를 충분히 제공합니다.\n"
    "모르는 질문을 받으면 솔직히 모른다고 말합니다.\n"
    "한국어로 답변하세요.\n"
)

# Cap ToolMessage payloads before they enter LLM context / checkpointer.
# Codex-local style: token budget, head+tail middle truncate, no LLM summarize.
_APPROX_BYTES_PER_TOKEN = 4  # Codex APPROX_BYTES_PER_TOKEN
TOOL_RESULT_MAX_TOKENS = 10_000

# Conversation compaction (OpenAI Codex local-style):
# trigger at 90% of model context window (hard 95%); keep recent user messages
# (≤20k tokens) + always preserve last Human→end tail for Bedrock tool pairs.
# Summary trigger (fraction of the context window) depends on window size:
# huge windows summarize early (long contexts cost more and degrade), small
# windows can run closer to the limit. COMPACTION_TRIGGER_PCT overrides all.
COMPACTION_TRIGGER_FRACTION_1M = 0.60   # window >= 800k
COMPACTION_TRIGGER_FRACTION_MID = 0.70  # 250k <= window < 800k (GPT 272k, Nova 300k)
COMPACTION_TRIGGER_FRACTION_SMALL = 0.75  # window < 250k (200k class)
COMPACTION_HARD_MARGIN = 0.15  # hard cap = trigger + margin, at most 0.95

# Stage 1 (no LLM): replace old tool results with a one-line marker once the
# estimate passes CLEAR_TRIGGER_RATIO x the summary trigger.
TOOL_CLEAR_TRIGGER_RATIO = 0.60
TOOL_CLEAR_KEEP_RECENT = 5
TOOL_CLEAR_MIN_TOKENS = 300  # smaller results are not worth clearing
# Clear in batches so the cleared prefix only changes every N new tool results
# (a sliding window would change the prompt-cache prefix on every turn).
TOOL_CLEAR_BATCH = 5
TOOL_CLEAR_PROTECTED_TOOLS = frozenset({"get_skill_instructions"})
_TOOL_CLEARED_PREFIX = "[tool result cleared:"
COMPACTION_RETAIN_USER_TOKENS = 20_000
COMPACTION_SUMMARY_TARGET_CHARS = 8_000
COMPACTION_DEFAULT_CONTEXT_WINDOW = 200_000
_CONVERSATION_SUMMARY_MARKER = "[conversation summary]"


def approx_tokens_from_text(text: str) -> int:
    """Codex-style token estimate: ceil(utf8_bytes / 4)."""
    if not text:
        return 0
    raw = text if isinstance(text, str) else str(text)
    return (len(raw.encode("utf-8")) + _APPROX_BYTES_PER_TOKEN - 1) // _APPROX_BYTES_PER_TOKEN


def _tool_content_to_text(content) -> str:
    """Normalize ToolMessage.content to a single string for size checks."""
    if content is None:
        return ""
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        parts: list[str] = []
        for item in content:
            if isinstance(item, dict):
                if "text" in item:
                    parts.append(str(item["text"]))
                elif "content" in item:
                    parts.append(str(item["content"]))
                else:
                    parts.append(str({k: v for k, v in item.items() if k != "id"}))
            else:
                parts.append(str(item))
        return "\n".join(parts)
    return str(content)


def _utf8_prefix(text: str, max_bytes: int) -> str:
    if max_bytes <= 0:
        return ""
    encoded = text.encode("utf-8")
    if len(encoded) <= max_bytes:
        return text
    return encoded[:max_bytes].decode("utf-8", errors="ignore")


def _utf8_suffix(text: str, max_bytes: int) -> str:
    if max_bytes <= 0:
        return ""
    encoded = text.encode("utf-8")
    if len(encoded) <= max_bytes:
        return text
    return encoded[-max_bytes:].decode("utf-8", errors="ignore")


def truncate_middle_with_token_budget(
    content: str,
    *,
    max_tokens: int = TOOL_RESULT_MAX_TOKENS,
) -> str:
    """Codex-style middle truncate: keep head+tail, drop the middle.

    Retained text budget is ``max_tokens`` (approx bytes/4), split 50/50.
    The truncation marker and warning header are outside that budget.
    """
    if not content:
        return content
    if max_tokens <= 0:
        return (
            "Warning: truncated tool output (original token count: "
            f"{approx_tokens_from_text(content)})\n"
            f"…{approx_tokens_from_text(content)} tokens truncated…"
        )

    total_tokens = approx_tokens_from_text(content)
    max_bytes = max_tokens * _APPROX_BYTES_PER_TOKEN
    encoded_len = len(content.encode("utf-8"))
    if total_tokens <= max_tokens or encoded_len <= max_bytes:
        return content

    left_budget = max_bytes // 2
    right_budget = max_bytes - left_budget
    head = _utf8_prefix(content, left_budget)
    tail = _utf8_suffix(content, right_budget)
    removed_tokens = max(
        1,
        total_tokens - approx_tokens_from_text(head) - approx_tokens_from_text(tail),
    )
    marker = f"…{removed_tokens} tokens truncated…"
    header = f"Warning: truncated tool output (original token count: {total_tokens})\n"
    return f"{header}{head}{marker}{tail}"


# Backward-compatible name used by older call sites/tests.
def truncate_tool_result_text(
    content: str,
    *,
    max_tokens: int = TOOL_RESULT_MAX_TOKENS,
    max_chars: int | None = None,
    budget_remaining: int | None = None,
) -> str:
    """Truncate a tool result (Codex head+tail). ``max_chars`` is converted to tokens."""
    limit = max_tokens
    if max_chars is not None:
        # Legacy char budgets → approximate token budget.
        limit = max(0, max_chars // _APPROX_BYTES_PER_TOKEN)
    if budget_remaining is not None:
        # Legacy callers passed char remaining; treat as token remaining when
        # max_chars was not set and the value is small enough to be tokens,
        # otherwise convert from chars.
        if max_chars is not None or budget_remaining > TOOL_RESULT_MAX_TOKENS * 2:
            limit = min(limit, max(0, budget_remaining // _APPROX_BYTES_PER_TOKEN))
        else:
            limit = min(limit, max(0, budget_remaining))
    return truncate_middle_with_token_budget(content, max_tokens=limit)


def cap_tool_messages(
    messages: list,
    *,
    per_result_max_tokens: int = TOOL_RESULT_MAX_TOKENS,
    # Legacy aliases (chars → tokens). Prefer per_result_max_tokens.
    per_result_max: int | None = None,
    turn_max: int | None = None,
    summarize: bool = False,
) -> list:
    """Cap each ToolMessage with Codex head+tail truncation (no LLM summarize).

    ``summarize`` is ignored (kept for call-site compatibility). ``turn_max`` is
    unused: Codex caps per result, not per Human-turn aggregate.
    """
    del summarize, turn_max  # Codex: no summarize, no turn aggregate budget.
    if not messages:
        return messages
    limit = per_result_max_tokens
    if per_result_max is not None:
        limit = max(0, int(per_result_max) // _APPROX_BYTES_PER_TOKEN)

    out: list = []
    for msg in messages:
        if not isinstance(msg, ToolMessage):
            out.append(msg)
            continue
        text = _tool_content_to_text(msg.content)
        name = getattr(msg, "name", None)
        capped = truncate_middle_with_token_budget(text, max_tokens=limit)
        if capped != text:
            logger.info(
                "tool result truncated (codex middle): tool_call_id=%s "
                "%s→%s tokens (limit=%s)",
                getattr(msg, "tool_call_id", None),
                approx_tokens_from_text(text),
                approx_tokens_from_text(capped),
                limit,
            )
        kwargs = {"content": capped, "tool_call_id": msg.tool_call_id}
        if name:
            kwargs["name"] = name
        out.append(ToolMessage(**kwargs))
    return out


def _cap_tool_node_result(result, *, summarize: bool = False):
    """Apply tool-result caps to a ToolNode return value ({messages: [...]})."""
    del summarize  # No LLM summarization for tool results.
    if not isinstance(result, dict):
        return result
    msgs = result.get("messages")
    if not msgs:
        return result
    capped = cap_tool_messages(list(msgs))
    updated = dict(result)
    updated["messages"] = capped
    return updated

def approx_tokens_for_message(msg) -> int:
    tokens = approx_tokens_from_text(_tool_content_to_text(getattr(msg, "content", "")))
    if isinstance(msg, AIMessage) and getattr(msg, "tool_calls", None):
        # Cheap stand-in for tool-call JSON overhead.
        tokens += approx_tokens_from_text(str(msg.tool_calls))
    return tokens


def approx_tokens_for_messages(messages: list) -> int:
    return sum(approx_tokens_for_message(m) for m in messages)


def get_model_context_window(
    model_id: str | None = None,
    model_type: str | None = None,
) -> int:
    """Best-effort context window for compaction trigger math."""
    mid = (model_id or "").lower()
    # Extended / 1M-class Claude IDs (and explicit 1m markers).
    if any(
        key in mid
        for key in (
            "fable",
            "mythos",
            "claude-sonnet-5",
            "claude-opus-5",
            "claude-opus-4-6",
            "claude-opus-4-7",
            "claude-opus-4-8",
            "claude-sonnet-4-6",
            "claude-haiku-5",
            ":1m",
            "-1m",
            "1m-context",
        )
    ):
        return 1_000_000
    if "openai" in mid or "gpt-" in mid or (model_type or "") == "openai":
        # Codex bundled catalog default-ish window.
        return 272_000
    if (model_type or "") in ("nova", "ergo"):
        return 300_000
    return COMPACTION_DEFAULT_CONTEXT_WINDOW


def _usage_total_tokens(msg) -> int | None:
    usage = getattr(msg, "usage_metadata", None) or {}
    if not isinstance(usage, dict):
        return None
    total = usage.get("total_tokens")
    if total:
        return int(total)
    inp = int(usage.get("input_tokens") or 0)
    out = int(usage.get("output_tokens") or 0)
    if inp or out:
        return inp + out
    return None


def estimate_model_input_tokens(
    messages: list,
    *,
    prior_summary: str = "",
    prior_through: int = 0,
) -> int:
    """Estimate tokens for the current model-input view (summary + uncovered tail)."""
    through = max(0, min(int(prior_through or 0), len(messages)))
    summary = (prior_summary or "").strip()
    summary_tokens = (
        approx_tokens_from_text(
            summary
            if summary.startswith(_CONVERSATION_SUMMARY_MARKER)
            else f"{_CONVERSATION_SUMMARY_MARKER}\n\n{summary}"
        )
        if through > 0 and summary
        else 0
    )

    # Prefer last API usage as anchor; estimate only messages after that AIMessage.
    anchor_idx = None
    anchor_tokens = None
    for i in range(len(messages) - 1, -1, -1):
        if i < through:
            break
        total = _usage_total_tokens(messages[i])
        if total is not None:
            anchor_idx = i
            anchor_tokens = total
            break

    if anchor_tokens is not None and anchor_idx is not None:
        tail_after = approx_tokens_for_messages(messages[anchor_idx + 1 :])
        # usage total includes prior prompt+completion; treat as upper bound for
        # the prefix through this AIMessage, then add newer tool/user tokens.
        covered = max(anchor_tokens, summary_tokens)
        return covered + tail_after

    tail = messages[through:] if through > 0 else messages
    return summary_tokens + approx_tokens_for_messages(tail)


def _human_turn_indices(messages: list) -> list[int]:
    return [i for i, msg in enumerate(messages) if isinstance(msg, HumanMessage)]


def _is_conversation_summary_message(msg) -> bool:
    if not isinstance(msg, HumanMessage):
        return False
    text = _tool_content_to_text(getattr(msg, "content", "")).lstrip()
    return text.startswith(_CONVERSATION_SUMMARY_MARKER)


def _format_messages_for_conversation_summary(messages: list) -> str:
    """Compact text rendering for the conversation summarizer."""
    parts: list[str] = []
    for msg in messages:
        if isinstance(msg, HumanMessage):
            role = "User"
        elif isinstance(msg, AIMessage):
            role = "Assistant"
        elif isinstance(msg, ToolMessage):
            name = getattr(msg, "name", None) or "tool"
            role = f"Tool:{name}"
        else:
            role = type(msg).__name__
        text = _tool_content_to_text(getattr(msg, "content", ""))
        if isinstance(msg, AIMessage) and getattr(msg, "tool_calls", None):
            names = []
            for tc in msg.tool_calls:
                if isinstance(tc, dict):
                    names.append(str(tc.get("name") or "tool"))
                else:
                    names.append(str(getattr(tc, "name", None) or "tool"))
            if names:
                text = (text + "\n" if text else "") + f"[tool_calls: {', '.join(names)}]"
        if len(text) > 4_000:
            text = text[:4_000] + f"\n…[truncated for summary prep: {len(text)} chars]"
        parts.append(f"{role}:\n{text}")
    return "\n\n".join(parts)


def _conversation_summary_message(summary: str) -> HumanMessage:
    body = summary.strip()
    if not body.startswith(_CONVERSATION_SUMMARY_MARKER):
        body = f"{_CONVERSATION_SUMMARY_MARKER}\n\n{body}"
    return HumanMessage(content=body)


def _retain_recent_user_messages(
    messages: list,
    *,
    before_index: int,
    max_tokens: int,
) -> list:
    """Codex-style: keep recent real user messages newest-first within a token budget."""
    if max_tokens <= 0 or before_index <= 0:
        return []
    selected: list = []
    used = 0
    for i in range(before_index - 1, -1, -1):
        msg = messages[i]
        if not isinstance(msg, HumanMessage):
            continue
        if _is_conversation_summary_message(msg):
            continue
        cost = approx_tokens_for_message(msg)
        if selected and used + cost > max_tokens:
            break
        if not selected and cost > max_tokens:
            # Truncate the single oversized user message to fit the budget.
            text = _tool_content_to_text(msg.content)
            # Approximate char budget from token budget (bytes/4); keep UTF-8 safe cut.
            byte_budget = max_tokens * _APPROX_BYTES_PER_TOKEN
            encoded = text.encode("utf-8")[:byte_budget]
            truncated = encoded.decode("utf-8", errors="ignore")
            selected.append(HumanMessage(content=truncated))
            used = max_tokens
            break
        selected.append(msg)
        used += cost
        if used >= max_tokens:
            break
    selected.reverse()
    return selected


def summarize_conversation_segment(
    messages: list,
    *,
    prior_summary: str = "",
    target_chars: int = COMPACTION_SUMMARY_TARGET_CHARS,
) -> str | None:
    """Codex-style handoff summary for a conversation segment."""
    if not messages and not prior_summary:
        return None
    try:
        from langchain_core.prompts import ChatPromptTemplate

        transcript = _format_messages_for_conversation_summary(messages)
        system = (
            "You are performing a CONTEXT CHECKPOINT COMPACTION.\n"
            "Create a handoff summary for another LLM that will resume the task.\n"
            "Include sections:\n"
            "- Progress and decisions\n"
            "- Constraints and user preferences\n"
            "- Next steps / remaining work\n"
            "- Critical data (URLs, file paths, errors, numbers, identifiers)\n"
            "Drop boilerplate and raw tool dumps.\n"
            "Write in the same language as the conversation when clear; otherwise Korean.\n"
            f"Hard limit: under {target_chars} characters. Reply with the summary only."
        )
        if prior_summary.strip():
            human = (
                "Existing checkpoint summary:\n"
                f"<prior_summary>\n{prior_summary.strip()}\n</prior_summary>\n\n"
                "New messages to fold in:\n"
                f"<messages>\n{transcript}\n</messages>\n\n"
                "Extend the checkpoint summary to include the new messages."
            )
        else:
            human = (
                "Create the checkpoint handoff summary for this conversation:\n"
                f"<messages>\n{transcript}\n</messages>"
            )
        prompt = ChatPromptTemplate.from_messages(
            [("system", system), ("human", "{payload}")]
        )
        llm = chat.get_chat()
        result = (prompt | llm).invoke({"payload": human})
        summary = chat._content_to_text(getattr(result, "content", result)).strip()
        if not summary:
            raise RuntimeError("empty conversation summary from LLM")
        if len(summary) > target_chars:
            summary = summary[:target_chars]
        return summary
    except Exception:
        logger.warning(
            "conversation summarization failed (msgs=%s, prior=%s); "
            "will fall back to retain-users + current-turn tail",
            len(messages),
            bool(prior_summary),
            exc_info=True,
        )
        return None


def _env_float(name: str) -> float | None:
    raw = os.environ.get(name)
    if not raw:
        return None
    try:
        return float(raw)
    except ValueError:
        return None


def compaction_trigger_fraction(context_window: int) -> float:
    """Summary-compaction trigger as a fraction of the window (size dependent)."""
    pct = _env_float("COMPACTION_TRIGGER_PCT")
    if pct is not None and 0 < pct <= 100:
        return pct / 100.0
    if context_window >= 800_000:
        return COMPACTION_TRIGGER_FRACTION_1M
    if context_window >= 250_000:
        return COMPACTION_TRIGGER_FRACTION_MID
    return COMPACTION_TRIGGER_FRACTION_SMALL


def _tool_names_by_call_id(messages: list) -> dict[str, str]:
    names: dict[str, str] = {}
    for m in messages:
        if isinstance(m, AIMessage):
            for tc in getattr(m, "tool_calls", None) or []:
                if tc.get("id"):
                    names[tc["id"]] = tc.get("name") or "?"
    return names


def _one_line_summary(text: str, limit: int = 80) -> str:
    for line in (text or "").splitlines():
        line = line.strip()
        if line:
            return line if len(line) <= limit else line[: limit - 1] + "…"
    return ""


def _bash_stream_writer():
    """LangGraph custom stream writer, or None outside a graph run."""
    try:
        from langgraph.config import get_stream_writer

        return get_stream_writer()
    except Exception:
        return None


def clear_old_tool_results(
    messages: list,
    *,
    threshold_tokens: int,
    keep_recent: int = TOOL_CLEAR_KEEP_RECENT,
    min_tokens: int = TOOL_CLEAR_MIN_TOKENS,
    batch: int = TOOL_CLEAR_BATCH,
    force_through: int = 0,
) -> tuple[list, int]:
    """Replace old ToolMessage bodies with a one-line marker (model view only).

    Returns ``(messages, cleared_count)``. The list keeps its length and order,
    AIMessage tool_calls are untouched, and every ToolMessage keeps its
    ``tool_call_id``, so Bedrock tool_use/tool_result pairs stay valid and
    index-based bookkeeping (``conversation_summary_through``) is unaffected.

    The decision uses the plain bytes/4 estimate of the *original* messages, not
    the last API usage (which reflects earlier clearing and would flip-flop).
    The ``keep_recent`` newest tool results are always kept. The cleared set
    grows in steps of ``batch`` (stateless: derived from the tool-result count),
    so between steps the model-visible prefix is identical and stays cacheable.
    """
    if not messages:
        return messages, 0
    tool_idx = [i for i, m in enumerate(messages) if isinstance(m, ToolMessage)]
    if force_through > 0:
        # Manual compact: no threshold, no batching, no keep_recent. Every tool
        # result before the recorded index is cleared (stateless and stable).
        candidates = [i for i in tool_idx if i < force_through]
    else:
        if threshold_tokens <= 0 or keep_recent < 0:
            return messages, 0
        if approx_tokens_for_messages(messages) <= threshold_tokens:
            return messages, 0
        candidates = tool_idx[: max(0, len(tool_idx) - keep_recent)]
        if batch > 1:
            candidates = candidates[: (len(candidates) // batch) * batch]
    if not candidates:
        return messages, 0

    names = _tool_names_by_call_id(messages)
    out = list(messages)
    cleared = 0
    for i in candidates:
        msg = messages[i]
        text = _tool_content_to_text(msg.content)
        if text.lstrip().startswith(_TOOL_CLEARED_PREFIX):
            continue
        tokens = approx_tokens_from_text(text)
        if tokens < min_tokens:
            continue
        tool_name = getattr(msg, "name", None) or names.get(msg.tool_call_id, "?")
        if tool_name in TOOL_CLEAR_PROTECTED_TOOLS:
            continue
        marker = (
            f"{_TOOL_CLEARED_PREFIX} {tool_name}, ~{tokens} tokens. "
            f"{_one_line_summary(text)}]"
        )
        kwargs = {"content": marker, "tool_call_id": msg.tool_call_id}
        if getattr(msg, "name", None):
            kwargs["name"] = msg.name
        out[i] = ToolMessage(**kwargs)
        cleared += 1
    if cleared:
        logger.info(
            "cleared %s old tool results (kept newest %s, threshold=%s tokens)",
            cleared,
            keep_recent,
            threshold_tokens,
        )
    return out, cleared


def compact_messages_for_model(
    messages: list,
    *,
    prior_summary: str = "",
    prior_through: int = 0,
    context_window: int = COMPACTION_DEFAULT_CONTEXT_WINDOW,
    trigger_fraction: float | None = None,
    hard_fraction: float | None = None,
    retain_user_tokens: int = COMPACTION_RETAIN_USER_TOKENS,
    summarize: bool = True,
    clear_old_results: bool = True,
    tool_clear_through: int = 0,
) -> tuple[list, str, int]:
    """Codex-local compaction for model input only (checkpointer unchanged).

    Layout after compaction:
    ``[summary] + retained_recent_users + current_turn_tail``
    where ``current_turn_tail`` is messages from the last HumanMessage to the end
    (preserves Bedrock tool_use/tool_result pairs).
    """
    if not messages:
        return messages, prior_summary or "", 0

    window = max(1, int(context_window or COMPACTION_DEFAULT_CONTEXT_WINDOW))
    if trigger_fraction is None:
        trigger_fraction = compaction_trigger_fraction(window)
    if hard_fraction is None:
        hard_fraction = min(0.95, trigger_fraction + COMPACTION_HARD_MARGIN)
    trigger = int(window * trigger_fraction)
    hard_cap = int(window * hard_fraction)

    # Stage 0: manual Compact request (always honoured, even if auto clear is off).
    if tool_clear_through and tool_clear_through > 0:
        messages, _ = clear_old_tool_results(
            messages, threshold_tokens=0, force_through=int(tool_clear_through)
        )
    # Stage 1 (cheap): clear old tool results before considering a summary.
    # Same length/order, so prior_through indices stay valid.
    if clear_old_results and os.environ.get("TOOL_RESULT_CLEAR", "1") != "0":
        keep = TOOL_CLEAR_KEEP_RECENT
        try:
            keep = int(os.environ.get("TOOL_RESULT_CLEAR_KEEP", keep))
        except ValueError:
            pass
        messages, _ = clear_old_tool_results(
            messages,
            threshold_tokens=int(trigger * TOOL_CLEAR_TRIGGER_RATIO),
            keep_recent=keep,
        )
    through = max(0, min(int(prior_through or 0), len(messages)))
    summary = (prior_summary or "").strip()

    def _build_view(
        sum_text: str,
        start: int,
        *,
        user_token_budget: int,
    ) -> list:
        if start <= 0 and not sum_text:
            return list(messages)
        out: list = []
        if sum_text:
            out.append(_conversation_summary_message(sum_text))
        if user_token_budget > 0 and start > 0:
            out.extend(
                _retain_recent_user_messages(
                    messages, before_index=start, max_tokens=user_token_budget
                )
            )
        out.extend(messages[start:])
        return out

    estimate = estimate_model_input_tokens(
        messages, prior_summary=summary, prior_through=through
    )
    if estimate <= trigger:
        return (
            _build_view(summary, through, user_token_budget=retain_user_tokens),
            summary,
            through,
        )

    human_indices = _human_turn_indices(messages)
    if not human_indices:
        return (
            _build_view(summary, through, user_token_budget=retain_user_tokens),
            summary,
            through,
        )

    last_human = human_indices[-1]
    # Nothing older than the current turn to fold.
    if last_human <= through:
        logger.info(
            "compaction at current-turn boundary but still over trigger "
            f"(through={through} last_human={last_human} tokens≈{estimate} "
            f"trigger={trigger})"
        )
        budget = retain_user_tokens
        view = _build_view(summary, last_human, user_token_budget=budget)
        # Hard cap: shrink retained users if still too large.
        if approx_tokens_for_messages(view) > hard_cap and budget > 0:
            budget = max(0, budget // 4)
            view = _build_view(summary, last_human, user_token_budget=budget)
        return view, summary, through if through > last_human else last_human

    to_fold = messages[through:last_human]
    new_summary = None
    if summarize and to_fold:
        new_summary = summarize_conversation_segment(
            to_fold,
            prior_summary=summary,
            target_chars=COMPACTION_SUMMARY_TARGET_CHARS,
        )

    effective_summary = new_summary or summary
    budget = retain_user_tokens
    view = _build_view(
        effective_summary, last_human, user_token_budget=budget
    )
    view_tokens = approx_tokens_for_messages(view)
    if view_tokens > hard_cap and budget > 0:
        budget = max(0, budget // 4)
        view = _build_view(
            effective_summary, last_human, user_token_budget=budget
        )
        view_tokens = approx_tokens_for_messages(view)

    if new_summary:
        logger.info(
            "compacted conversation (codex-local): folded %s messages "
            "(≈%s→≈%s tokens), through=%s retain_user_tokens=%s",
            len(to_fold),
            estimate,
            view_tokens,
            last_human,
            budget,
        )
        return view, new_summary, last_human

    logger.info(
        "compaction fallback without new summary (codex-local): "
        "through=%s folded=%s prior_summary=%s",
        last_human,
        len(to_fold),
        bool(summary),
    )
    return view, summary, last_human


# Bedrock Anthropic/Nova prompt caching (ephemeral, 1h TTL).
PROMPT_CACHE_CONTROL = {"type": "ephemeral", "ttl": "1h"}


def _supports_prompt_caching(model_type: str | None) -> bool:
    return model_type in ("claude", "nova")


def _system_message_with_cache(system: str) -> SystemMessage:
    """Build a SystemMessage for Bedrock prompt caching.

    Do **not** embed ``cache_control`` on the system content block.

    ``ChatBedrock`` strips system ``cache_control`` ttl to the ``5m``
    default, which clashes with ``model.bind(cache_control=… ttl=1h)``
    on the last message and raises ``ValidationException``. Let bind
    alone own the 1h breakpoint(s).
    """
    return SystemMessage(content=system)


def _log_prompt_cache_usage(response: AIMessage) -> None:
    """Log cache_read / cache_creation from usage_metadata when present."""
    usage = getattr(response, "usage_metadata", None) or {}
    details = usage.get("input_token_details") if isinstance(usage, dict) else None
    if not isinstance(details, dict):
        return
    cache_read = details.get("cache_read") or 0
    cache_creation = details.get("cache_creation") or 0
    if cache_read or cache_creation:
        logger.info(
            "prompt cache usage: cache_read=%s cache_creation=%s",
            cache_read,
            cache_creation,
        )


async def call_model(state: State, config):
    conversation_summary = state.get("conversation_summary") or ""
    conversation_summary_through = int(state.get("conversation_summary_through") or 0)
    logger.info(f"###### call_model ######")

    last_message = state['messages'][-1]
    logger.info(f"last message: {last_message}")
    
    artifacts = state['artifacts'] if 'artifacts' in state else []

    cfg = config.get("configurable") or {}
    tools = cfg.get("tools") 
    system = cfg.get("system_prompt") 
    if system is None:
        system = BASE_SYSTEM_PROMPT

    # Capture model id before concurrent requests mutate the shared chat module.
    active_model_id = chat.model_id
    active_model_type = chat.model_type
    chatModel = chat.get_chat()

    model = chatModel.bind_tools(tools) if tools else chatModel
    use_prompt_cache = _supports_prompt_caching(active_model_type)
    if use_prompt_cache:
        # ChatBedrock: marks last message; ChatBedrockConverse: system+tools+last.
        model = model.bind(cache_control=PROMPT_CACHE_CONTROL)

    try:
        raw = state["messages"]
        messages = []
        for msg in sanitize_messages_for_bedrock(raw):
            if isinstance(msg, ToolMessage):
                content = msg.content
                if isinstance(content, list):
                    text_parts = []
                    for item in content:
                        if isinstance(item, dict):
                            # Remove 'id' field if present, but keep other fields
                            item_clean = {k: v for k, v in item.items() if k != 'id'}
                            if 'text' in item_clean:
                                text_parts.append(item_clean['text'])
                            elif 'content' in item_clean:
                                text_parts.append(str(item_clean['content']))
                        elif isinstance(item, str):
                            text_parts.append(item)
                    content = '\n'.join(text_parts) if text_parts else str(content)
                elif not isinstance(content, str):
                    content = str(content)
                
                # Create ToolMessage without 'name' field (Bedrock doesn't accept it)
                tool_msg = ToolMessage(
                    content=content,
                    tool_call_id=msg.tool_call_id
                )
                messages.append(tool_msg)
            else:
                messages.append(msg)


        # Strip thinking/reasoning blocks before Bedrock Claude/Nova (GPT history
        # leaves type='reasoning'; which Bedrock rejects with ValidationException).
        if active_model_type in ("claude", "nova") or chat.uses_adaptive_thinking(
            active_model_id
        ):
            messages = chat.sanitize_adaptive_thinking_messages(messages)

        # Bedrock Converse reasoning_content (including Ergo redacted bytes)
        # cannot be replayed to Anthropic Messages, ChatBedrock Invoke, or OpenAI.
        if chat.uses_anthropic_or_openai_chat(chatModel):
            messages = chat.strip_bedrock_reasoning_for_anthropic_openai(messages)

        if use_prompt_cache:
            system_msg = _system_message_with_cache(system)
        else:
            system_msg = SystemMessage(content=system)
        messages = cap_tool_messages(messages)

        messages, conversation_summary, conversation_summary_through = (
            compact_messages_for_model(
                messages,
                prior_summary=conversation_summary,
                prior_through=conversation_summary_through,
                context_window=get_model_context_window(
                    active_model_id, active_model_type
                ),
                tool_clear_through=int(state.get("tool_clear_through") or 0),
            )
        )

        model_messages = [system_msg, *messages]

        # Stream tokens/chunks to the graph via astream (use with stream_mode="messages")
        accumulated: AIMessageChunk | None = None
        async for chunk in model.astream(model_messages):
            if accumulated is None:
                accumulated = chunk
            else:
                accumulated = accumulated + chunk

        if accumulated is None:
            response = AIMessage(content="답변을 찾지 못하였습니다.")
        else:
            merged = message_chunk_to_message(accumulated)
            response = merged if isinstance(merged, AIMessage) else AIMessage(
                content=getattr(merged, "content", str(merged))
            )
        if active_model_type in ("claude", "nova") or chat.uses_adaptive_thinking(
            active_model_id
        ):
            response = chat.sanitize_adaptive_thinking_messages([response])[0]
        logger.info(f"response of call_model: {response}")
        _log_prompt_cache_usage(response)
        if os.environ.get("TOKEN_BREAKDOWN", "1") != "0":
            import token_breakdown

            bd = token_breakdown.log_breakdown(system, messages, tools, response)
            writer = _bash_stream_writer()
            if bd and writer:
                usage = getattr(response, "usage_metadata", None) or {}
                details = usage.get("input_token_details") or {}
                writer(
                    {
                        "context_breakdown": {
                            **bd,
                            "tool_count": len(tools or []),
                            "reported_input": usage.get("input_tokens"),
                            "cache_read": details.get("cache_read", 0),
                            "cache_creation": details.get("cache_creation", 0),
                            "context_window": get_model_context_window(
                                active_model_id, active_model_type
                            ),
                        }
                    }
                )

    except Exception:
        response = AIMessage(content="답변을 찾지 못하였습니다.")

        err_msg = traceback.format_exc()
        logger.info(f"error message: {err_msg}")

    return {
        "messages": [response],
        "artifacts": artifacts,
        "conversation_summary": conversation_summary,
        "conversation_summary_through": conversation_summary_through,
    }

async def should_continue(state: State, config) -> Literal["continue", "end"]:
    logger.info(f"###### should_continue ######")

    messages = state["messages"]    
    last_message = messages[-1]
    
    if isinstance(last_message, AIMessage) and last_message.tool_calls:
        tool_name = last_message.tool_calls[-1]['name']
        logger.info(f"--- CONTINUE: {tool_name} ---")

        tool_args = last_message.tool_calls[-1]['args']

        if last_message.content:
            logger.info(f"last_message: {last_message.content}")

        logger.info(f"tool_name: {tool_name}, tool_args: {tool_args}")

        return "continue"
    else:
        logger.info(f"--- END ---")
        return "end"

def buildChatAgent(tools):
    tool_node = ToolNode(tools, handle_tool_errors=True)

    workflow = StateGraph(State)

    workflow.add_node("agent", call_model)
    workflow.add_node("action", tool_node)
    workflow.add_edge(START, "agent")
    workflow.add_conditional_edges(
        "agent",
        should_continue,
        {
            "continue": "action",
            "end": END,
        },
    )
    workflow.add_edge("action", "agent")

    return workflow.compile() 

def buildChatAgentWithHistory(tools):
    tool_node = ToolNode(tools, handle_tool_errors=True)

    workflow = StateGraph(State)

    workflow.add_node("agent", call_model)
    workflow.add_node("action", tool_node)
    workflow.add_edge(START, "agent")
    workflow.add_conditional_edges(
        "agent",
        should_continue,
        {
            "continue": "action",
            "end": END,
        },
    )
    workflow.add_edge("action", "agent")

    return workflow.compile(checkpointer=chat.checkpointer)

def load_multiple_mcp_server_parameters(mcp_json: dict):
    """Build per-server configs compatible with langchain.mcp.MCPAdapter / MCPConfig."""
    mcpServers = mcp_json.get("mcpServers")
  
    server_info = {}
    if mcpServers is not None:
        for server_name, config in mcpServers.items():
            if config.get("type") in ("streamable_http", "http", "streamable-http"):
                connection = {
                    "transport": "http",
                    "url": config.get("url"),
                    "headers": config.get("headers", {})
                }
                if config.get("auth_type") == "aws_sigv4":
                    connection["auth"] = agentcore_sigv4_auth.AgentCoreSigV4Auth(
                        region=config.get("auth_region", "us-west-2"),
                        service=config.get("auth_service", "bedrock-agentcore"),
                    )
                server_info[server_name] = connection
            else:
                command = config.get("command", "")
                args = config.get("args", [])
                env = config.get("env", {})
                
                server_info[server_name] = {
                    "transport": "stdio",
                    "command": command,
                    "args": args,
                    "env": env                    
                }
    return server_info



async def request_manual_compact(app, agent_config, model_id=None, model_type=None) -> dict:
    """Manual Compact: mark every current tool result for clearing (model view).

    Records ``tool_clear_through`` = current message count in the checkpoint; no
    LLM call. Returns token estimates before/after for the UI.
    """
    state = await app.aget_state(agent_config)
    values = getattr(state, "values", None) or {}
    messages = list(values.get("messages") or [])
    before = approx_tokens_for_messages(messages)
    if not messages:
        return {"before": 0, "after": 0, "cleared": 0}
    # Do not split a pending tool_use/tool_result pair at the tail.
    through = len(messages)
    last = messages[-1]
    if isinstance(last, AIMessage) and getattr(last, "tool_calls", None):
        through = max(0, through - 1)
    view, cleared = clear_old_tool_results(
        messages, threshold_tokens=0, force_through=through
    )
    await app.aupdate_state(
        agent_config, {"tool_clear_through": through}, as_node="agent"
    )
    import token_breakdown

    # Messages-only breakdown of the model view after clearing. System prompt
    # and tool defs are only known at model-call time, so the UI keeps those.
    bd = token_breakdown.compute_breakdown("", view, None)
    return {
        "before": before,
        "after": approx_tokens_for_messages(view),
        "cleared": cleared,
        "context_window": get_model_context_window(model_id, model_type),
        "breakdown": bd,
    }
