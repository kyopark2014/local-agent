"""Stop flags for running turns, keyed by runtime session id.

POST /api/tasks/{id}/cancel sets the flag; the astream loop and the bash tool
check it. bash runs one command at a time per turn and polls the flag itself.
"""

_cancelled: set[str] = set()


def request_cancel(session_id: str) -> None:
    _cancelled.add(session_id)


def is_cancelled(session_id: str | None) -> bool:
    return bool(session_id) and session_id in _cancelled


def clear(session_id: str | None) -> None:
    _cancelled.discard(session_id)
