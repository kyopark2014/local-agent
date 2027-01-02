import json
import logging
import queue
import re
import threading
import time
from typing import Any, Generator

from fastapi import APIRouter, HTTPException, Request
from pydantic import BaseModel, Field, model_validator

from application.api.routes_auth import require_user_id
from application import task_store
from application.task_store_persistence import flush_persist
from application import chat
from application.notification_queue import QueueNotificationSink
# The agent modules import each other by top-level name; share that instance.
import run_cancel
from application.runtime_mode import run_agent

logger = logging.getLogger("routes_chat")

router = APIRouter(prefix="/api/tasks", tags=["chat"])

SSE_HEARTBEAT_INTERVAL_SECONDS = 15
# Idle timeout: no agent queue output for this long → treat as stuck.
AGENT_STREAM_TIMEOUT_SECONDS = 300
# Absolute safety cap for a single chat turn (4 hours).
AGENT_STREAM_MAX_SECONDS = 14400
DEFAULT_IMAGE_PROMPT = "첨부한 이미지를 분석해주세요."

_TOOL_INPUT_RE = re.compile(r"^Tool: (.+?), Input:\s*(.*)$", re.DOTALL)
_TOOL_RESULT_RE = re.compile(r"^Tool Result: (.+)$", re.DOTALL)


def _parse_tool_input(raw_input: str) -> Any:
    stripped = raw_input.strip()
    if not stripped:
        return {}
    try:
        return json.loads(stripped)
    except json.JSONDecodeError:
        return raw_input


class ChatRequest(BaseModel):
    prompt: str = ""
    files: list[str] = Field(default_factory=list)

    @model_validator(mode="after")
    def require_prompt_or_files(self):
        if not self.prompt.strip() and not self.files:
            raise ValueError("prompt or files is required")
        return self


def _sse_event(payload: dict[str, Any]) -> str:
    return f"data: {json.dumps(payload, ensure_ascii=False)}\n\n"


def _sse_keepalive() -> str:
    return ": keepalive\n\n"


def _is_segment_reset(previous: str, new: str) -> bool:
    if not previous.strip():
        return False
    if not new:
        return True
    return not new.startswith(previous)


def _handle_token(
    tool_events: list[dict[str, Any]],
    streamed_text: str,
    new_text: str,
) -> tuple[str, dict[str, Any] | None]:
    if new_text == streamed_text:
        return streamed_text, None
    committed = None
    if _is_segment_reset(streamed_text, new_text):
        committed = _flush_text_segment(tool_events, streamed_text)
    return new_text, committed


def _flush_text_segment(timeline: list[dict[str, Any]], text: str) -> dict[str, Any] | None:
    stripped = text.strip()
    if not stripped:
        return None
    if (
        timeline
        and timeline[-1].get("type") == "text"
        and timeline[-1].get("data", "").strip() == stripped
    ):
        return None
    timeline.append({"type": "text", "data": stripped})
    return {"type": "text", "data": stripped}


def _is_streaming_prefix_of_final(partial: str, final: str) -> bool:
    """True when partial looks like a streaming artifact of the same answer."""
    if not partial or not final:
        return False
    if final.startswith(partial) or partial.startswith(final):
        return True
    head_len = min(len(partial), len(final), 80)
    return partial[:head_len] == final[:head_len]


def _set_final_text_in_timeline(
    timeline: list[dict[str, Any]], final_content: str
) -> None:
    stripped = final_content.strip()
    if not stripped:
        return
    if timeline and timeline[-1].get("type") == "text":
        last = timeline[-1].get("data", "").strip()
        if last == stripped:
            return
        if _is_streaming_prefix_of_final(last, stripped):
            timeline[-1] = {"type": "text", "data": stripped}
            return
    timeline.append({"type": "text", "data": stripped})


def _has_call_id(event: dict[str, Any]) -> bool:
    """False when the event carries no id of its own (empty, or the tool name)."""
    tool_use_id = event.get("toolUseId")
    return bool(tool_use_id) and tool_use_id != event.get("tool")


def _upsert_tool_event(tool_events: list[dict[str, Any]], mapped: dict[str, Any]) -> None:
    if mapped["type"] == "info":
        data = str(mapped.get("data", ""))
        if _TOOL_INPUT_RE.match(data) or _TOOL_RESULT_RE.match(data):
            return
        tool_events.append(mapped)
        return

    if mapped["type"] in ("tool", "tool_result"):
        tool_use_id = mapped.get("toolUseId")
        for i, existing in enumerate(tool_events):
            if existing.get("type") == mapped["type"] and existing.get("toolUseId") == tool_use_id:
                if existing.get("receivedAt"):
                    mapped["receivedAt"] = existing["receivedAt"]
                tool_events[i] = mapped
                return
        if mapped["type"] == "tool":
            # Match by name only for a call without an id. Calls with different
            # ids are separate, even for the same tool.
            tool_name = mapped.get("tool")
            if tool_name:
                for i in range(len(tool_events) - 1, -1, -1):
                    existing = tool_events[i]
                    if existing.get("type") != "tool" or existing.get("tool") != tool_name:
                        continue
                    if _has_call_id(existing) and _has_call_id(mapped):
                        break
                    if existing.get("receivedAt"):
                        mapped["receivedAt"] = existing["receivedAt"]
                    if _has_call_id(mapped):
                        tool_events[i] = mapped
                    else:
                        tool_events[i] = {**existing, **mapped, "toolUseId": existing.get("toolUseId")}
                    return
    tool_events.append(mapped)


def _track_tool_event(
    tool_events: list[dict[str, Any]],
    tool_meta: dict[str, dict[str, Any]],
    mapped: dict[str, Any],
) -> list[dict[str, Any]]:
    """Persist tool events and backfill tool call when only result arrives."""
    events_to_emit = [mapped]
    tool_use_id = mapped.get("toolUseId")

    # Stamp when the server first saw this call/result so timeline duration survives refresh.
    if mapped["type"] in ("tool", "tool_result") and "receivedAt" not in mapped:
        mapped["receivedAt"] = int(time.time() * 1000)
        events_to_emit = [mapped]

    if mapped["type"] == "tool":
        tool_meta[tool_use_id] = {
            "tool": mapped.get("tool"),
            "input": mapped.get("input", {}),
        }
        _upsert_tool_event(tool_events, mapped)
        return events_to_emit

    if mapped["type"] == "tool_result" and tool_use_id:
        meta = tool_meta.get(tool_use_id, {})
        has_tool_event = any(
            event.get("type") == "tool" and event.get("toolUseId") == tool_use_id
            for event in tool_events
        )
        if not has_tool_event:
            tool_event = {
                "type": "tool",
                "tool": meta.get("tool", "unknown"),
                "input": meta.get("input", {}),
                "toolUseId": tool_use_id,
                "receivedAt": int(time.time() * 1000),
            }
            _upsert_tool_event(tool_events, tool_event)
            events_to_emit.insert(0, tool_event)
        if meta.get("tool"):
            mapped = {**mapped, "tool": meta["tool"]}
            events_to_emit[-1] = mapped
        _upsert_tool_event(tool_events, mapped)
        return events_to_emit

    if mapped["type"] in ("tool", "tool_result", "info"):
        _upsert_tool_event(tool_events, mapped)
    return events_to_emit


def _normalize_tool_use_id(tool_use_id: str) -> str:
    if tool_use_id.endswith(":input"):
        return tool_use_id[: -len(":input")]
    if tool_use_id.endswith(":result"):
        return tool_use_id[: -len(":result")]
    return tool_use_id


def _map_sink_event(event: dict[str, Any]) -> dict[str, Any] | None:
    event_type = event.get("type")
    data = event.get("data", "")

    if event_type == "context":
        return {"type": "context", "data": data}

    if event_type == "markdown":
        return {"type": "token", "data": data}

    if event_type == "text_segment":
        return {"type": "text", "data": data}

    if event_type == "info":
        tool_match = _TOOL_INPUT_RE.match(str(data))
        if tool_match:
            tool_name = tool_match.group(1)
            tool_input = _parse_tool_input(tool_match.group(2))
            mapped = {
                "type": "tool",
                "tool": tool_name,
                "input": tool_input,
                "toolUseId": _normalize_tool_use_id(event.get("toolUseId", tool_name)),
            }
            if event.get("mcpServer"):
                mapped["mcpServer"] = event["mcpServer"]
            if event.get("skillName"):
                mapped["skillName"] = event["skillName"]
            return mapped
        result_match = _TOOL_RESULT_RE.match(str(data))
        if result_match:
            mapped = {
                "type": "tool_result",
                "toolUseId": _normalize_tool_use_id(event.get("toolUseId", "")),
                "data": result_match.group(1),
            }
            if event.get("mcpApp"):
                mapped["mcpApp"] = event["mcpApp"]
            if event.get("mcpServer"):
                mapped["mcpServer"] = event["mcpServer"]
            if event.get("skillName"):
                mapped["skillName"] = event["skillName"]
            return mapped
        return {"type": "info", "data": data}

    return event


def _run_agent_thread(
    *,
    prompt: str,
    user_id: str,
    mcp_servers: list[str],
    model_name: str,
    skill_list: list[str],
    guardrail_enabled: bool,
    memory_enabled: bool,
    runtime_session_id: str,
    files: list[str],
    message_queue: queue.Queue,
    result_holder: dict[str, Any],
) -> None:
    sink = QueueNotificationSink(message_queue)

    try:
        logger.info("Using local LangGraph agent (chat → langgraph_agent)")
        response, image_url = run_agent(
            prompt,
            user_id,
            mcp_servers,
            model_name,
            runtime_session_id,
            notification_queue=sink,
            skill_list=skill_list,
            guardrail_enabled=guardrail_enabled,
            memory_enabled=memory_enabled,
            files=files,
        )
        if not isinstance(response, str):
            response = json.dumps(response, ensure_ascii=False)
        result_holder["content"] = response
        result_holder["images"] = image_url or []
    except Exception as exc:
        logger.exception("Agent run failed")
        result_holder["error"] = str(exc)
    finally:
        message_queue.put(None)


@router.post("/{task_id}/compact")
def compact_task(task_id: str, request: Request):
    """Manual Compact: clear old tool results in the model view (no summary)."""
    import asyncio

    user_id = require_user_id(request)
    task = task_store.get_task_refreshing(task_id, user_id)
    if not task:
        raise HTTPException(status_code=404, detail="Task not found")
    try:
        return asyncio.run(
            chat.compact_session(task.get("runtime_session_id") or task_id)
        )
    except Exception:
        logger.exception("compact failed task=%s", task_id)
        raise HTTPException(status_code=502, detail="Compact failed")


@router.post("/{task_id}/cancel")
def cancel_task_run(task_id: str, request: Request):
    """Stop the running reply; the stream then ends with what was produced."""
    user_id = require_user_id(request)
    task = task_store.get_task_refreshing(task_id, user_id)
    if not task:
        raise HTTPException(status_code=404, detail="Task not found")
    run_cancel.request_cancel(task["runtime_session_id"])
    return {"ok": True}


@router.post("/{task_id}/chat")
def chat_stream(task_id: str, body: ChatRequest, request: Request):
    user_id = require_user_id(request)
    task = task_store.get_task_refreshing(task_id, user_id)
    if not task:
        raise HTTPException(status_code=404, detail="Task not found")

    files = [url.strip() for url in (body.files or []) if url and url.strip()]
    prompt = body.prompt.strip()
    if not prompt and files:
        prompt = DEFAULT_IMAGE_PROMPT

    chat.update(
        userId=user_id,
        modelName=task["model_name"],
        debugMode="Enable",
        guardrailEnabled=task["guardrail_enabled"],
        memoryEnabled=task["memory_enabled"],
    )

    session_id = task["runtime_session_id"]
    run_cancel.clear(session_id)
    task_store.add_message(task_id, "user", prompt, user_id=user_id, images=files)

    message_queue: queue.Queue = queue.Queue()
    result_holder: dict[str, Any] = {"content": "", "images": []}

    worker = threading.Thread(
        target=_run_agent_thread,
        kwargs={
            "prompt": prompt,
            "user_id": user_id,
            "mcp_servers": task["mcp_servers"],
            "model_name": task["model_name"],
            "skill_list": task["skills"],
            "guardrail_enabled": task["guardrail_enabled"],
            "memory_enabled": task["memory_enabled"],
            "runtime_session_id": task["runtime_session_id"],
            "files": files,
            "message_queue": message_queue,
            "result_holder": result_holder,
        },
        daemon=True,
    )
    worker.start()

    def event_generator() -> Generator[str, None, None]:
        tool_events: list[dict[str, Any]] = []
        tool_meta: dict[str, dict[str, Any]] = {}
        streamed_text = ""

        try:
            started_at = time.monotonic()
            # Idle deadline resets whenever the agent emits something.
            deadline = started_at + AGENT_STREAM_TIMEOUT_SECONDS
            max_deadline = started_at + AGENT_STREAM_MAX_SECONDS
            while True:
                now = time.monotonic()
                hard_remaining = max_deadline - now
                idle_remaining = deadline - now
                remaining = min(hard_remaining, idle_remaining)
                if remaining <= 0:
                    timed_out_idle = idle_remaining <= 0
                    elapsed = int(now - started_at)
                    error_text = "Agent timeout"
                    task_store.add_message(
                        task_id, "assistant", f"Error: {error_text}", user_id=user_id
                    )
                    yield _sse_event({"type": "error", "data": error_text})
                    yield _sse_event(
                        {"type": "done", "content": f"Error: {error_text}", "images": []}
                    )
                    break

                # Answer Stop at once, even while a tool is still running.
                if run_cancel.is_cancelled(session_id):
                    break

                try:
                    item = message_queue.get(timeout=min(1.0, remaining))
                except queue.Empty:
                    yield _sse_keepalive()
                    continue

                if item is None:
                    break

                # Progress received — extend idle window.
                deadline = time.monotonic() + AGENT_STREAM_TIMEOUT_SECONDS

                mapped = _map_sink_event(item)
                if not mapped:
                    continue

                if mapped["type"] == "token":
                    before = streamed_text
                    streamed_text, committed = _handle_token(
                        tool_events, streamed_text, mapped["data"]
                    )
                    if streamed_text == before and committed is None:
                        continue
                    if committed:
                        yield _sse_event(committed)
                    yield _sse_event(mapped)
                    continue
                elif mapped["type"] == "text":
                    committed = _flush_text_segment(tool_events, mapped["data"])
                    streamed_text = ""
                    if committed:
                        yield _sse_event(committed)
                    continue
                elif mapped["type"] == "context":
                    # Keep only the latest breakdown so it persists with the message.
                    tool_events[:] = [e for e in tool_events if e.get("type") != "context"]
                    tool_events.append(mapped)
                    yield _sse_event(mapped)
                    continue
                elif mapped["type"] in ("tool", "tool_result", "info"):
                    if mapped["type"] in ("tool", "tool_result"):
                        committed = _flush_text_segment(tool_events, streamed_text)
                        if mapped["type"] == "tool":
                            streamed_text = ""
                        if committed:
                            yield _sse_event(committed)
                    for tool_event in _track_tool_event(tool_events, tool_meta, mapped):
                        yield _sse_event(tool_event)
                    continue

                yield _sse_event(mapped)

            if "error" in result_holder:
                error_text = f"Error: {result_holder['error']}"
                task_store.add_message(task_id, "assistant", error_text, user_id=user_id)
                yield _sse_event({"type": "error", "data": result_holder["error"]})
                yield _sse_event({"type": "done", "content": error_text, "images": []})
                return

            if run_cancel.is_cancelled(session_id):
                # Let the worker finish first: it writes result_holder and the history.
                worker.join(timeout=15)
                _flush_text_segment(tool_events, streamed_text)
                result_holder.pop("error", None)
                result_holder["content"] = streamed_text or "응답을 중지했습니다."

            authoritative_final = (result_holder.get("content") or "").strip()
            final_content = authoritative_final or streamed_text
            if authoritative_final:
                # Skip flushing streamed_text — it is a streaming artifact of the same answer.
                _set_final_text_in_timeline(tool_events, final_content)
            else:
                _flush_text_segment(tool_events, streamed_text)
                _set_final_text_in_timeline(tool_events, final_content)
            images = result_holder.get("images") or []

            task_store.add_message(
                task_id,
                "assistant",
                final_content,
                user_id=user_id,
                images=images,
                tool_events=tool_events,
            )

            yield _sse_event(
                {
                    "type": "done",
                    "content": final_content,
                    "images": images,
                    "tool_events": tool_events,
                }
            )
        finally:
            flush_persist(user_id)

    from fastapi.responses import StreamingResponse

    return StreamingResponse(
        event_generator(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )
