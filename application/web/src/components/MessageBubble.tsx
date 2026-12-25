import { useState, type ReactNode } from "react";
import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";
import type { ContextBreakdown, Message, ToolEvent } from "../types";
import { ToolTimeline } from "./ToolTimeline";
import { ContextBar, fmt } from "./AgentActivityStrip";

interface Props {
  role: "user" | "assistant";
  content: string;
  images?: string[];
  toolEvents?: ToolEvent[];
  /** True while this message is still streaming (pending tool calls show a spinner). */
  live?: boolean;
  /** Set on the latest assistant message only: shows the Compact button. */
  compactTaskId?: string;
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

export function MessageBubble(props: Props) {
  const { rest, context: persisted } = extractContext(props.toolEvents ?? []);
  // Breakdown recomputed by Compact; shown in both the summary line and the bar.
  const [compacted, setCompacted] = useState<ContextBreakdown | null>(null);
  const context = compacted ?? persisted;
  const bubble = <MessageBubbleBody {...props} toolEvents={rest} />;
  if (!context || props.role !== "assistant" || props.live) return bubble;
  return (
    <>
      {bubble}
      <div className="message-context-row">
        <details className="message-context">
          <summary>
            컨텍스트 구성 = {context.total.toLocaleString()} tokens
            {context.context_window
              ? ` (${((context.total / context.context_window) * 100).toFixed(1)}% of ${fmt(context.context_window)})`
              : ""}
          </summary>
          <ContextBar
            context={context}
            compactTaskId={props.compactTaskId}
            onContextChange={setCompacted}
          />
        </details>
      </div>
    </>
  );
}

function MessageBubbleBody({ role, content, images = [], toolEvents = [], live = false }: Props) {
  const visibleEvents = filterSupersededTextEvents(toolEvents, content);
  const hasTimelineText = visibleEvents.some((event) => event.type === "text");
  const normalizedContent = normalizeText(content);
  const contentCoveredByTimeline = visibleEvents.some(
    (event) => event.type === "text" && normalizeText(event.data ?? "") === normalizedContent,
  );
  const showTrailingContent = normalizedContent.length > 0 && !contentCoveredByTimeline;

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
    </div>
  );
}

export function MessageFromRecord({
  message,
  compactTaskId,
}: {
  message: Message;
  compactTaskId?: string;
}) {
  return (
    <MessageBubble
      compactTaskId={compactTaskId}
      role={message.role}
      content={message.content}
      images={message.images}
      toolEvents={message.tool_events}
    />
  );
}
