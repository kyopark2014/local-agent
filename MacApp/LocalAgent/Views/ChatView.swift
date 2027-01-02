import SwiftUI
import UniformTypeIdentifiers
import AppKit

struct ChatView: View {
    @EnvironmentObject private var appState: AppState
    @State private var draft = ""
    @State private var isDropTargeted = false
    @State private var pasteMonitor: Any?
    @State private var optionsOpen = false

    var body: some View {
        VStack(spacing: 0) {
            taskHeader
            messageList
            inputBar
        }
        .background(CodexTheme.canvas)
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            guard !appState.isUploading else { return false }
            return handleDrop(providers)
        }
        .onAppear {
            draft = appState.draft
            installPasteMonitor()
        }
        .onChange(of: draft) { _, value in appState.draft = value }
        .onDisappear { removePasteMonitor() }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .stroke(CodexTheme.accent, lineWidth: 2)
                    .padding(12)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Clipboard paste (screenshot → attachment → agent)

    private var taskHeader: some View {
        HStack(spacing: 8) {
            if !appState.sidebarVisible {
                Button {
                    appState.sidebarVisible = true
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.ui(13))
                        .foregroundStyle(CodexTheme.textSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("사이드바 보기 (⌘B)")
            }
            Text(taskTitle)
                .font(.ui(13, .medium))
                .foregroundStyle(CodexTheme.textPrimary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 20)
        .frame(height: 44)
        .background(CodexTheme.canvas)
    }

    private var taskTitle: String {
        let title = appState.activeTask?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? "New task" : title
    }

    private var messageList: some View {
        Group {
            if appState.isLoadingMessages {
                loadingState
            } else if appState.messages.isEmpty && !appState.isStreaming {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // Not lazy: estimated row heights left long replies scrolled off-screen.
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(appState.messages) { msg in
                                MessageBubble(message: msg)
                                    .id(msg.id)
                            }
                            if appState.isStreaming {
                                StreamingBubble(
                                    text: appState.streamingText,
                                    events: appState.streamingEvents
                                )
                                .id("streaming")
                            }
                            Color.clear
                                .frame(height: 1)
                                .id("chat-bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 20)
                        .padding(.bottom, 28)
                        .chatContentColumn()
                    }
                    // 스크롤바는 창 오른쪽(채팅 영역 우측). 손잡이는 투명·두께 1/2.
                    .scrollIndicators(.hidden)
                    .thinTransparentScrollbar()
                    .modifier(ChatScrollAnchor(streaming: appState.isStreaming))
                    .background(CodexTheme.canvas)
                    .onAppear {
                        scrollToBottom(proxy)
                    }
                    // Ids, not the count: two tasks can hold the same number of messages.
                    .onChange(of: appState.messages.map(\.id)) { _, _ in
                        scrollToBottom(proxy)
                    }
                    // macOS 14 has no scroll anchor for size changes: follow by hand.
                    .onChange(of: appState.streamingText) { _, _ in
                        if !ChatScrollAnchor.pinsNatively { scrollToBottom(proxy) }
                    }
                    .onChange(of: appState.streamingEvents.count) { _, _ in
                        if !ChatScrollAnchor.pinsNatively { scrollToBottom(proxy) }
                    }
                }
                // A new scroll view per task, so no offset carries over.
                .id(appState.activeTaskId)
            }
        }
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
            Text("메시지를 불러오는 중…")
                .font(.ui(14))
                .foregroundStyle(CodexTheme.textMuted)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.canvas)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Text("무엇을 도와드릴까요?")
                .font(.ui(22, .medium))
                .foregroundStyle(CodexTheme.textPrimary)
            Text("입력창의 +에서 Skill과 MCP를, 오른쪽에서 모델을 고를 수 있습니다.")
                .font(.ui(13))
                .foregroundStyle(CodexTheme.textSecondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.canvas)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        DispatchQueue.main.async {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            proxy.scrollTo("chat-bottom", anchor: .bottom)
        }
    }

    @FocusState private var composerFocused: Bool

    private var inputBar: some View {
        // Banner↔composer gap ≈ tool↔AI mid spacing (14)
        VStack(spacing: appState.composerBanner != nil ? 14 : 0) {
            if let banner = appState.composerBanner {
                Text(banner)
                    .font(.ui(13))
                    .foregroundStyle(
                        appState.composerBannerIsError
                            ? Color(red: 0.98, green: 0.55, blue: 0.55)
                            : CodexTheme.textSecondary
                    )
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        appState.composerBannerIsError
                            ? Color(red: 0.35, green: 0.12, blue: 0.12).opacity(0.95)
                            : CodexTheme.elevated
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .chatContentColumn()
                    .onTapGesture { appState.clearComposerBanner() }
            }

            queuePanel

            // Codex-style composer: text on top, tools row (+ … send) below
            VStack(alignment: .leading, spacing: 10) {
                if !appState.pendingAttachments.isEmpty {
                    attachmentStrip
                }
                TextField(
                    appState.isStreaming
                        ? "응답 생성 중… 입력하면 대기열에 추가됩니다"
                        : "메시지를 입력하거나 이미지를 붙여넣으세요…",
                    text: $draft,
                    axis: .vertical
                )
                    .textFieldStyle(.plain)
                    .font(.ui(14))
                    .foregroundStyle(CodexTheme.textPrimary)
                    .lineLimit(1...8)
                    .padding(.horizontal, 4)
                    .padding(.top, 4)
                    .disabled(!inputEnabled)
                    .focused($composerFocused)
                    .onSubmit {
                        guard inputEnabled else { return }
                        if NSEvent.modifierFlags.contains(.shift) { return }
                        send()
                    }

                HStack(spacing: 12) {
                    Button {
                        optionsOpen = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.ui(15))
                            .foregroundStyle(CodexTheme.textSecondary)
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("사진 첨부, Load files, Skill, MCP")
                    .disabled(!inputEnabled)
                    .popover(isPresented: $optionsOpen, arrowEdge: .top) {
                        ComposerOptionsView(
                            onAttachImage: {
                                optionsOpen = false
                                pickFiles(types: [.image]) { await appState.attachImage(from: $0) }
                            },
                            onLoadFiles: {
                                optionsOpen = false
                                pickFiles(types: []) { await appState.loadFile(from: $0) }
                            }
                        )
                        .environmentObject(appState)
                    }

                    Spacer(minLength: 0)

                    if let usage = appState.contextUsage {
                        ContextUsageButton(usage: usage)
                    }
                    modelMenu

                    // While a reply runs and nothing is typed, this button stops it.
                    if let taskId = appState.activeTaskId, appState.isStreaming, !canSend {
                        Button {
                            Task { await appState.stopReply(taskId) }
                        } label: {
                            StopDisc()
                        }
                        .buttonStyle(.plain)
                        .help("응답 중지")
                    } else {
                        Button {
                            guard canSend else { return }
                            send()
                        } label: {
                            Image(systemName: "arrow.up")
                                .font(.ui(12, .bold))
                                .foregroundStyle(Color.white)
                                .frame(width: 30, height: 30)
                                .background(canSend ? CodexTheme.send : CodexTheme.textMuted.opacity(0.45))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help("Send")
                        .disabled(!canSend)
                        .allowsHitTesting(canSend)
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ClickToFocusBackground(color: CodexTheme.composer, focus: $composerFocused))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(CodexTheme.border).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 3)
            .chatContentColumn()
            .padding(.top, appState.composerBanner != nil ? 0 : 16)
            .padding(.bottom, 16)
            .background(CodexTheme.canvas)
        }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(appState.pendingAttachments) { item in
                    ZStack(alignment: .topTrailing) {
                        if let img = item.preview {
                            Image(nsImage: img)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 112, height: 112)
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else {
                            VStack(spacing: 6) {
                                Image(systemName: "doc.fill")
                                    .font(.ui(22))
                                    .foregroundStyle(CodexTheme.textSecondary)
                                Text(item.name)
                                    .font(.ui(10))
                                    .foregroundStyle(CodexTheme.textMuted)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.center)
                                    .padding(.horizontal, 6)
                            }
                            .frame(width: 112, height: 112)
                            .background(CodexTheme.elevated)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        }
                        Button {
                            appState.removeAttachment(item.id)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.ui(15))
                                .foregroundStyle(.white, .black.opacity(0.55))
                        }
                        .buttonStyle(.plain)
                        .padding(5)
                    }
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(CodexTheme.border))
                    .help(item.name)
                }
            }
            .padding(1)
        }
    }

    private var modelMenu: some View {
        Menu {
            ForEach(appState.config?.models ?? [], id: \.self) { name in
                Toggle(name, isOn: Binding(
                    get: { appState.activeTask?.modelName == name },
                    set: { _ in Task { await appState.patchActiveTask(["model_name": name]) } }
                ))
            }
        } label: {
            Text((appState.activeTask?.modelName ?? "Model")
                .replacingOccurrences(of: "Claude ", with: "")
                .replacingOccurrences(of: "OpenAI ", with: ""))
                .font(.ui(12))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(appState.activeTask == nil || appState.isStreaming)
    }

    @ViewBuilder
    private var queuePanel: some View {
        if let taskId = appState.activeTaskId,
           let queued = appState.queuedByTaskId[taskId], !queued.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(queued) { item in
                    HStack(spacing: 8) {
                        Text(item.text.isEmpty ? "첨부 \(item.files.count)개" : item.text)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        queueButton("arrow.uturn.left", help: "진행 중인 응답을 멈추고 이 메시지 보내기") {
                            Task { await appState.sendQueuedNow(item.id, in: taskId) }
                        }
                        queueButton("trash", help: "대기열에서 삭제") {
                            appState.removeQueued(item.id, from: taskId)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(CodexTheme.elevated)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                // Left over after Stop or a failed reply; nothing sends it on its own.
                if !appState.sendingTaskIds.contains(taskId) {
                    Button("대기열 보내기") {
                        Task { await appState.sendQueuedNow(queued[0].id, in: taskId) }
                    }
                }
            }
            .font(.ui(12))
            .foregroundStyle(CodexTheme.textSecondary)
            .chatContentColumn()
            .padding(.top, 8)
        }
    }

    private func queueButton(_ icon: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    /// 업로드 중에는 새 입력을 받지 않음. 응답 중 입력은 대기열로 간다.
    private var inputEnabled: Bool {
        appState.activeTask != nil
            && !appState.isUploading
            && !appState.isCreatingTask
    }

    private var canSend: Bool {
        inputEnabled
            && !appState.isLoadingMessages
            && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || !appState.pendingAttachments.isEmpty)
    }

    private func send() {
        let text = draft
        draft = ""
        Task {
            if await !appState.sendMessage(text: text), draft.isEmpty { draft = text }
        }
    }

    /// An empty type list allows any file; the server checks the extension.
    private func pickFiles(types: [UTType], handle: @escaping @MainActor (URL) async -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK else { return }
            let urls = panel.urls
            Task { @MainActor in
                for url in urls { await handle(url) }
            }
        }
    }

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp",
    ]

    private func installPasteMonitor() {
        removePasteMonitor()
        let state = appState
        pasteMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard PasteContent.isPasteShortcut(event), !state.isUploading,
                  let content = PasteContent.read(.general) else { return event }
            Task { @MainActor in
                switch content {
                case .image(let image):
                    await state.attachPastedImage(image)
                case .imageFiles(let urls):
                    for url in urls { await state.attachImage(from: url) }
                }
            }
            return nil // consume Cmd+V when it attached something
        }
    }

    private func removePasteMonitor() {
        if let pasteMonitor {
            NSEvent.removeMonitor(pasteMonitor)
            self.pasteMonitor = nil
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var handled = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier)
                && !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadObject(ofClass: NSImage.self) { object, _ in
                    guard let image = object as? NSImage else { return }
                    Task { @MainActor in
                        await appState.attachPastedImage(image)
                    }
                }
                continue
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                handled = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    guard let data = item as? Data,
                          let url = URL(dataRepresentation: data, relativeTo: nil) else { return }
                    let ext = url.pathExtension.lowercased()
                    Task { @MainActor in
                        if Self.imageExtensions.contains(ext) {
                            await appState.attachImage(from: url)
                        } else {
                            await appState.uploadToRag(from: url)
                        }
                    }
                }
            }
        }
        return handled
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    @State private var isHovering = false

    var body: some View {
        if message.role == "user" {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    ForEach(message.images, id: \.self) { MessageImage(source: $0) }
                    Text(message.content)
                        .font(.ui(14))
                        .lineSpacing(4)
                        .foregroundStyle(CodexTheme.textPrimary)
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(CodexTheme.elevated)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .contextMenu {
                            Button("Copy") {
                                MarkdownAttributedString.copyToPasteboard(message.content)
                            }
                        }
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                AssistantTimelineView(
                    content: message.content,
                    events: message.toolEvents,
                    liveText: "",
                    live: false
                )
                ForEach(message.images, id: \.self) { MessageImage(source: $0) }
                FileCards(text: message.content)
                if !message.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    MessageActions(
                        text: message.content,
                        createdAt: message.createdAt,
                        visible: isHovering
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
        }
    }
}

/// Copy button and send time under a reply; shown while the pointer is over it.
private struct MessageActions: View {
    let text: String
    let createdAt: String
    let visible: Bool
    @State private var copied = false

    var body: some View {
        HStack(spacing: 10) {
            MessageCopyButton(text: text, copied: $copied)
            if let time = Self.timeLabel(createdAt) {
                Text(time)
                    .font(.ui(12))
                    .foregroundStyle(CodexTheme.textMuted)
            }
        }
        // Opacity rather than removal, so the layout does not jump on hover.
        .opacity(visible || copied ? 1 : 0)
        .allowsHitTesting(visible || copied)
    }

    /// "3:05 PM" today, otherwise prefixed with the date.
    private static func timeLabel(_ value: String) -> String? {
        let parser = ISO8601DateFormatter()
        var date = parser.date(from: value)
        if date == nil {
            parser.formatOptions.insert(.withFractionalSeconds)
            date = parser.date(from: value)
        }
        guard let date else { return nil }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        let time = formatter.string(from: date)

        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return time }
        formatter.locale = Locale(identifier: "ko_KR")
        let sameYear = calendar.isDate(date, equalTo: Date(), toGranularity: .year)
        formatter.dateFormat = sameYear ? "M월 d일" : "yyyy년 M월 d일"
        return "\(formatter.string(from: date)) \(time)"
    }
}

/// agent-skills `.chat-send-btn.is-waiting`: stop disc with a spinning progress ring.
struct StopDisc: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 2)
            .fill(Color.white)
            .frame(width: 10, height: 10)
            .frame(width: 30, height: 30)
            .background(CodexTheme.send)
            .clipShape(Circle())
            .overlay {
                // Driven by the clock, so view updates during streaming cannot stall it.
                TimelineView(.animation) { context in
                    let turn = context.date.timeIntervalSinceReferenceDate / 0.9
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                stops: [
                                    .init(color: CodexTheme.send.opacity(0), location: 60 / 360),
                                    .init(color: CodexTheme.send, location: 140 / 360),
                                    .init(color: CodexTheme.send, location: 220 / 360),
                                    .init(color: CodexTheme.send.opacity(0), location: 300 / 360),
                                ],
                                center: .center
                            ),
                            lineWidth: 2.5
                        )
                        .rotationEffect(.degrees(turn.truncatingRemainder(dividingBy: 1) * 360))
                }
                .padding(-3)
                .allowsHitTesting(false)
            }
    }
}

/// Inline preview for an attached or generated image; click to open.
struct MessageImage: View {
    let source: String

    private var url: URL? {
        source.hasPrefix("http") ? URL(string: source) : URL(fileURLWithPath: source)
    }

    var body: some View {
        if let url {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                if url.isFileURL, let image = NSImage(contentsOf: url) {
                    preview(Image(nsImage: image))
                } else if url.isFileURL {
                    fileName(url)
                } else {
                    AsyncImage(url: url) { phase in
                        if let image = phase.image {
                            preview(image)
                        } else {
                            fileName(url)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            .help(url.lastPathComponent)
        }
    }

    private func preview(_ image: Image) -> some View {
        image
            .resizable()
            .scaledToFit()
            .frame(maxWidth: 320, maxHeight: 240)
            .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private static func isImage(_ url: URL) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp"].contains(url.pathExtension.lowercased())
    }

    private func fileName(_ url: URL) -> some View {
        Label(url.lastPathComponent, systemImage: Self.isImage(url) ? "photo" : "doc")
            .font(.ui(12))
            .foregroundStyle(CodexTheme.textMuted)
    }
}

struct StreamingBubble: View {
    let text: String
    let events: [ToolEvent]

    var body: some View {
        if events.allSatisfy({ $0.type == "context" }) && text.isEmpty {
            ThinkingIndicator()
        } else {
            AssistantTimelineView(content: text, events: events, liveText: text, live: true)
        }
    }
}

/// Renders assistant output in chronological timeline order: text → tool → tool_result → …
struct AssistantTimelineView: View {
    let content: String
    let events: [ToolEvent]
    /// In-progress token buffer (streaming only). Shown after flushed timeline events.
    let liveText: String
    var live: Bool = false

    private var timeline: [ToolEvent] {
        filterSupersededTextEvents(events, content: content)
            .filter { $0.type != "context" }
    }

    private var hasTimelineText: Bool {
        timeline.contains { $0.type == "text" }
    }

    private var chunks: [TimelineChunk] {
        var out: [TimelineChunk] = []
        var group: [ToolEvent] = []
        func flush() {
            guard !group.isEmpty else { return }
            out.append(.tools(group))
            group = []
        }
        for event in timeline {
            if event.type == "text" {
                flush()
                if let data = event.data, !data.isEmpty {
                    out.append(.text(data))
                }
            } else {
                group.append(event)
            }
        }
        flush()
        return out
    }

    /// Live buffer with already-flushed text prefixes removed (keeps AI text above tools).
    private var displayLiveText: String? {
        var live = liveText
        for event in timeline where event.type == "text" {
            guard let data = event.data, !data.isEmpty else { continue }
            if live.hasPrefix(data) {
                live = String(live.dropFirst(data.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if normalizeText(live) == normalizeText(data) {
                return nil
            }
        }
        let trimmed = live.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var showTrailingContent: Bool {
        guard liveText.isEmpty else { return false }
        let normalized = normalizeText(content)
        guard !normalized.isEmpty else { return false }
        let covered = timeline.contains {
            $0.type == "text" && normalizeText($0.data ?? "") == normalized
        }
        return !covered
    }

    private var timelineHasTools: Bool {
        timeline.contains { $0.type == "tool" || $0.type == "tool_result" || $0.type == "info" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if hasTimelineText || timelineHasTools {
                ForEach(Array(chunks.enumerated()), id: \.offset) { index, chunk in
                    switch chunk {
                    case .text(let data):
                        MarkdownText(content: data)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, index > 0 ? 4 : 0)
                            .padding(.bottom, 6)
                    case .tools(let group):
                        ToolTimelineView(events: group, live: live)
                        ForEach(group.filter { $0.mcpApp != nil }) { event in
                            if let app = event.mcpApp {
                                McpAppView(app: app, heightKey: event.id)
                                    .id("\(event.id)-\(CodexTheme.appearance.rawValue)")
                            }
                        }
                    }
                }
            } else {
                let tools = events.filter { $0.type == "tool" || $0.type == "tool_result" || $0.type == "info" }
                if !tools.isEmpty {
                    ToolTimelineView(events: tools, live: live)
                }
            }

            if let liveText = displayLiveText {
                MarkdownText(content: liveText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, timelineHasTools ? 14 : 8)
                    .padding(.bottom, 4)
            } else if showTrailingContent {
                MarkdownText(content: content)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, timelineHasTools ? 14 : 8)
                    .padding(.bottom, 4)
            }
        }
    }
}

private enum TimelineChunk {
    case text(String)
    case tools([ToolEvent])
}

private func normalizeText(_ value: String) -> String {
    value
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
}

private func isStreamingPrefixOfFinal(_ partial: String, _ finalText: String) -> Bool {
    if partial.isEmpty || finalText.isEmpty { return false }
    if finalText.hasPrefix(partial) || partial.hasPrefix(finalText) { return true }
    let headLen = min(partial.count, finalText.count, 80)
    return partial.prefix(headLen) == finalText.prefix(headLen)
}

private func filterSupersededTextEvents(_ events: [ToolEvent], content: String) -> [ToolEvent] {
    let normalizedContent = normalizeText(content)
    let textIndexes = events.indices.filter { events[$0].type == "text" }
    var hidden = Set<Int>()

    for (i, index) in textIndexes.enumerated() {
        let text = normalizeText(events[index].data ?? "")
        for laterIndex in textIndexes.dropFirst(i + 1) {
            let later = normalizeText(events[laterIndex].data ?? "")
            if isStreamingPrefixOfFinal(text, later) && text.count < later.count {
                hidden.insert(index)
                break
            }
        }
        if !hidden.contains(index),
           !normalizedContent.isEmpty,
           isStreamingPrefixOfFinal(text, normalizedContent),
           text.count < normalizedContent.count {
            hidden.insert(index)
        }
    }

    return events.enumerated().compactMap { offset, event in
        hidden.contains(offset) ? nil : event
    }
}

struct ThinkingIndicator: View {
    @State private var dotCount = 0

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text("Thinking")
            Text(String(repeating: ".", count: dotCount))
                .frame(width: 18, alignment: .leading)
        }
        .font(.ui(13, .medium))
        .foregroundStyle(CodexTheme.textSecondary)
        .opacity(0.55 + Double(dotCount) * 0.12)
        .animation(.easeInOut(duration: 0.28), value: dotCount)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(380))
                dotCount = (dotCount + 1) % 4
            }
        }
    }
}
