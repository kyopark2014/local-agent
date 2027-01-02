import { useRef, useEffect, useState, type ReactNode } from "react";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import type { ContextBreakdown, Message, ToolEvent } from "../types";
import { ToolTimeline } from "./ToolTimeline";

interface Props {
  role: "user" | "assistant";
  content: string;
  images?: string[];
  toolEvents?: ToolEvent[];
  /** True while this message is still streaming (pending tool calls show a spinner). */
  live?: boolean;
  /** ISO timestamp shown on hover with the copy action. */
  createdAt?: string;
}

function normalizeText(value: string): string {
  return value.trim().replace(/\s+/g, " ");
}

function isStreamingPrefixOfFinal(partial: string, finalText: string): boolean {
  if (!partial || !finalText) return false;
  if (finalText.startsWith(partial) || partial.startsWith(finalText)) return true;
  const headLen = Math.min(partial.length, finalText.length, 80);
  return partial.slice(0, headLen) === finalText.slice(0, headLen);
}

function filterSupersededTextEvents(events: ToolEvent[], content: string): ToolEvent[] {
  const normalizedContent = normalizeText(content);
  const textIndexes = events
    .map((event, index) => (event.type === "text" ? index : -1))
    .filter((index) => index >= 0);
  const hidden = new Set<number>();

  for (let i = 0; i < textIndexes.length; i += 1) {
    const index = textIndexes[i];
    const text = normalizeText(events[index].data ?? "");
    for (let j = i + 1; j < textIndexes.length; j += 1) {
      const laterIndex = textIndexes[j];
      const later = normalizeText(events[laterIndex].data ?? "");
      if (isStreamingPrefixOfFinal(text, later) && text.length < later.length) {
        hidden.add(index);
        break;
      }
    }
    if (
      !hidden.has(index) &&
      normalizedContent &&
      isStreamingPrefixOfFinal(text, normalizedContent) &&
      text.length < normalizedContent.length
    ) {
      hidden.add(index);
    }
  }

  return events.filter((_, index) => !hidden.has(index));
}

function MarkdownText({ content }: { content: string }) {
  return (
    <ReactMarkdown
      // 6F~12F, 2~2.5처럼 범위에 쓰는 단일 ~ 는 그대로 둔다.
      // 취소선은 ~~텍스트~~ 만 적용한다.
      remarkPlugins={[[remarkGfm, { singleTilde: false }]]}
    >
      {content}
    </ReactMarkdown>
  );
}

/** Render events in order; consecutive tool/info events collapse into one ToolTimeline. */
function renderTimelineEvents(
  events: ToolEvent[],
  role: "user" | "assistant",
  live: boolean,
) {
  const out: ReactNode[] = [];
  let group: ToolEvent[] = [];
  const flush = (at: number) => {
    if (group.length === 0) return;
    out.push(<ToolTimeline key={`tools-${at}`} events={group} live={live} />);
    group = [];
  };
  events.forEach((event, index) => {
    if (event.type === "text") {
      flush(index);
      out.push(
        <div key={`text-${index}`} className="message-bubble">
          {role === "assistant" ? (
            <MarkdownText content={event.data ?? ""} />
          ) : (
            event.data
          )}
        </div>,
      );
    } else {
      group.push(event);
    }
  });
  flush(events.length);
  return out;
}

/** Persisted per-run token breakdown (latest "context" event), if any. */
function extractContext(events: ToolEvent[]): {
  rest: ToolEvent[];
  context?: ContextBreakdown;
} {
  const ctxEvent = [...events].reverse().find((e) => e.type === "context");
  if (!ctxEvent) return { rest: events };
  const raw = ctxEvent.data as unknown;
  const context =
    raw && typeof raw === "object" ? (raw as ContextBreakdown) : undefined;
  return { rest: events.filter((e) => e.type !== "context"), context };
}

async function copyTextToClipboard(text: string): Promise<void> {
  if (navigator.clipboard?.writeText) {
    try {
      await navigator.clipboard.writeText(text);
      return;
    } catch {
      // Fall through when the Clipboard API is blocked or the document is unfocused.
    }
  }

  // Fallback for older browsers / non-secure contexts
  const textarea = document.createElement("textarea");
  textarea.value = text;
  textarea.setAttribute("readonly", "");
  textarea.style.position = "fixed";
  textarea.style.left = "-9999px";
  document.body.appendChild(textarea);
  textarea.select();
  const copied = document.execCommand("copy");
  document.body.removeChild(textarea);
  if (!copied) {
    throw new Error("Copy failed");
  }
}

const COPY_ICON = (
  <svg viewBox="0 0 16 16" aria-hidden="true">
    <path
      fill="currentColor"
      d="M5 2a2 2 0 0 0-2 2v7h1.5V4a.5.5 0 0 1 .5-.5h6V2H5Zm3 3a2 2 0 0 0-2 2v6a2 2 0 0 0 2 2h5a2 2 0 0 0 2-2V7a2 2 0 0 0-2-2H8Zm0 1.5h5a.5.5 0 0 1 .5.5v6a.5.5 0 0 1-.5.5H8a.5.5 0 0 1-.5-.5V7a.5.5 0 0 1 .5-.5Z"
    />
  </svg>
);

function isSameLocalDay(a: Date, b: Date): boolean {
  return (
    a.getFullYear() === b.getFullYear() &&
    a.getMonth() === b.getMonth() &&
    a.getDate() === b.getDate()
  );
}

function formatMessageTime(value: string | undefined): { label: string; dateTime: string } | null {
  if (!value) return null;
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return null;
  const now = new Date();
  const time = date.toLocaleTimeString("ko-KR", {
    hour: "numeric",
    minute: "2-digit",
    hour12: true,
  });
  if (isSameLocalDay(date, now)) {
    return { dateTime: date.toISOString(), label: time };
  }
  const sameYear = date.getFullYear() === now.getFullYear();
  const day = date.toLocaleDateString("ko-KR", {
    month: "long",
    day: "numeric",
    ...(sameYear ? {} : { year: "numeric" }),
  });
  return { dateTime: date.toISOString(), label: `${day} ${time}` };
}

/** Collect the visible assistant text, matching what the timeline actually renders. */
function collectAssistantCopyText(content: string, toolEvents: ToolEvent[]): string {
  const visibleEvents = filterSupersededTextEvents(toolEvents, content);
  const parts: string[] = [];
  for (const event of visibleEvents) {
    if (event.type === "text" && (event.data ?? "").trim()) {
      parts.push((event.data ?? "").trim());
    }
  }
  const normalizedContent = normalizeText(content);
  const covered = visibleEvents.some(
    (event) => event.type === "text" && normalizeText(event.data ?? "") === normalizedContent,
  );
  if (normalizedContent && !covered) {
    parts.push(content.trim());
  }
  if (parts.length === 0) return content.trim();
  return parts.join("\n\n");
}

function MessageActions({
  copyText,
  createdAt,
}: {
  copyText: string;
  createdAt?: string;
}) {
  const [copied, setCopied] = useState(false);
  const copiedTimerRef = useRef<number | null>(null);
  const time = formatMessageTime(createdAt);

  useEffect(() => {
    return () => {
      if (copiedTimerRef.current != null) {
        window.clearTimeout(copiedTimerRef.current);
      }
    };
  }, []);

  async function handleCopy() {
    if (!copyText) return;
    try {
      await copyTextToClipboard(copyText);
      setCopied(true);
      if (copiedTimerRef.current != null) {
        window.clearTimeout(copiedTimerRef.current);
      }
      copiedTimerRef.current = window.setTimeout(() => {
        setCopied(false);
        copiedTimerRef.current = null;
      }, 1500);
    } catch (err) {
      console.error("Copy failed", err);
    }
  }

  if (!copyText && !time) return null;

  return (
    <div className={`message-actions${copied ? " is-copied" : ""}`}>
      {copyText ? (
        <button
          type="button"
          className="message-copy-btn"
          onClick={() => void handleCopy()}
          aria-label={copied ? "복사됨" : "복사"}
          title={copied ? "복사됨" : "복사"}
        >
          {COPY_ICON}
          <span>{copied ? "복사됨" : "복사"}</span>
        </button>
      ) : null}
      {time ? (
        <time className="message-time" dateTime={time.dateTime}>
          {time.label}
        </time>
      ) : null}
    </div>
  );
}

export function MessageBubble(props: Props) {
  const { rest } = extractContext(props.toolEvents ?? []);
  return <MessageBubbleBody {...props} toolEvents={rest} />;
}

function MessageBubbleBody({
  role,
  content,
  images = [],
  toolEvents = [],
  live = false,
  createdAt,
}: Props) {
  const visibleEvents = filterSupersededTextEvents(toolEvents, content);
  const hasTimelineText = visibleEvents.some((event) => event.type === "text");
  const normalizedContent = normalizeText(content);
  const contentCoveredByTimeline = visibleEvents.some(
    (event) => event.type === "text" && normalizeText(event.data ?? "") === normalizedContent,
  );
  const showTrailingContent = normalizedContent.length > 0 && !contentCoveredByTimeline;
  const assistantActions =
    role === "assistant" && !live ? (
      <MessageActions
        copyText={collectAssistantCopyText(content, toolEvents)}
        createdAt={createdAt}
      />
    ) : null;

  if (hasTimelineText) {
    return (
      <div className={`message-row ${role}`}>
        <div className="message-timeline">
          {renderTimelineEvents(visibleEvents, role, live)}
        </div>
        {showTrailingContent && (
          <div className="message-bubble">
            {role === "assistant" ? <MarkdownText content={content} /> : content}
          </div>
        )}
        {images.length > 0 && (
          <div className="message-images">
            {images.map((url) => (
              <img key={url} src={url} alt="" />
            ))}
          </div>
        )}
        {assistantActions}
      </div>
    );
  }

  return (
    <div className={`message-row ${role}`}>
      {toolEvents.length > 0 && (
        <div className="tool-events">
          <ToolTimeline events={toolEvents} live={live} />
        </div>
      )}
      {role === "user" && images.length > 0 && (
        <div className="message-images">
          {images.map((url) => (
            <img key={url} src={url} alt="" />
          ))}
        </div>
      )}
      {content.trim() && (
        <div className="message-bubble">
          {role === "assistant" ? <MarkdownText content={content} /> : content}
        </div>
      )}
      {role !== "user" && images.length > 0 && (
        <div className="message-images">
          {images.map((url) => (
            <img key={url} src={url} alt="" />
          ))}
        </div>
      )}
      {assistantActions}
    </div>
  );
}

export function MessageFromRecord({ message }: { message: Message }) {
  return (
    <MessageBubble
      role={message.role}
      content={message.content}
      images={message.images}
      toolEvents={message.tool_events}
      createdAt={message.created_at}
    />
  );
}
