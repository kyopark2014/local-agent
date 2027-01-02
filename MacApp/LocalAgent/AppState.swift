import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class AppState: ObservableObject {
    @Published var serverStatus: ServerStatus = .offline
    @Published var userId: String = UserDefaults.standard.string(forKey: "userId") ?? ""
    @Published var needsOnboarding: Bool = false
    /// True until the first bootstrap ends (server start, session, tasks, messages).
    @Published private(set) var isLoading = true
    @Published var config: AppConfig?
    @Published var tasks: [AgentTask] = []
    @Published var activeTaskId: String?
    @Published var messages: [ChatMessage] = []
    private var saveChain: Task<Void, Never>?
    private var pendingSaves = 0
    /// Task whose history is being fetched after it was selected.
    @Published private var loadingTaskId: String?
    var isLoadingMessages: Bool { loadingTaskId != nil && loadingTaskId == activeTaskId }
    /// taskId → in-flight stream (agent-skills `streamsByTaskId`와 동일)
    @Published private var streamsByTaskId: [String: TaskStreamState] = [:]
    @Published var errorMessage: String?
    @Published var pendingAttachments: [AttachedImage] = []
    /// Set in Settings; applied to whichever task the next message goes to.
    @Published var guardrailEnabled = UserDefaults.standard.bool(forKey: "guardrailEnabled") {
        didSet { UserDefaults.standard.set(guardrailEnabled, forKey: "guardrailEnabled") }
    }
    @Published var memoryEnabled = UserDefaults.standard.bool(forKey: "memoryEnabled") {
        didSet { UserDefaults.standard.set(memoryEnabled, forKey: "memoryEnabled") }
    }
    @Published var isUploading: Bool = false
    struct QueuedMessage: Identifiable, Hashable {
        let id = UUID()
        let text: String
        let files: [String]
    }
    /// Messages typed while a reply is running, per task, in send order.
    @Published private(set) var queuedByTaskId: [String: [QueuedMessage]] = [:]
    /// Tasks with a send in progress; covers the gap between queued messages.
    @Published private(set) var sendingTaskIds: Set<String> = []
    /// Stopped by the user: the queue waits instead of sending on its own.
    private var pausedTaskIds: Set<String> = []
    /// Shown above the chat composer (agent-skills chat-upload-error / status)
    @Published var composerBanner: String?
    @Published var composerBannerIsError: Bool = false
    /// Text size factor (⌘+/⌘−). Persisted.
    @Published var textScale: Double = UserDefaults.standard.object(forKey: "textScale") as? Double ?? 1.0 {
        didSet {
            UserDefaults.standard.set(textScale, forKey: "textScale")
            CodexTheme.textScale = textScale
        }
    }
    @Published var sidebarVisible: Bool = UserDefaults.standard.object(forKey: "sidebarVisible") as? Bool ?? true {
        didSet { UserDefaults.standard.set(sidebarVisible, forKey: "sidebarVisible") }
    }
    @Published var sidebarWidth: Double = UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? 260 {
        didSet { UserDefaults.standard.set(sidebarWidth, forKey: "sidebarWidth") }
    }
    /// Unsent composer text. Not published; it only has to survive a view rebuild.
    var draft = ""
    /// Light/Dark appearance. Default Light, matching the browser setting.
    @Published var appearance: AppAppearance = .stored {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            CodexTheme.appearance = appearance
        }
    }

    init() {
        CodexTheme.appearance = appearance
        CodexTheme.textScale = textScale
        // Observed here so the server also stops when quitting with no window open.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdown() }
        }
    }

    struct TaskStreamState {
        var text: String = ""
        var events: [ToolEvent] = []
    }

    /// 현재 선택된 task의 스트리밍 여부 (다른 task 스트림은 무시)
    var isStreaming: Bool {
        guard let id = activeTaskId else { return false }
        return streamsByTaskId[id] != nil
    }

    var streamingText: String {
        guard let id = activeTaskId else { return "" }
        return streamsByTaskId[id]?.text ?? ""
    }

    var streamingEvents: [ToolEvent] {
        guard let id = activeTaskId else { return [] }
        return streamsByTaskId[id]?.events ?? []
    }

    let processManager = PythonProcessManager()
    private let api = APIClient.shared
    private let minScale = 0.8
    private let maxScale = 1.6
    private let scaleStep = 0.1

    private func isStreaming(_ taskId: String) -> Bool {
        streamsByTaskId[taskId] != nil
    }

    private func patchStream(_ taskId: String, _ update: (inout TaskStreamState) -> Void) {
        var state = streamsByTaskId[taskId] ?? TaskStreamState()
        update(&state)
        streamsByTaskId[taskId] = state
    }

    private func clearStream(_ taskId: String) {
        pendingTokens[taskId] = nil
        streamsByTaskId.removeValue(forKey: taskId)
    }
    func zoomIn() {
        setScale(textScale + scaleStep)
    }

    func zoomOut() {
        setScale(textScale - scaleStep)
    }

    func resetZoom() {
        setScale(1.0)
    }

    private func setScale(_ value: Double) {
        let clamped = min(maxScale, max(minScale, (value * 10).rounded() / 10))
        textScale = clamped
    }

    /// "New task" screen: settings only. The task is saved when the first message is sent.
    @Published private(set) var draftTask: AgentTask?
    @Published private(set) var isCreatingTask = false

    var activeTask: AgentTask? {
        tasks.first { $0.id == activeTaskId } ?? (activeTaskId == nil ? draftTask : nil)
    }

    struct AttachedImage: Identifiable, Hashable {
        let id = UUID()
        let url: String
        let name: String
        let preview: NSImage?
        var isImage: Bool {
            let ext = (name as NSString).pathExtension.lowercased()
            return ["png", "jpg", "jpeg", "gif", "webp"].contains(ext)
        }
    }

    func bootstrap() async {
        defer { isLoading = false }
        errorMessage = nil
        await processManager.ensureServerRunning()
        serverStatus = processManager.status

        guard case .ready = serverStatus else {
            errorMessage = processManager.status.label
            return
        }

        if userId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            needsOnboarding = true
            return
        }

        do {
            _ = try await api.setSession(userId: userId)
            config = try await api.getConfig()
            await refreshTasks()
            // First run with the global switches: keep what the latest task used.
            if UserDefaults.standard.object(forKey: "guardrailEnabled") == nil, let latest = tasks.first {
                guardrailEnabled = latest.guardrailEnabled
                memoryEnabled = latest.memoryEnabled
            }
            if activeTaskId == nil && draftTask == nil {
                activeTaskId = tasks.first?.id
                if activeTaskId == nil { newTask() }
            }
            if let id = activeTaskId {
                await loadMessages(for: id)
            }
            needsOnboarding = false
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func completeOnboarding(userId: String) async {
        let trimmed = userId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        self.userId = trimmed
        UserDefaults.standard.set(trimmed, forKey: "userId")
        needsOnboarding = false
        isLoading = true
        await bootstrap()
    }

    func logOff() {
        userId = ""
        UserDefaults.standard.removeObject(forKey: "userId")
        needsOnboarding = true
        config = nil
        tasks = []
        activeTaskId = nil
        draftTask = nil
        messages = []
        streamsByTaskId = [:]
        queuedByTaskId = [:]
        pendingAttachments = []
        errorMessage = nil
        api.clearCookies()
    }

    func refreshTasks() async {
        do {
            tasks = try await api.listTasks().sorted { lhs, rhs in
                if lhs.pinned != rhs.pinned { return lhs.pinned && !rhs.pinned }
                return lhs.updatedAt > rhs.updatedAt
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectTask(_ id: String) async {
        // Reselecting the task on screen refreshes it in place.
        let switching = id != activeTaskId || messages.isEmpty
        activeTaskId = id
        draftTask = nil
        if switching {
            messages = []
            loadingTaskId = id
            // Let the spinner reach the screen before a long history is laid out.
            try? await Task.sleep(for: .milliseconds(50))
        }
        // 다른 task 스트림은 유지 — UI는 activeTaskId 기준 스트림만 표시
        await loadMessages(for: id)
        if loadingTaskId == id { loadingTaskId = nil }
    }

    func loadMessages(for taskId: String) async {
        do {
            let rows = try await api.getMessages(taskId)
            // A slow load must not overwrite the screen the user moved to.
            if activeTaskId == taskId { messages = rows }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func newTask() {
        guard let config else { return }
        // New task는 마지막으로 선택한 Skill/MCP로 시작하고, Model은 현재 task를 상속
        let source = activeTask
        draftTask = AgentTask(
            id: "",
            userId: userId,
            title: "New task",
            runtimeSessionId: "",
            modelName: source?.modelName ?? config.defaultModel,
            skills: config.defaultSkills,
            mcpServers: config.defaultMcpServers,
            guardrailEnabled: source?.guardrailEnabled ?? false,
            memoryEnabled: source?.memoryEnabled ?? false,
            pinned: false,
            createdAt: "",
            updatedAt: ""
        )
        activeTaskId = nil
        messages = []
    }

    /// Saves the draft as a real task. Returns nil on failure.
    private func createTaskFromDraft() async -> String? {
        guard let draft = draftTask, !isCreatingTask else { return nil }
        isCreatingTask = true
        defer { isCreatingTask = false }
        do {
            let task = try await api.createTask(
                title: "New task",
                modelName: draft.modelName,
                skills: draft.skills,
                mcpServers: draft.mcpServers,
                guardrailEnabled: guardrailEnabled,
                memoryEnabled: memoryEnabled
            )
            tasks.insert(task, at: tasks.firstIndex { !$0.pinned } ?? tasks.endIndex)
            // Stay put if the user opened another task while this one was being created.
            if activeTaskId == nil {
                activeTaskId = task.id
                draftTask = nil
            }
            return task.id
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func deleteTask(_ id: String) async {
        do {
            try await api.deleteTask(id)
            tasks.removeAll { $0.id == id }
            queuedByTaskId[id] = nil
            clearStream(id)
            if activeTaskId == id {
                if let next = tasks.first?.id {
                    await selectTask(next)
                } else {
                    activeTaskId = nil
                    newTask()
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func renameTask(_ id: String, title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await api.patchTask(id, fields: ["title": trimmed])
            if let idx = tasks.firstIndex(where: { $0.id == id }) {
                tasks[idx] = updated
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func togglePinTask(_ id: String) async {
        guard let task = tasks.first(where: { $0.id == id }) else { return }
        do {
            let updated = try await api.patchTask(id, fields: ["pinned": !task.pinned])
            if let idx = tasks.firstIndex(where: { $0.id == id }) {
                tasks[idx] = updated
            }
            await refreshTasks()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Shows the change at once and saves it after any earlier change, so a
    /// slow request cannot overwrite a newer selection.
    func patchActiveTask(_ fields: [String: Any]) async {
        let id = activeTaskId
        rememberConfigDefaults(from: fields)
        if id == nil, var draft = draftTask {
            apply(fields, to: &draft)
            draftTask = draft
        } else if let index = tasks.firstIndex(where: { $0.id == id }) {
            apply(fields, to: &tasks[index])
        }

        let previous = saveChain
        pendingSaves += 1
        let save = Task {
            await previous?.value
            await self.save(fields, taskId: id)
            self.pendingSaves -= 1
        }
        saveChain = save
        await save.value
    }

    private func apply(_ fields: [String: Any], to task: inout AgentTask) {
        task.modelName = fields["model_name"] as? String ?? task.modelName
        task.skills = fields["skills"] as? [String] ?? task.skills
        task.mcpServers = fields["mcp_servers"] as? [String] ?? task.mcpServers
        task.guardrailEnabled = fields["guardrail_enabled"] as? Bool ?? task.guardrailEnabled
        task.memoryEnabled = fields["memory_enabled"] as? Bool ?? task.memoryEnabled
    }

    /// The last selection, used by the next New task.
    private func rememberConfigDefaults(from fields: [String: Any]) {
        guard var cfg = config else { return }
        cfg.defaultSkills = fields["skills"] as? [String] ?? cfg.defaultSkills
        cfg.defaultMcpServers = fields["mcp_servers"] as? [String] ?? cfg.defaultMcpServers
        cfg.defaultModel = fields["model_name"] as? String ?? cfg.defaultModel
        config = cfg
    }

    private func save(_ fields: [String: Any], taskId: String?) async {
        var defaults: [String: Any] = [:]
        if let skills = fields["skills"] { defaults["default_skills"] = skills }
        if let mcp = fields["mcp_servers"] { defaults["default_mcp_servers"] = mcp }
        if let model = fields["model_name"] { defaults["default_model"] = model }
        do {
            if let taskId {
                let updated = try await api.patchTask(taskId, fields: fields)
                // With newer changes still queued, this reply is already out of date.
                if pendingSaves == 1, let index = tasks.firstIndex(where: { $0.id == taskId }) {
                    tasks[index] = updated
                }
            }
            if !defaults.isEmpty { try await api.patchDefaults(defaults) }
        } catch {
            errorMessage = "설정을 저장하지 못했습니다: \(error.localizedDescription)"
            await refreshTasks()
        }
    }

    /// Returns false when nothing was sent, so the composer can keep the text.
    /// While a reply is running the message waits in the task's queue.
    @discardableResult
    func sendMessage(text: String) async -> Bool {
        let files = pendingAttachments.map(\.url)
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty || !files.isEmpty else { return false }
        await saveChain?.value
        var target = activeTaskId
        if target == nil { target = await createTaskFromDraft() }
        guard let taskId = target else { return false }

        queuedByTaskId[taskId, default: []].append(QueuedMessage(text: prompt, files: files))
        // A new message after Stop resumes the queue.
        pausedTaskIds.remove(taskId)
        pendingAttachments = []
        await drainQueue(taskId)
        return true
    }

    /// Sends queued messages one by one. A failure keeps the rest in the queue.
    func drainQueue(_ taskId: String) async {
        guard !sendingTaskIds.contains(taskId) else { return }
        sendingTaskIds.insert(taskId)
        defer { sendingTaskIds.remove(taskId) }

        while !pausedTaskIds.contains(taskId), let next = queuedByTaskId[taskId]?.first {
            queuedByTaskId[taskId]?.removeFirst()
            guard await dispatch(next, to: taskId) else { break }
            // Reload before the next send, so a late reload cannot drop its bubble.
            if queuedByTaskId[taskId]?.isEmpty == false, activeTaskId == taskId {
                await loadMessages(for: taskId)
            }
        }
    }

    /// Stops the running reply. Queued messages stay until the user sends them.
    func stopReply(_ taskId: String) async {
        pausedTaskIds.insert(taskId)
        await cancel(taskId)
    }

    /// Stops the running reply and sends this queued message next.
    func sendQueuedNow(_ id: UUID, in taskId: String) async {
        guard var queue = queuedByTaskId[taskId],
              let index = queue.firstIndex(where: { $0.id == id }) else { return }
        queue.insert(queue.remove(at: index), at: 0)
        queuedByTaskId[taskId] = queue
        pausedTaskIds.remove(taskId)
        if sendingTaskIds.contains(taskId) {
            await cancel(taskId)
        } else {
            await drainQueue(taskId)
        }
    }

    private func cancel(_ taskId: String) async {
        do {
            try await api.cancelTask(taskId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func removeQueued(_ id: UUID, from taskId: String) {
        queuedByTaskId[taskId]?.removeAll { $0.id == id }
    }

    /// Returns false when the reply failed.
    private func dispatch(_ item: QueuedMessage, to taskId: String) async -> Bool {
        let (prompt, files) = (item.text, item.files)
        if let task = tasks.first(where: { $0.id == taskId }),
           task.guardrailEnabled != guardrailEnabled || task.memoryEnabled != memoryEnabled {
            do {
                let updated = try await api.patchTask(taskId, fields: [
                    "guardrail_enabled": guardrailEnabled,
                    "memory_enabled": memoryEnabled,
                ])
                if let idx = tasks.firstIndex(where: { $0.id == taskId }) { tasks[idx] = updated }
            } catch {
                errorMessage = error.localizedDescription
                queuedByTaskId[taskId, default: []].insert(item, at: 0)
                return false
            }
        }

        let display = prompt.isEmpty ? "첨부한 파일을 분석해주세요." : prompt
        let optimistic = ChatMessage(
            id: "pending-\(UUID().uuidString)",
            taskId: taskId,
            role: "user",
            content: display,
            images: files,
            toolEvents: [],
            createdAt: ISO8601DateFormatter().string(from: Date())
        )
        if activeTaskId == taskId { messages.append(optimistic) }
        if let idx = tasks.firstIndex(where: { $0.id == taskId }), tasks[idx].title == "New task" {
            tasks[idx].title = String(display.prefix(50))
        }
        streamsByTaskId[taskId] = TaskStreamState()

        var sawTerminalEvent = false
        var failed = false
        do {
            try await api.streamChat(taskId: taskId, prompt: prompt, files: files) { [weak self] event in
                guard let self else { return }
                if event.type == "done" || event.type == "error" {
                    sawTerminalEvent = true
                }
                if event.type == "error" { failed = true }
                self.handleStreamEvent(taskId: taskId, event: event)
            }
            // Stream closed without done/error: unlock the composer and reload persisted messages.
            if !sawTerminalEvent, isStreaming(taskId) {
                clearStream(taskId)
                if activeTaskId == taskId {
                    await loadMessages(for: taskId)
                }
                await refreshTasks()
                failed = true
            }
        } catch {
            errorMessage = error.localizedDescription
            clearStream(taskId)
            failed = true
        }
        return !failed
    }

    /// Latest reply text not yet drawn. Each token carries the whole segment so far,
    /// so redrawing at intervals loses nothing.
    private var pendingTokens: [String: String] = [:]
    private let tokenInterval = Duration.milliseconds(80)

    private func queueToken(_ data: String, for taskId: String) {
        if let pending = pendingTokens[taskId] {
            // A new segment started: keep the finished one.
            if isSegmentReset(previous: pending, next: data) { applyPendingToken(taskId) }
        }
        let scheduled = pendingTokens[taskId] != nil
        pendingTokens[taskId] = data
        guard !scheduled else { return }
        Task {
            try? await Task.sleep(for: tokenInterval)
            applyPendingToken(taskId)
        }
    }

    private func applyPendingToken(_ taskId: String) {
        guard let data = pendingTokens.removeValue(forKey: taskId) else { return }
        patchStream(taskId) { state in
            if isSegmentReset(previous: state.text, next: data) {
                flushTextSegment(taskId: taskId, state: &state)
            }
            state.text = data
        }
    }

    private func handleStreamEvent(taskId: String, event: StreamEvent) {
        // Keep event order: draw the waiting text before anything else.
        if event.type != "token" { applyPendingToken(taskId) }
        switch event.type {
        case "token":
            if let data = event.data {
                queueToken(data, for: taskId)
            }
        case "text":
            if let data = event.data {
                patchStream(taskId) { state in
                    appendTextSegment(data, to: &state)
                    state.text = ""
                }
            }
        case "tool":
            patchStream(taskId) { state in
                flushTextSegment(taskId: taskId, state: &state)
                upsertTool(
                    ToolEvent(
                        type: "tool",
                        tool: event.tool,
                        input: event.input,
                        toolUseId: event.toolUseId,
                        data: nil,
                        mcpServer: event.mcpServer,
                        skillName: event.skillName,
                        receivedAt: event.receivedAt ?? Date().timeIntervalSince1970 * 1000
                    ),
                    into: &state
                )
            }
        case "tool_result":
            patchStream(taskId) { state in
                upsertTool(
                    ToolEvent(
                        type: "tool_result",
                        tool: event.tool,
                        input: nil,
                        toolUseId: event.toolUseId,
                        data: event.data,
                        mcpServer: event.mcpServer,
                        skillName: event.skillName,
                        receivedAt: event.receivedAt ?? Date().timeIntervalSince1970 * 1000,
                        mcpApp: event.mcpApp
                    ),
                    into: &state
                )
            }
        case "info":
            if let data = event.data {
                if data.hasPrefix("Tool:") || data.hasPrefix("Tool Result:") { break }
                patchStream(taskId) { state in
                    state.events.append(
                        ToolEvent(
                            type: "info",
                            tool: nil,
                            input: nil,
                            toolUseId: "info-\(state.events.count)",
                            data: data
                        )
                    )
                }
            }
        case "context":
            if let data = event.data {
                patchStream(taskId) { state in
                    state.events.removeAll { $0.type == "context" }
                    state.events.append(ToolEvent(type: "context", data: data))
                }
            }
        case "done":
            let stream = streamsByTaskId[taskId]
            let flushedEvents: [ToolEvent] = {
                var state = stream ?? TaskStreamState()
                flushTextSegment(taskId: taskId, state: &state)
                return state.events
            }()
            let content = event.content ?? stream?.text ?? ""
            let toolEvents = event.toolEvents ?? flushedEvents

            clearStream(taskId)

            // 지금 보고 있는 task일 때만 메시지 목록에 반영 (web activeTaskIdRef 가드와 동일)
            if activeTaskId == taskId {
                let final = ChatMessage(
                    id: UUID().uuidString,
                    taskId: taskId,
                    role: "assistant",
                    content: content,
                    images: event.images ?? [],
                    toolEvents: toolEvents,
                    createdAt: ISO8601DateFormatter().string(from: Date())
                )
                messages.append(final)
                Task { await loadMessages(for: taskId) }
            }
            Task { await refreshTasks() }
        case "error":
            errorMessage = event.data ?? "Unknown error"
            clearStream(taskId)
        default:
            break
        }
    }

    /// Persist completed assistant text before the next tool event (timeline order).
    private func flushTextSegment(taskId: String, state: inout TaskStreamState) {
        let trimmed = state.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        appendTextSegment(trimmed, to: &state)
        state.text = ""
    }

    private func appendTextSegment(_ text: String, to state: inout TaskStreamState) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let last = state.events.last(where: { $0.type != "context" }), last.type == "text", last.data == trimmed {
            return
        }
        state.events.append(
            ToolEvent(
                type: "text",
                tool: nil,
                input: nil,
                toolUseId: "text-\(state.events.count)-\(trimmed.hashValue)",
                data: trimmed
            )
        )
    }

    private func isSegmentReset(previous: String, next: String) -> Bool {
        let prev = previous.trimmingCharacters(in: .whitespacesAndNewlines)
        if prev.isEmpty { return false }
        if next.isEmpty { return true }
        return !next.hasPrefix(previous)
    }

    private func upsertTool(_ event: ToolEvent, into state: inout TaskStreamState) {
        if let id = event.toolUseId,
           let idx = state.events.firstIndex(where: { $0.type == event.type && $0.toolUseId == id }) {
            var merged = event
            if merged.receivedAt == nil {
                merged.receivedAt = state.events[idx].receivedAt
            } else if let existing = state.events[idx].receivedAt {
                merged.receivedAt = existing
            }
            state.events[idx] = merged
            return
        }
        // Match by name only for a call without an id of its own; calls with
        // different ids are separate, even for the same tool.
        let hasCallId = { (e: ToolEvent) in !(e.toolUseId ?? "").isEmpty && e.toolUseId != e.tool }
        if event.type == "tool", let name = event.tool,
           let idx = state.events.lastIndex(where: { $0.type == "tool" && $0.tool == name }),
           !(hasCallId(event) && hasCallId(state.events[idx])) {
            var merged = event
            if let existing = state.events[idx].receivedAt {
                merged.receivedAt = existing
            }
            state.events[idx] = merged
            return
        }
        state.events.append(event)
    }

    func attachImage(from url: URL) async {
        isUploading = true
        composerBanner = "업로드 중..."
        composerBannerIsError = false
        defer { isUploading = false }
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = try await api.uploadImage(fileURL: url)
            let ext = url.pathExtension.lowercased()
            let preview = ["png", "jpg", "jpeg", "gif", "webp"].contains(ext)
                ? NSImage(contentsOf: url)
                : nil
            pendingAttachments.append(AttachedImage(url: result.url, name: result.fileName, preview: preview))
            clearComposerBanner()
        } catch {
            showComposerBanner(friendlyAPIError(error), isError: true)
        }
    }

    /// Paste screenshot / clipboard image → local file (`/api/files/upload`) → chat attachment.
    func attachPastedImage(_ image: NSImage) async {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let pngData = rep.representation(using: .png, properties: [:]) else {
            showComposerBanner("클립보드 이미지를 읽을 수 없습니다.", isError: true)
            return
        }
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("pasted_screenshot.png")
        do {
            try pngData.write(to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            isUploading = true
            composerBanner = "업로드 중..."
            composerBannerIsError = false
            defer { isUploading = false }
            let result = try await api.uploadImage(fileURL: tmp)
            pendingAttachments.append(
                AttachedImage(url: result.url, name: result.fileName, preview: image)
            )
            clearComposerBanner()
        } catch {
            showComposerBanner(friendlyAPIError(error), isError: true)
        }
    }

    /// "Load files": hand the agent an absolute path instead of indexing the file.
    func loadFile(from url: URL) async {
        isUploading = true
        composerBanner = "업로드 중..."
        composerBannerIsError = false
        defer { isUploading = false }
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = try await api.loadFile(fileURL: url)
            pendingAttachments.removeAll { $0.url == result.workspacePath }
            pendingAttachments.append(AttachedImage(
                url: result.workspacePath, name: result.fileName, preview: NSImage(contentsOf: url)
            ))
            clearComposerBanner()
        } catch {
            showComposerBanner(friendlyAPIError(error), isError: true)
        }
    }

    /// Upload document to S3 and start Knowledge Base ingestion (agent-skills parity).
    func uploadToRag(from url: URL) async {
        isUploading = true
        composerBanner = "업로드 중..."
        composerBannerIsError = false
        defer { isUploading = false }
        do {
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let result = try await api.uploadToRag(fileURL: url)
            // Prefer API message (agentic-work parity); fall back to fileName if empty
            let message: String = {
                let trimmed = result.message.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
                let name = result.fileName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty {
                    return "\"\(name)\"가 S3에 업로드 되었고 Knowledge Base와 동기화를 시작합니다."
                }
                return "파일이 S3에 업로드 되었고 Knowledge Base와 동기화를 시작합니다."
            }()
            showComposerBanner(message, isError: false)
        } catch {
            showComposerBanner(friendlyAPIError(error), isError: true)
        }
    }

    private var composerBannerTask: Task<Void, Never>?

    func clearComposerBanner() {
        composerBannerTask?.cancel()
        composerBannerTask = nil
        composerBanner = nil
        composerBannerIsError = false
    }

    func showComposerBanner(_ text: String, isError: Bool) {
        composerBannerTask?.cancel()
        composerBanner = localizeComposerMessage(text)
        composerBannerIsError = isError
        // agentic-work: 에러 배너는 5초 후 자동 숨김 (성공도 동일)
        composerBannerTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            guard !Task.isCancelled else { return }
            if composerBanner != nil {
                composerBanner = nil
                composerBannerIsError = false
            }
        }
    }

    private func friendlyAPIError(_ error: Error) -> String {
        if case APIError.http(_, let body) = error {
            if let data = body.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let detail = obj["detail"] as? String {
                return localizeComposerMessage(detail)
            }
            if !body.isEmpty { return localizeComposerMessage(body) }
        }
        return localizeComposerMessage(error.localizedDescription)
    }

    /// Map common English API/UI strings to Korean (agent-skills style UX).
    private func localizeComposerMessage(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()

        if lower.contains("rag document upload is disabled") {
            return "RAG 문서 업로드가 비활성화되어 있습니다. Knowledge Base 조회(retrieve)를 사용하세요."
        }
        if lower.contains("failed to upload file to s3") {
            return "S3에 파일 업로드에 실패했습니다."
        }
        if lower.contains("file uploaded but knowledge base sync failed")
            || lower.contains("knowledge base sync failed") {
            return "파일은 업로드되었지만 Knowledge Base 동기화에 실패했습니다."
        }
        if lower.contains("unable to check knowledge base sync") {
            return "현재 Knowledge Base 동기화 상태를 확인할 수 없습니다. 잠시 후 다시 시도해주세요."
        }
        if lower.contains("이전에 업로드된 파일을 처리") || lower.contains("조금후 다시") {
            return "현재 이전에 업로드된 파일을 처리하고 있습니다. 조금후 다시 시도해주세요."
        }
        if lower.contains("empty file") {
            return "빈 파일입니다."
        }
        if lower.contains("file name is required") {
            return "파일 이름이 필요합니다."
        }
        if lower.hasPrefix("unsupported file type") {
            let ext = text.split(separator: ":").last.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            return "지원하지 않는 파일 형식입니다: \(ext.isEmpty ? "(없음)" : ext)"
        }
        // Success: pass through API message (Korean, agentic-work parity)
        if text.contains("S3에 업로드") && text.contains("Knowledge Base") {
            return text
        }
        if lower.contains("was uploaded to s3 and knowledge base sync was started") {
            // legacy English API message → Korean
            let parts = text.split(separator: "\"", omittingEmptySubsequences: false)
            let name = parts.count >= 2
                ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
                : ""
            if !name.isEmpty {
                return "\"\(name)\"가 S3에 업로드 되었고 Knowledge Base와 동기화를 시작합니다."
            }
            return "파일이 S3에 업로드 되었고 Knowledge Base와 동기화를 시작합니다."
        }
        if text == "업로드 중..." || text.hasPrefix("\"") && text.contains("동기화") {
            return text
        }
        return text
    }

    /// Latest token breakdown of the open task (live stream first, then history).
    var contextUsage: ContextUsage? {
        let events = streamingEvents + messages.reversed().flatMap { $0.toolEvents.reversed() }
        guard let json = events.first(where: { $0.type == "context" })?.data else { return nil }
        return try? JSONDecoder().decode(ContextUsage.self, from: Data(json.utf8))
    }

    /// Clears old tool results from the model view.
    /// Returns a message for the user and, on success, the recomputed usage.
    func compactActiveTask(_ current: ContextUsage) async -> (String, ContextUsage?) {
        guard let id = activeTaskId else { return ("", nil) }
        do {
            let result = try await api.compactTask(id)
            let message = result.cleared > 0
                ? "도구 결과 \(result.cleared)건 정리: \(result.before.formatted()) → \(result.after.formatted()) tokens (대략)"
                : "정리할 도구 결과가 없습니다."
            guard let breakdown = result.breakdown else { return (message, nil) }
            var next = current
            var parts = breakdown.parts
            for key in ["system", "tool_defs"] { parts[key] = current.parts?[key] ?? 0 }
            next.parts = parts
            next.total = parts.values.reduce(0, +)
            next.topToolResults = breakdown.topToolResults
            next.reportedInput = nil
            next.cacheRead = nil
            return (message, next)
        } catch {
            return ("Compact에 실패했습니다.", nil)
        }
    }

    func searchTasks(_ query: String) async -> [AgentTask] {
        (try? await api.searchTasks(query)) ?? []
    }

    /// Search results can include tasks outside the loaded list.
    func openTask(_ task: AgentTask) async {
        if !tasks.contains(where: { $0.id == task.id }) { tasks.append(task) }
        await selectTask(task.id)
    }

    func removeAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    func shutdown() {
        processManager.stop()
    }
}
