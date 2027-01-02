import SwiftUI

/// Per-task options behind the composer's "+" button. Changes apply immediately.
struct ComposerOptionsView: View {
    @EnvironmentObject private var appState: AppState
    let onAttachImage: () -> Void
    let onLoadFiles: () -> Void
    @State private var skills: [String] = []
    @State private var servers: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            addRow("photo", "사진 첨부", "이미지를 첨부하거나 ⌘V로 붙여넣기", action: onAttachImage)
            addRow("square.and.arrow.up", "Load files", ".session_storage에 올리고 절대 경로로 전달", action: onLoadFiles)
                .padding(.bottom, 6)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    checklist("Skill", options: appState.config?.skills ?? [], selected: $skills, key: "skills")
                    checklist("MCP", options: appState.config?.mcpServers ?? [], selected: $servers, key: "mcp_servers")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 10)
            }
            .frame(height: 320)
        }
        .toggleStyle(.checkbox)
        .font(.ui(13))
        .padding(14)
        .frame(width: 280)
        .onAppear {
            // Older tasks may still name skills or servers that no longer exist.
            let config = appState.config
            skills = (appState.activeTask?.skills ?? []).filter { config?.skills.contains($0) ?? false }
            servers = (appState.activeTask?.mcpServers ?? [])
                .map { $0 == "korea_weather" ? "korea-weather" : $0 }
                .filter { config?.mcpServers.contains($0) ?? false }
        }
    }

    private func addRow(_ icon: String, _ title: String, _ detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 18)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.ui(13, .medium))
                    Text(detail)
                        .font(.ui(11))
                        .foregroundStyle(CodexTheme.textMuted)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The popover focuses its first button on open; hide that blue ring.
        .focusEffectDisabled()
    }

    @ViewBuilder
    private func checklist(_ title: String, options: [String], selected: Binding<[String]>, key: String) -> some View {
        Text("\(title) (\(selected.wrappedValue.count))")
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.top, 8)
        ForEach(options, id: \.self) { option in
            Toggle(option, isOn: Binding(
                get: { selected.wrappedValue.contains(option) },
                set: { on in
                    var next = selected.wrappedValue.filter { $0 != option }
                    if on { next.append(option) }
                    selected.wrappedValue = next
                    Task { await appState.patchActiveTask([key: next]) }
                }
            ))
        }
    }
}

/// Token usage of the latest request, with manual Compact.
struct ContextUsageButton: View {
    @EnvironmentObject private var appState: AppState
    let usage: ContextUsage
    @State private var open = false

    var body: some View {
        Button {
            open = true
        } label: {
            Text(usage.contextWindow.map { "\(Int((Double(usage.total) / Double(max($0, 1)) * 100).rounded()))%" }
                ?? "\(usage.total)")
                .font(.ui(12))
                .foregroundStyle(CodexTheme.textMuted)
        }
        .buttonStyle(.plain)
        .help("컨텍스트 사용량")
        .popover(isPresented: $open, arrowEdge: .top) {
            ContextDetailView(usage: usage)
                .environmentObject(appState)
        }
    }
}

/// Same items as the browser's context panel.
struct ContextDetailView: View {
    @EnvironmentObject private var appState: AppState
    let usage: ContextUsage
    @State private var compacted: ContextUsage?
    @State private var message = ""
    @State private var busy = false

    private static let categories: [(key: String, label: String, color: Color)] = [
        ("system", "System", .gray),
        ("tool_defs", "Tool defs", .orange),
        ("human", "User", .blue),
        ("ai_text", "AI text", .green),
        ("ai_tool_calls", "Tool calls", .purple),
        ("tool_results", "Tool results", .red),
        ("other", "Other", .brown),
    ]

    private var shown: ContextUsage { compacted ?? usage }
    /// Bar and percentages are relative to the full window when it is known.
    private var scale: Double { Double(max(shown.contextWindow ?? shown.total, 1)) }

    private var title: String {
        var text = "컨텍스트 \(shown.total.formatted()) tokens"
        if let window = shown.contextWindow, window > 0 {
            text += String(format: " (%.1f%% of %@)", Double(shown.total) / Double(window) * 100, short(window))
        }
        return text
    }

    private var summary: String {
        var items: [String] = []
        if let count = shown.toolCount { items.append("도구 \(count)개") }
        if let input = shown.reportedInput { items.append("실제 입력 \(short(input)) tokens") }
        if let cached = shown.cacheRead, cached > 0 { items.append("캐시 적중 \(short(cached)) tokens") }
        return items.joined(separator: " · ")
    }

    private func short(_ value: Int) -> String {
        value >= 10_000 ? "\(Int((Double(value) / 1000).rounded()))k" : value.formatted()
    }

    private func percent(_ value: Int) -> String {
        let ratio = Double(value) / scale * 100
        if ratio >= 10 { return "\(Int(ratio.rounded()))%" }
        return ratio >= 0.1 ? String(format: "%.1f%%", ratio) : "<0.1%"
    }

    var body: some View {
        let present = Self.categories.filter { (shown.parts?[$0.key] ?? 0) > 0 }
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.ui(13, .semibold))
            HStack {
                Text(summary)
                    .foregroundStyle(CodexTheme.textMuted)
                Spacer(minLength: 12)
                Button {
                    busy = true
                    Task {
                        let (text, next) = await appState.compactActiveTask(shown)
                        message = text
                        compacted = next ?? compacted
                        busy = false
                    }
                } label: {
                    // Same fill as the send button; a plain style keeps it inside a popover.
                    Text(busy ? "Compact…" : "Compact")
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(CodexTheme.send)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .opacity(busy || appState.isStreaming ? 0.5 : 1)
                .disabled(busy || appState.isStreaming)
            }

            GeometryReader { proxy in
                HStack(spacing: 0) {
                    ForEach(present, id: \.key) { item in
                        item.color
                            .frame(width: max(2, proxy.size.width * Double(shown.parts?[item.key] ?? 0) / scale))
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 8)
            .background(CodexTheme.elevated2)
            .clipShape(Capsule())

            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 4) {
                ForEach(present, id: \.key) { item in
                    let value = shown.parts?[item.key] ?? 0
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(item.color)
                            .frame(width: 8, height: 8)
                        Text("\(item.label) \(short(value)) (\(percent(value)))")
                            .foregroundStyle(CodexTheme.textSecondary)
                    }
                }
            }

            topList("큰 결과", shown.topToolResults)
            topList("큰 정의", shown.topToolDefs)

            if !message.isEmpty {
                Text(message)
                    .foregroundStyle(CodexTheme.textSecondary)
            }
        }
        .font(.ui(12))
        .padding(14)
        .frame(width: 420)
    }

    @ViewBuilder
    private func topList(_ title: String, _ entries: [NamedTokens]?) -> some View {
        if let entries, !entries.isEmpty {
            Text("\(title) (tokens): " + entries.map { "\($0.name) \(short($0.tokens))" }.joined(separator: ", "))
                .foregroundStyle(CodexTheme.textMuted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct AppSettingsView: View {
    @EnvironmentObject private var appState: AppState
    @AppStorage("repoRoot") private var repoRoot = ""
    @AppStorage("pythonPath") private var pythonPath = ""
    @AppStorage("userId") private var userId = ""

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Appearance", selection: $appState.appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                LabeledContent("글자 크기") {
                    HStack {
                        Text("\(Int((appState.textScale * 100).rounded()))%")
                        Button("−") { appState.zoomOut() }
                        Button("+") { appState.zoomIn() }
                        Button("기본값") { appState.resetZoom() }
                    }
                }
            }
            Section("Agent") {
                Toggle("Guardrail", isOn: $appState.guardrailEnabled)
                Toggle("Memory", isOn: $appState.memoryEnabled)
            }
            Section("Session") {
                TextField("User ID", text: $userId)
                Button("Apply User ID") {
                    Task { await appState.completeOnboarding(userId: userId) }
                }
            }
            Section("Backend") {
                TextField("Repo root (local-agent)", text: $repoRoot)
                TextField("Python path (optional)", text: $pythonPath)
                LabeledContent("Detected root") {
                    Text(appState.processManager.repoRoot.path)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                LabeledContent("Status") {
                    Text(appState.serverStatus.label)
                }
                Button("Restart Server") {
                    appState.processManager.stop()
                    Task { await appState.bootstrap() }
                }
            }
        }
        .padding()
        .formStyle(.grouped)
    }
}
