import {
  ClipboardEvent,
  FormEvent,
  KeyboardEvent,
  useEffect,
  useLayoutEffect,
  useRef,
  useState,
  CSSProperties,
  useCallback,
} from "react";
import { createPortal } from "react-dom";
import { api } from "../api";

import type { ContextBreakdown, ToolEvent } from "../types";
import { AgentActivityStrip, ContextBar, fmt } from "./AgentActivityStrip";
import { ConfigDrawer } from "./ConfigDrawer";
import { ChevronIcon } from "./SidebarIcons";
interface AttachedImage {
  url: string;
  name: string;
  previewUrl: string;
}

interface Props {
  disabled?: boolean;
  /** True while waiting for an assistant response. */
  waiting?: boolean;
  /** Live tool timeline used for the composer activity strip. */
  streamEvents?: ToolEvent[];
  /** In-progress assistant text (shows “응답 작성 중” when tools are idle). */
  streamText?: string;
  /** Latest per-request token breakdown for the running agent. */
  context?: ContextBreakdown;
  /** Open task; Compact state is reset when it changes. */
  taskId?: string | null;
  /** Set when Compact is available for the open task. */
  compactTaskId?: string;

  onSend: (text: string, files?: string[]) => void;
  onRagUploadComplete?: (message: string) => void;
  /** Model picker shown next to the send button. */
  modelName?: string;
  modelOptions?: string[];
  modelTitle?: string;
  onModelChange?: (model: string) => void;
}

const RAG_ACCEPT =
  ".pdf,.txt,.md,.csv,.doc,.docx,.ppt,.pptx,.xls,.xlsx,.html,.htm,.json,.py,.js";
const MIN_INPUT_HEIGHT = 24;
const MAX_INPUT_HEIGHT = 160;

function extensionFromMime(mime: string): string {
  if (mime === "image/jpeg") return ".jpg";
  if (mime === "image/webp") return ".webp";
  if (mime === "image/gif") return ".gif";
  return ".png";
}

function contextUsageLabel(context: ContextBreakdown): string {
  if (context.context_window && context.context_window > 0) {
    return `${Math.round((context.total / context.context_window) * 100)}%`;
  }
  return fmt(context.total);
}

const CONTEXT_POPOVER_MARGIN = 16;
const CONTEXT_POPOVER_WIDTH = 420;
const CONTEXT_POPOVER_GAP = 10;
const CONTEXT_POPOVER_ARROW_INSET = 16;

function ContextUsageButton({
  context,
  compactTaskId,
}: {
  context: ContextBreakdown;
  compactTaskId?: string;
}) {
  const [open, setOpen] = useState(false);
  // The popover stays mounted (hidden) after first open to keep Compact progress and result.
  const [mounted, setMounted] = useState(false);
  const [compacted, setCompacted] = useState<ContextBreakdown | null>(null);
  const [popoverStyle, setPopoverStyle] = useState<CSSProperties>({});
  const rootRef = useRef<HTMLDivElement>(null);
  const popoverRef = useRef<HTMLDivElement>(null);
  const closeTimerRef = useRef<number | null>(null);
  const shown = compacted ?? context;
  const label = contextUsageLabel(shown);

  useEffect(() => {
    setCompacted(null);
  }, [context]);

  const clearCloseTimer = useCallback(() => {
    if (closeTimerRef.current != null) {
      window.clearTimeout(closeTimerRef.current);
      closeTimerRef.current = null;
    }
  }, []);

  const openPopover = useCallback(() => {
    clearCloseTimer();
    setMounted(true);
    setOpen(true);
  }, [clearCloseTimer]);

  const scheduleClose = useCallback(() => {
    clearCloseTimer();
    closeTimerRef.current = window.setTimeout(() => setOpen(false), 120);
  }, [clearCloseTimer]);

  const updatePopoverPosition = useCallback(() => {
    const root = rootRef.current;
    if (!root) return;
    const btn = root.querySelector(".chat-context-btn") ?? root;
    const btnRect = btn.getBoundingClientRect();
    const width = Math.min(
      CONTEXT_POPOVER_WIDTH,
      window.innerWidth - CONTEXT_POPOVER_MARGIN * 2,
    );
    const btnCenter = btnRect.left + btnRect.width / 2;
    let left = btnCenter - width / 2;
    if (left < CONTEXT_POPOVER_MARGIN) left = CONTEXT_POPOVER_MARGIN;
    if (left + width > window.innerWidth - CONTEXT_POPOVER_MARGIN) {
      left = Math.max(
        CONTEXT_POPOVER_MARGIN,
        window.innerWidth - CONTEXT_POPOVER_MARGIN - width,
      );
    }
    const arrowX = Math.min(
      Math.max(btnCenter - left, CONTEXT_POPOVER_ARROW_INSET),
      width - CONTEXT_POPOVER_ARROW_INSET,
    );
    const height = popoverRef.current?.offsetHeight ?? 0;
    if (height === 0) {
      window.requestAnimationFrame(updatePopoverPosition);
    }
    let bottom = window.innerHeight - btnRect.top + CONTEXT_POPOVER_GAP;
    if (height > 0) {
      const top = window.innerHeight - bottom - height;
      if (top < CONTEXT_POPOVER_MARGIN) {
        bottom = Math.max(
          CONTEXT_POPOVER_MARGIN,
          window.innerHeight - CONTEXT_POPOVER_MARGIN - height,
        );
      }
    }
    setPopoverStyle({
      position: "fixed",
      left,
      width,
      bottom,
      ["--context-arrow-x" as string]: `${arrowX}px`,
    } as CSSProperties);
  }, []);

  useLayoutEffect(() => {
    if (!open) return;
    updatePopoverPosition();
    window.addEventListener("resize", updatePopoverPosition);
    window.addEventListener("scroll", updatePopoverPosition, true);
    return () => {
      window.removeEventListener("resize", updatePopoverPosition);
      window.removeEventListener("scroll", updatePopoverPosition, true);
    };
  }, [open, updatePopoverPosition]);

  useEffect(() => {
    if (!open) return;
    function onPointerDown(e: MouseEvent) {
      const target = e.target as Node;
      if (rootRef.current?.contains(target)) return;
      if ((target as Element).closest?.(".chat-context-popover")) return;
      setOpen(false);
    }
    function onKeyDown(e: globalThis.KeyboardEvent) {
      if (e.key === "Escape") setOpen(false);
    }
    document.addEventListener("mousedown", onPointerDown);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      document.removeEventListener("mousedown", onPointerDown);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [open]);

  useEffect(() => () => clearCloseTimer(), [clearCloseTimer]);

  return (
    <div
      ref={rootRef}
      className={`chat-context-usage${open ? " is-open" : ""}`}
      onMouseEnter={openPopover}
      onMouseLeave={scheduleClose}
    >
      <button
        type="button"
        className="chat-context-btn"
        title="컨텍스트 사용량"
        aria-label={`컨텍스트 사용량 ${label}`}
        aria-expanded={open}
        onClick={openPopover}
        onFocus={openPopover}
      >
        {label}
      </button>
      {mounted
        ? createPortal(
            <div
              ref={popoverRef}
              className="chat-context-popover"
              style={open ? popoverStyle : { display: "none" }}
              role="dialog"
              aria-label="컨텍스트 상세"
              onMouseEnter={openPopover}
              onMouseLeave={scheduleClose}
            >
              <ContextBar
                context={shown}
                compactTaskId={compactTaskId}
                onContextChange={setCompacted}
              />
            </div>,
            document.body,
          )
        : null}
    </div>
  );
}

export function ChatInput({
  disabled,
  waiting = false,
  streamEvents = [],
  streamText = "",
  context,
  taskId,
  compactTaskId,
  onSend,
  onRagUploadComplete,
  modelName = "",
  modelOptions = [],
  modelTitle = "Model",
  onModelChange,
}: Props) {
  const [modelOpen, setModelOpen] = useState(false);
  const modelBtnRef = useRef<HTMLButtonElement>(null);
  const [value, setValue] = useState("");
  const [menuOpen, setMenuOpen] = useState(false);
  const [menuPosition, setMenuPosition] = useState<{
    left: number;
    top: number;
    width: number;
  } | null>(null);
  const [uploading, setUploading] = useState(false);
  const [uploadError, setUploadError] = useState<string | null>(null);
  const [attachments, setAttachments] = useState<AttachedImage[]>([]);
  const attachmentsRef = useRef<AttachedImage[]>([]);
  const addWrapRef = useRef<HTMLDivElement>(null);
  const menuPortalRef = useRef<HTMLDivElement>(null);
  const addBtnRef = useRef<HTMLButtonElement>(null);
  const inputWrapRef = useRef<HTMLFormElement>(null);
  const fileInputRef = useRef<HTMLInputElement>(null);
  const textareaRef = useRef<HTMLTextAreaElement>(null);

  attachmentsRef.current = attachments;

  useEffect(() => {
    if (!uploadError) return;
    const timer = window.setTimeout(() => setUploadError(null), 5000);
    return () => window.clearTimeout(timer);
  }, [uploadError]);

  function localizeUploadError(raw: string): string {
    const text = raw.trim();
    const lower = text.toLowerCase();
    try {
      const parsed = JSON.parse(text) as { detail?: string };
      if (parsed?.detail) return localizeUploadError(parsed.detail);
    } catch {
      /* not JSON */
    }
    if (lower.includes("rag document upload is disabled")) {
      return "RAG 문서 업로드가 비활성화되어 있습니다. Knowledge Base 조회(retrieve)를 사용하세요.";
    }
    if (lower.includes("failed to upload file to s3")) {
      return "S3에 파일 업로드에 실패했습니다.";
    }
    if (lower.includes("knowledge base sync failed")) {
      return "파일은 업로드되었지만 Knowledge Base 동기화에 실패했습니다.";
    }
    if (lower.includes("unable to check knowledge base sync")) {
      return "현재 Knowledge Base 동기화 상태를 확인할 수 없습니다. 잠시 후 다시 시도해주세요.";
    }
    if (
      lower.includes("이전에 업로드된 파일을 처리") ||
      text.includes("조금후 다시 시도")
    ) {
      return "현재 이전에 업로드된 파일을 처리하고 있습니다. 조금후 다시 시도해주세요.";
    }
    if (
      lower.includes("file uploaded but knowledge base sync failed") ||
      lower.includes("knowledge base sync failed")
    ) {
      return "파일은 업로드되었지만 Knowledge Base 동기화에 실패했습니다.";
    }
    if (lower.includes("empty file")) return "빈 파일입니다.";
    if (lower.includes("file name is required")) return "파일 이름이 필요합니다.";
    if (lower.startsWith("unsupported file type")) {
      const ext = text.split(":")[1]?.trim() || "(없음)";
      return `지원하지 않는 파일 형식입니다: ${ext}`;
    }
    return text;
  }

  function adjustInputHeight() {
    const el = textareaRef.current;
    if (!el) return;
    el.style.height = "auto";
    const next = Math.min(
      Math.max(el.scrollHeight, MIN_INPUT_HEIGHT),
      MAX_INPUT_HEIGHT,
    );
    el.style.height = `${next}px`;
  }

  useLayoutEffect(() => {
    adjustInputHeight();
  }, [value]);

  useEffect(() => {
    return () => {
      for (const item of attachmentsRef.current) {
        if (item.previewUrl.startsWith("blob:")) {
          URL.revokeObjectURL(item.previewUrl);
        }
      }
    };
  }, []);

  function updateMenuPosition() {
    const rect = inputWrapRef.current?.getBoundingClientRect();
    if (!rect) return;
    setMenuPosition({
      left: rect.left,
      top: rect.top - 8,
      width: rect.width,
    });
  }

  useEffect(() => {
    if (!menuOpen) {
      setMenuPosition(null);
      return;
    }

    updateMenuPosition();
    window.addEventListener("resize", updateMenuPosition);
    window.addEventListener("scroll", updateMenuPosition, true);

    function onPointerDown(e: MouseEvent) {
      const target = e.target as Node;
      if (addWrapRef.current?.contains(target)) return;
      if (menuPortalRef.current?.contains(target)) return;
      setMenuOpen(false);
    }
    function onKeyDown(e: globalThis.KeyboardEvent) {
      if (e.key === "Escape") setMenuOpen(false);
    }

    document.addEventListener("mousedown", onPointerDown);
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("resize", updateMenuPosition);
      window.removeEventListener("scroll", updateMenuPosition, true);
      document.removeEventListener("mousedown", onPointerDown);
      window.removeEventListener("keydown", onKeyDown);
    };
  }, [menuOpen]);

  function submit() {
    const text = value.trim();
    const files = attachments.map((item) => item.url);
    if ((!text && files.length === 0) || disabled || uploading) return;
    onSend(text, files);
    setValue("");
    setAttachments((prev) => {
      for (const item of prev) {
        if (item.previewUrl.startsWith("blob:")) {
          URL.revokeObjectURL(item.previewUrl);
        }
      }
      return [];
    });
  }

  function onKeyDown(e: KeyboardEvent<HTMLTextAreaElement>) {
    if (e.key === "Enter" && !e.shiftKey) {
      e.preventDefault();
      submit();
    }
  }

  function onSubmit(e: FormEvent) {
    e.preventDefault();
    submit();
  }

  async function uploadImageFile(file: File) {
    setUploading(true);
    setUploadError(null);
    const previewUrl = URL.createObjectURL(file);
    try {
      const result = await api.uploadFile(file);
      setAttachments((prev) => [
        ...prev,
        {
          url: result.url,
          name: result.file_name,
          previewUrl,
        },
      ]);
    } catch (err) {
      URL.revokeObjectURL(previewUrl);
      const message = err instanceof Error ? err.message : String(err);
      setUploadError(message);
    } finally {
      setUploading(false);
    }
  }

  async function onPaste(e: ClipboardEvent<HTMLTextAreaElement>) {
    const items = e.clipboardData?.items;
    if (!items || disabled || uploading) return;

    const imageFiles: File[] = [];
    for (const item of Array.from(items)) {
      if (!item.type.startsWith("image/")) continue;
      const blob = item.getAsFile();
      if (!blob) continue;
      const ext = extensionFromMime(item.type || blob.type);
      const named =
        blob.name && blob.name !== "image.png"
          ? blob
          : new File([blob], `pasted_screenshot${ext}`, {
              type: item.type || blob.type || "image/png",
            });
      imageFiles.push(named);
    }

    if (imageFiles.length === 0) return;

    e.preventDefault();
    for (const file of imageFiles) {
      await uploadImageFile(file);
    }
  }

  function removeAttachment(url: string) {
    setAttachments((prev) => {
      const next: AttachedImage[] = [];
      for (const item of prev) {
        if (item.url === url) {
          if (item.previewUrl.startsWith("blob:")) {
            URL.revokeObjectURL(item.previewUrl);
          }
          continue;
        }
        next.push(item);
      }
      return next;
    });
  }

  function openRagUpload() {
    setMenuOpen(false);
    setUploadError(null);
    fileInputRef.current?.click();
  }

  async function onFileSelected(e: React.ChangeEvent<HTMLInputElement>) {
    const files = Array.from(e.target.files ?? []);
    e.target.value = "";
    if (files.length === 0 || disabled || uploading) return;

    setUploading(true);
    setUploadError(null);
    try {
      for (const file of files) {
        const result = await api.uploadToRag(file);
        onRagUploadComplete?.(result.message);
      }
    } catch (err) {
      const message = err instanceof Error ? err.message : String(err);
      setUploadError(localizeUploadError(message));
    } finally {
      setUploading(false);
    }
  }

  const inputDisabled = disabled || uploading;
  const canSend = !inputDisabled && (value.trim().length > 0 || attachments.length > 0);

  const menu =
    menuOpen && menuPosition
      ? createPortal(
          <div
            ref={menuPortalRef}
            className="chat-add-menu chat-add-menu-portal"
            role="menu"
            style={{
              left: menuPosition.left,
              top: menuPosition.top,
              width: menuPosition.width,
            }}
          >
            <button
              type="button"
              className="chat-add-menu-item"
              role="menuitem"
              onClick={openRagUpload}
            >
              <span className="chat-add-menu-icon" aria-hidden="true">
                <svg width="16" height="16" viewBox="0 0 16 16">
                  <path
                    d="M4 2.5h5.5L12 5v8.5a.5.5 0 0 1-.5.5H4a.5.5 0 0 1-.5-.5v-11a.5.5 0 0 1 .5-.5Z"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="1.2"
                  />
                  <path
                    d="M9.5 2.5V5H12"
                    fill="none"
                    stroke="currentColor"
                    strokeWidth="1.2"
                  />
                </svg>
              </span>
              <span className="chat-add-menu-text">
                <span className="chat-add-menu-label">Upload to RAG</span>
                <span className="chat-add-menu-desc">
                  S3에 업로드하고 Knowledge Base 동기화
                </span>
              </span>
            </button>
          </div>,
          document.body,
        )
      : null;

  return (
    <div className={`chat-input-area${waiting ? " is-waiting" : ""}`}>
      <AgentActivityStrip
        waiting={waiting}
        streamEvents={streamEvents}
        streamText={streamText}
        context={context}
      />
      {uploadError && (
        <div className="chat-upload-error" role="alert">
          {uploadError}
        </div>
      )}
      {uploading && (
        <div className="chat-upload-status" role="status">
          업로드 중...
        </div>
      )}
      <form className="chat-input-wrap" ref={inputWrapRef} onSubmit={onSubmit}>
        <input
          ref={fileInputRef}
          type="file"
          className="chat-file-input"
          accept={RAG_ACCEPT}
          multiple
          onChange={onFileSelected}
          tabIndex={-1}
          aria-hidden="true"
        />
        {attachments.length > 0 && (
          <div className="chat-attachments" aria-label="첨부 파일">
            {attachments.map((item) => {
              const isImage = /\.(png|jpe?g|gif|webp)$/i.test(item.name);
              return (
                <div key={item.url} className="chat-attachment">
                  {isImage ? (
                    <img src={item.previewUrl} alt={item.name} />
                  ) : (
                    <div className="chat-attachment-file" title={item.name}>
                      <span aria-hidden="true">DOC</span>
                      <span>{item.name}</span>
                    </div>
                  )}
                  <button
                    type="button"
                    className="chat-attachment-remove"
                    aria-label={`${item.name} 제거`}
                    onClick={() => removeAttachment(item.url)}
                    disabled={inputDisabled}
                  >
                    ×
                  </button>
                </div>
              );
            })}
          </div>
        )}
        <textarea
          ref={textareaRef}
          className="chat-input"
          rows={1}
          placeholder="메시지를 입력하거나 이미지를 붙여넣으세요..."
          value={value}
          disabled={disabled}
          onChange={(e) => setValue(e.target.value)}
          onKeyDown={onKeyDown}
          onPaste={onPaste}
        />
        <div className="chat-input-toolbar">
          <div className="chat-input-add-wrap" ref={addWrapRef}>
            <button
              ref={addBtnRef}
              type="button"
              className="chat-add-btn"
              aria-label="추가"
              aria-expanded={menuOpen}
              disabled={inputDisabled}
              onClick={() => setMenuOpen((open) => !open)}
            >
              <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
                <path
                  d="M8 3v10M3 8h10"
                  stroke="currentColor"
                  strokeWidth="1.5"
                  strokeLinecap="round"
                />
              </svg>
            </button>
          </div>
          <div className="chat-input-actions">
            {context ? (
              <ContextUsageButton
                key={taskId ?? undefined}
                context={context}
                compactTaskId={waiting ? undefined : compactTaskId}
              />
            ) : null}
            {onModelChange && (
              <button
                ref={modelBtnRef}
                type="button"
                className="chat-model-btn"
                title={modelName || "Model"}
                aria-label={`모델 선택: ${modelName || "Model"}`}
                aria-haspopup="dialog"
                aria-expanded={modelOpen}
                onClick={() => setModelOpen((open) => !open)}
              >
                <span>{modelName.replace(/^(Claude|OpenAI) /, "") || "Model"}</span>
                <ChevronIcon className="chat-model-chevron" />
              </button>
            )}
            <button
              className="chat-send-btn"
              type="submit"
              aria-label="전송"
              disabled={!canSend}
            >
              <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
                <path
                  d="M8 12.5V3.5M4.5 7 8 3.5 11.5 7"
                  fill="none"
                  stroke="currentColor"
                  strokeWidth="1.6"
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              </svg>
            </button>
          </div>
        </div>
      </form>
      {menu}
      {modelOpen && onModelChange && (
        <ConfigDrawer
          title={modelTitle}
          options={modelOptions}
          selected={modelName ? [modelName] : []}
          mode="single"
          variant="menu"
          anchorEl={modelBtnRef.current}
          onChange={(next) => next[0] && onModelChange(next[0])}
          onClose={() => setModelOpen(false)}
        />
      )}
    </div>
  );
}
