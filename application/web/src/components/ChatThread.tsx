import { useEffect, useRef, type ReactNode } from "react";
import type { Message, ToolEvent } from "../types";
import { MessageBubble, MessageFromRecord } from "./MessageBubble";
import { MenuIcon, SidebarToggleIcon } from "./SidebarIcons";

interface Props {
  messages: Message[];
  /** True while switching chats and fetching history. */
  loading?: boolean;
  streaming: boolean;
  streamText: string;
  streamEvents: ToolEvent[];
  taskTitle: string;
  taskId?: string | null;
  onMenuClick?: () => void;
  sidebarHidden?: boolean;
  footer?: ReactNode;
}

export function ChatThread({
  messages,
  loading = false,
  streaming,
  streamText,
  streamEvents,
  taskTitle,
  taskId,
  onMenuClick,
  sidebarHidden = false,
  footer,
}: Props) {
  const bottomRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ behavior: "smooth" });
  }, [messages, streamText, streamEvents]);

  return (
    <>
      <header className="main-header">
        <button
          type="button"
          className="menu-btn"
          aria-label={sidebarHidden ? "사이드바 열기" : "메뉴 열기"}
          title={sidebarHidden ? "사이드바 열기" : "메뉴 열기"}
          onClick={onMenuClick}
        >
          {sidebarHidden ? (
            <SidebarToggleIcon className="sidebar-icon" />
          ) : (
            <MenuIcon className="sidebar-icon" />
          )}
        </button>
        <span className="main-header-title">{taskTitle}</span>
      </header>
      <div className="chat-scroll">
        <div className="chat-thread">
                    {loading && (
            <div className="chat-messages-loading" role="status" aria-live="polite">
              <div className="sync-progress-spinner" aria-hidden="true" />
              <p>메시지를 불러오는 중…</p>
            </div>
          )}
          {!loading && messages.length === 0 && !streaming && (
            <div className="empty-state">
              <p>Amazon Bedrock AgentCore 기반 에이전트입니다.</p>
              <p>메뉴에서 Skill과 MCP를, 입력창에서 모델을 고르고 대화를 시작하세요.</p>
            </div>
          )}
          {messages.map((m, i) => (
            <MessageFromRecord
              key={m.id}
              message={m}
              compactTaskId={
                taskId && !streaming && i === messages.length - 1 ? taskId : undefined
              }
            />
          ))}
          {streaming && (
            <>
              {streamEvents.length > 0 || streamText ? (
                <MessageBubble
                  role="assistant"
                  content={streamText}
                  toolEvents={streamEvents}
                  live
                />
              ) : (
                <div className="message-row assistant">
                  <div className="streaming-indicator" aria-label="Thinking">
                    Thinking
                    <span className="thinking-ellipsis" aria-hidden="true" />
                  </div>
                </div>
              )}
            </>
          )}
          <div ref={bottomRef} />
        </div>
      </div>
      {footer}
    </>
  );
}
