# Agent 애플리케이션의 구현

Mac에서 단독 실행하는 MCP/Skill 기반 로컬 에이전트입니다.

- **권장 UI:** SwiftUI 네이티브 앱 ([`MacApp/`](MacApp/))
- **백엔드:** Python FastAPI + LangGraph (포트 8501)
- **LLM:** Amazon Bedrock
- **지식:** Bedrock Knowledge Base **조회(retrieve)** + 문서 **S3 업로드 / KB sync**
- **도구:** 로컬 MCP(stdio) + 로컬 Skills
- **제외:** CloudFront 공유 URL(선택), AgentCore Gateway 웹검색, AgentCore Memory

Optional: React Web UI (`./run_local.sh`) — 개발/디버그용.

## 아키텍처

```text
Seyeon.app (SwiftUI / macOS)
    │  REST + SSE + cookie
    │  (auto-starts uvicorn)
    ▼
FastAPI (application/server.py :8501)
    │  chat.run_agent(...)
    ▼
LangGraph + local MCP + Skills + Bedrock
    └─ Knowledge Base retrieve
```

### 애플리케이션 구현

네이티브 Mac 클라이언트는 [`MacApp/`](MacApp/) 아래 **Swift / SwiftUI**로 구현되어 있으며, 제품 표시 이름은 **Seyeon**입니다. Python 백엔드와는 HTTP로만 통신하고, UI·세션·프로세스 기동은 앱이 담당합니다.

#### 사용 기술

| 영역 | 기술 |
|------|------|
| 언어·UI | Swift 5.9, SwiftUI (macOS 14+) |
| 프로젝트 생성 | [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`MacApp/project.yml` → `LocalAgent.xcodeproj`) |
| 패키지 | Swift Package Manager — [MarkdownUI](https://github.com/gonzalezreal/swift-markdown-ui) (GFM 마크다운 렌더) |
| 네트워킹 | `URLSession` REST + **SSE** 스트리밍, `HTTPCookieStorage`로 세션 쿠키 유지 |
| 백엔드 연동 | 로컬 FastAPI `http://127.0.0.1:8501` |
| 프로세스 | `Process`로 `scripts/run_api.sh`(uvicorn) 자동 기동 |
| 리소스 | Asset Catalog 앱 아이콘, App Sandbox **OFF** (Python·로컬 파일 접근) |

#### 구현 구조 (`MacApp/LocalAgent/`)

- **`LocalAgentApp` / `RootView`** — 윈도우·온보딩(User ID)·메인 레이아웃
- **`AppState`** — `@MainActor` ObservableObject. Task/메시지/스트리밍/설정 상태와 API·프로세스 오케스트레이션
- **`APIClient`** — `/api/session`, tasks, chat SSE, 파일 업로드, config 등
- **`PythonProcessManager`** — health 확인 후 미기동 시 백엔드 프로세스 spawn
- **`Views/`** — 사이드바(PINNED/TASKS, Skill·MCP·Model 인라인 패널), 채팅, Tool 타임라인, 설정 시트
- **`Theme/`** — Codex 스타일 다크 테마, 스크롤바 커스텀(AppKit `NSScroller`)

#### 동작 흐름

1. 앱 기동 → `/api/health` 확인 → 실패 시 `run_api.sh`로 uvicorn 기동
2. User ID로 `/api/session` 설정(쿠키) → Task 목록·config 로드
3. 채팅 전송 → SSE로 `token` / `text` / `tool` / `tool_result` / `done` 수신
4. UI는 **타임라인 순서**(AI 텍스트 → Tool → Tool result → 최종 답변)로 렌더. Tool 직전에 진행 중 텍스트를 flush해 순서가 뒤집히지 않게 함
5. 이미지 첨부는 로컬 `application/uploads/`로 업로드 후 메시지에 URL 포함

#### 백엔드(참고)

에이전트 본체는 Python **FastAPI + LangGraph**이며, Bedrock LLM·Knowledge Base retrieve·로컬 MCP/Skills를 사용합니다. Mac 앱은 이 API의 클라이언트일 뿐, 웹(React) UI와 동일한 백엔드를 공유할 수 있습니다.

## 사전 요구사항

- macOS 14+
- Python 3.11+ (`pip install -r requirements.txt`)
- AWS 자격증명 (Bedrock Runtime + Bedrock Agent Runtime retrieve)
- 기존 Knowledge Base ID
- Xcode 15+ (네이티브 앱 빌드) 또는 Swift 6 toolchain (`swift build`)

선택 (스킬별): Node 20, LibreOffice, tesseract, Chrome/Playwright

## 설정

```bash
cp application/config.json.example application/config.json
# 또는
python scripts/setup_config.py
```

`config.json`에 다음을 확인하세요.

| 키 | 설명 |
|----|------|
| `knowledge_base_id` / `knowledge_base_name` | Bedrock KB |
| `s3_bucket` | RAG 문서 업로드 버킷 (예: `storage-for-rag-project-<accountId>-<region>`) |
| `data_source_id` | 없으면 기동 시 KB의 S3 data source에서 자동 조회 |

## Build and Run

Swift를 몰라도 됩니다. **Xcode에서 ▶ 버튼만 누르면** 됩니다.

### 0) Python 백엔드 준비 (최초 1회)

```bash
cd /Users/ksdyb/Documents/src/local-agent
python3 -m venv .venv
source .venv/bin/activate
pip install -r requirements.txt

cp application/config.json.example application/config.json
# 또는: python scripts/setup_config.py
```

### 1) Xcode 설치 (최초 1회)

App Store에서 **Xcode**를 설치합니다. (용량이 크고 시간이 걸립니다.)

설치 후 터미널에서 한 번:

```bash
sudo xcode-select -s /Applications/Xcode.app/Contents/Developer
sudo xcodebuild -license accept
```

`xcodegen`이 없으면:

```bash
brew install xcodegen
```

### 2) 프로젝트 열기

```bash
cd /Users/ksdyb/Documents/src/local-agent/MacApp
xcodegen generate
open LocalAgent.xcodeproj
```

### 3) 실행

1. 상단 타깃이 **LocalAgent**인지 확인
2. 왼쪽 위 **▶ (Run)** 또는 **⌘R**
3. 처음이면 **User ID** 입력
4. 앱이 Python 서버(`scripts/run_api.sh`)를 알아서 기동합니다
5. 채팅창에서 메시지를 보내면 됩니다

API만 따로 띄울 때:

```bash
./scripts/run_api.sh
```

Swift 소스 컴파일만 확인할 때 (Xcode GUI 없이):

```bash
cd MacApp && swift build
```

자세한 내용: [MacApp/README.md](MacApp/README.md)

### macOS 배포 패키지 (`.app` / `.dmg` / `.zip`)

```bash
chmod +x scripts/build_macos_release.sh
./scripts/build_macos_release.sh
```

결과물은 `dist/` 에 생성됩니다.

| 파일 | 설명 |
|------|------|
| `dist/Seyeon.app` | 실행 앱 |
| `dist/Seyeon-*-macos.dmg` | Applications 드래그 설치용 |
| `dist/Seyeon-*-macos.zip` | 압축 배포용 |

앱은 로컬 Python 백엔드(`local-agent` 저장소)가 필요합니다. 경로가 다르면 **Settings → Repo root**를 지정하세요.

### Web UI로 실행 (optional)

Xcode 설치 전이거나 웹으로 보고 싶을 때:

```bash
cd /Users/ksdyb/Documents/src/local-agent
source .venv/bin/activate
cd application && npm install && cd web && npm install && npm run build && cd ../..
./run_local.sh
```

브라우저: [http://localhost:8501](http://localhost:8501)

## 파일·아티팩트

- 채팅 이미지 → `application/uploads/`
- Agent 산출물 → `application/artifacts/`
- Task/메시지 → SQLite (`application/data/`)

## MCP / Skills

- **유지:** knowledge base, tavily, filesystem, korea_weather, browser-use, outlook 등
- **제외:** AgentCore Gateway `websearch`, AgentCore Memory MCP
- KB 문서: `+` → Upload to RAG (S3 `docs/` + Knowledge Base ingestion)
- 채팅 이미지 → `application/uploads/` (붙여넣기/드래그)

### Context Window Management

긴 대화·거대 도구 결과(문서 fetch 등)를 처리하기 위하여 [runtime_agent/langgraph/langgraph_agent.py](./application/langgraph_agent.py)는 **두 계층**으로 컨텍스트를 관리합니다. 도구 출력 크기를 제한하고, 토큰이 임계치 이상이면 Codex처럼 compaction을 수행합니다. checkpointer·UI의 전체 대화는 유지하고, **모델에 넣는 입력만** 줄입니다.

```text
call_model 파이프라인
  sanitize (Bedrock용)
    → Tool Result Cap          # Codex: ~10k tok, head+tail
    → thinking sanitize
    → Codex Compaction         # 토큰 90% 임계치 + handoff 요약
    → system + messages → LLM
```

| 계층 | 역할 | 기준 |
|------|------|------|
| **Tool Result Cap** | 개별 도구 출력 크기 억제 | **~10k tokens**, head+tail middle truncate, **LLM 요약 없음** |
| **Conversation Compaction** | 대화가 길어질 때 오래된 구간을 handoff 요약으로 접기 | tokens (window의 90%), Codex local 스타일 |

#### Tool Result Cap (Codex local)

Compaction만으로는 **한 턴 안의 거대 `ToolMessage`**(예: `web_fetch`의 `get_raw_text`, MCP 조회 JSON)를 막지 못합니다. OpenAI Codex와 같이 **토큰 예산 + 가운데 truncate(head+tail)** 로 자릅니다. **LLM으로 도구 결과를 요약하지 않습니다.**

참고: [Codex truncate.rs](https://github.com/openai/codex/blob/main/codex-rs/utils/string/src/truncate.rs), 기본 `tool_output_token_limit` ≈ 10,000 tokens.

**기본값**

| 항목 | 상수 | 값 |
|------|------|-----|
| 도구 결과 1개 | `TOOL_RESULT_MAX_TOKENS` | **10,000** tokens |
| 토큰 추정 | `approx_tokens_from_text` | UTF-8 bytes / 4 |
| 자르기 | `truncate_middle_with_token_budget` | head 50% + tail 50%, 가운데 삭제 |
| 턴 합산 budget | (없음) | Codex와 같이 **결과마다 독립** cap |

**초과 시 형태**

```text
Warning: truncated tool output (original token count: N)
<head>…M tokens truncated…<tail>
```

마커/`Warning` 헤더는 retained text 예산 바깥에 붙습니다(Codex와 동일).

**삽입 위치**

1. **`_action_node`** — `ToolNode.ainvoke` 직후, state/checkpointer에 넣기 **전** (`_cap_tool_node_result`)
2. **`call_model`** — Bedrock용 메시지 정규화 후 `cap_tool_messages` 재적용 (옛 체크포인트 방어)

UI/SSE의 `truncate_for_stream`(약 8k)과 **별개**입니다. `tool_call_id`는 유지됩니다.

```python
# runtime_agent/langgraph/langgraph_agent.py
TOOL_RESULT_MAX_TOKENS = 10_000

def truncate_middle_with_token_budget(content, *, max_tokens=10_000) -> str: ...
def cap_tool_messages(messages, *, per_result_max_tokens=10_000) -> list: ...
def _cap_tool_node_result(result) -> dict: ...
```

단위 테스트: [runtime_agent/langgraph/test_tool_result_cap.py](./application/test_tool_result_cap.py)  
(head+tail 보존, 결과별 독립 cap, 요약 헬퍼 부재, 뒤 턴 본문 보존)

#### Conversation Compaction (Codex local)

OpenAI Codex **로컬** compaction을 LangGraph/`call_model`에 맞게 이식했습니다. 대화가 모델 context window의 **약 90%**에 이르면 오래된 구간을 handoff 요약으로 접고, 최근 사용자 발화와 **현재 턴**만 자세히 남깁니다.

참고 모델: [Codex Book — Compaction](https://xjli1972.github.io/the-codex-book-public/ch08-compaction.html), [codex compact.rs](https://github.com/openai/codex/blob/main/codex-rs/core/src/compact.rs)

**기본값**

| 항목 | 상수 | 값 |
|------|------|-----|
| 트리거 | `COMPACTION_TRIGGER_FRACTION` | context window의 **90%** |
| Hard cap | `COMPACTION_HARD_FRACTION` | **95%** (초과 시 retain user 예산 축소) |
| 최근 user 유지 | `COMPACTION_RETAIN_USER_TOKENS` | **20,000** tokens (newest-first) |
| 토큰 추정 | `approx_tokens_from_text` | UTF-8 bytes / 4 (Codex `APPROX_BYTES_PER_TOKEN`) |
| 요약 목표 | `COMPACTION_SUMMARY_TARGET_CHARS` | **8,000** chars |
| 기본 window | `COMPACTION_DEFAULT_CONTEXT_WINDOW` | **200,000** |

`get_model_context_window(model_id, model_type)`가 모델별로 window를 고릅니다. 예: Claude 1M급 ID → 1,000,000, OpenAI/GPT → 272,000, Nova/Ergo → 300,000, 그 외 → 200,000.

**State 필드** (모델 입력용 메타; UI 메시지 삭제 아님)

| 필드 | 의미 |
|------|------|
| `conversation_summary` | 지금까지 접힌 구간의 handoff 요약 텍스트 |
| `conversation_summary_through` | `messages`에서 이미 요약에 포함된 선두 인덱스 (증분 요약용) |

**모델 입력 레이아웃 (compaction 후)**

1. `[conversation summary]` — Codex식 checkpoint (Progress/Decisions, Constraints, Next steps, Critical data)
2. 최근 **HumanMessage**들 — ≤20k tokens, newest-first. 오래된 assistant/tool 본문은 verbatim으로 두지 않고 요약에 흡수
3. **마지막 HumanMessage → 끝까지** (`current_turn_tail`) — 해당 턴의 `AIMessage` / `ToolMessage` 쌍을 **그대로** 유지

3번은 Codex 원본(최근 user만 유지)과 다른 **필수 적응**입니다. Bedrock/LangGraph는 미해결 `tool_calls`↔`ToolMessage` 쌍이 필요하므로, 방금 받은 `use-context` 등 현재 턴 도구 결과를 요약만으로 대체하면 API 오류나 “본문을 못 봤다” 응답이 납니다.

**동작 단계**

1. `estimate_model_input_tokens` — 가능하면 최근 `AIMessage.usage_metadata`를 앵커로 쓰고, 그 이후 메시지만 bytes/4로 가산. 없으면 summary + uncovered tail을 bytes/4로 추정.
2. `tokens <= 90% * window` — 추가 compact 없이, 이미 요약이 있으면 `summary + retained users + tail` 뷰 유지.
3. 초과 시 — `conversation_summary_through`부터 **마지막 Human 직전**까지를 `summarize_conversation_segment`로 증분 요약.
4. `_retain_recent_user_messages` — 마지막 Human 이전의 실제 사용자 발화를 newest-first로 최대 20k tokens 복원.
5. `through`를 마지막 Human 인덱스로 갱신해 다음 호출에서 같은 구간을 재요약하지 않음.
6. 요약 실패 시 — 새 summary 없이 retained users + current-turn tail만 유지 (fallback).
7. 뷰가 95% hard cap을 넘으면 retain user 예산을 줄여 재구성.

```python
# runtime_agent/langgraph/langgraph_agent.py
COMPACTION_TRIGGER_FRACTION = 0.90
COMPACTION_HARD_FRACTION = 0.95
COMPACTION_RETAIN_USER_TOKENS = 20_000

def approx_tokens_from_text(text) -> int: ...
def get_model_context_window(model_id=None, model_type=None) -> int: ...
def estimate_model_input_tokens(messages, *, prior_summary="", prior_through=0) -> int: ...
def compact_messages_for_model(messages, *, prior_summary="", prior_through=0, context_window=...) -> tuple[list, str, int]: ...
def summarize_conversation_segment(messages, *, prior_summary="", target_chars=...) -> str | None: ...
```

단위 테스트: [runtime_agent/langgraph/test_conversation_compaction.py](./application/test_conversation_compaction.py)  
(트리거 미달 no-op, current-turn tool pair 보존, 증분 요약, fallback, retain user 예산, window 분기)

**Session Storage와의 관계**

- checkpointer(SQLite)에는 **전체 대화 이력**이 남습니다. Codex처럼 `replace_compacted_history`로 UI/롤아웃을 물리 교체하지 않습니다.
- compaction·cap은 LLM 컨텍스트 관리용이며, 화면 타임라인의 tool 결과 표시와는 별개입니다(SSE는 별도 truncate).

**CloudWatch 로그 키워드**

| 로그 | 의미 |
|------|------|
| `tool result truncated (codex middle):` | Tool Result Cap (head+tail) 적용 |
| `compacted conversation (codex-local):` | 대화 요약 성공 후 모델 뷰 재구성 |
| `compaction fallback without new summary (codex-local):` | 대화 요약 실패, users+tail만 유지 |

#### 두 계층의 관계 / 업계 대비

| 보호 | 무엇을 줄이는가 | 무엇을 못 막는가 |
|------|-----------------|------------------|
| Tool Result Cap (Codex middle) | **개별** tool 결과 크기 (~10k tok) | 오래된 대화 턴 자체 |
| Conversation Compaction | 오래된 **대화** (요약 + 최근 user) | 한 턴 안의 거대 tool 결과 |

**정상 구성 = Tool Result Cap + Codex Compaction.** 둘 다 `call_model` 경로에서 순서대로 동작합니다. 도구 결과에는 LLM 요약을 쓰지 않고, 대화가 길어질 때만 compaction 요약을 씁니다.

| | Codex (참고) | local-agent (현재) |
|--|--------------|---------------------|
| 대화 압축 트리거 | window **90%** tokens | 동일 |
| 대화 압축 후 유지 | 최근 user ≤20k tok + summary | 동일 + **current-turn tail** (Bedrock용) |
| Tool 출력 | ~10k tok, **head+tail**, 요약 없음 | **동일** |
| History | compaction 시 세션 history 교체 가능 | checkpointer/UI **유지**, 모델 뷰만 압축 |
