import logging
import os
import uuid

from fastapi import APIRouter, File, HTTPException, Request, UploadFile

from application import chat
from application.api.routes_auth import require_user_id
from application import utils

logger = logging.getLogger("routes_files")

router = APIRouter(prefix="/api/files", tags=["files"])

IMAGE_ALLOWED_EXTENSIONS = {".png", ".jpg", ".jpeg", ".webp", ".gif"}


def _validate_image_filename(filename: str) -> str:
    name = os.path.basename(filename or "").strip()
    if not name:
        raise HTTPException(status_code=400, detail="File name is required")
    ext = os.path.splitext(name)[1].lower()
    if ext not in IMAGE_ALLOWED_EXTENSIONS:
        raise HTTPException(
            status_code=400,
            detail=f"Unsupported image type: {ext or '(none)'}",
        )
    # Avoid collisions when multiple pastes share a generic name
    stem = os.path.splitext(name)[0] or "pasted"
    unique = uuid.uuid4().hex[:10]
    return f"{stem}_{unique}{ext}"


@router.post("/upload")
async def upload_file(request: Request, file: UploadFile = File(...)):
    """Save a pasted or attached image under application/uploads/ (no S3)."""
    require_user_id(request)

    file_name = _validate_image_filename(file.filename or "pasted.png")
    file_bytes = await file.read()
    if not file_bytes:
        raise HTTPException(status_code=400, detail="Empty file")

    path = chat.save_upload_locally(file_bytes, file_name)
    if not path:
        raise HTTPException(status_code=500, detail="Failed to save file")

    return {
        "ok": True,
        "file_name": file_name,
        "url": path,
        "content_type": file.content_type,
    }


@router.post("/load")
async def load_file(request: Request, file: UploadFile = File(...)):
    """Save a Load-files attachment under ``.session_storage/{user}/upload/``.

    Returns the absolute ``workspace_path`` for chat ``files``.
    """
    user_id = require_user_id(request)
    name = (file.filename or "").strip() or "upload.bin"
    try:
        file_bytes = await file.read()
        result = utils.save_session_upload(name, file_bytes, user_id=user_id)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from None
    except Exception:
        logger.exception("Load-file upload failed: user=%s file=%s", user_id, name)
        raise HTTPException(status_code=500, detail="Failed to save uploaded file") from None

    return {
        "ok": True,
        "file_name": result["file_name"],
        "workspace_path": result["workspace_path"],
        "content_type": result.get("content_type"),
        "bytes": result.get("bytes"),
    }
