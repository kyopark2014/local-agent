import SwiftUI

/// Per-task options behind the composer's "+" button. Changes apply immediately.
struct ComposerOptionsView: View {
    @EnvironmentObject private var appState: AppState
    let onUpload: () -> Void
    @State private var skills: [String] = []
    @State private var servers: [String] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onUpload) {
                Label("문서 업로드 (Knowledge Base)", systemImage: "paperclip")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.bottom, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("Guardrail", isOn: flag(\.guardrailEnabled, key: "guardrail_enabled"))
                    Toggle("Memory", isOn: flag(\.memoryEnabled, key: "memory_enabled"))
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
            skills = appState.activeTask?.skills ?? []
            servers = appState.activeTask?.mcpServers ?? []
        }
    }

    private func flag(_ path: KeyPath<AgentTask, Bool>, key: String) -> Binding<Bool> {
        Binding(
            get: { appState.activeTask?[keyPath: path] ?? false },
            set: { value in Task { await appState.patchActiveTask([key: value]) } }
        )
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
    @State private var message = ""
    @State private var busy = false

    private var fraction: Double? {
        guard let window = usage.contextWindow, window > 0 else { return nil }
        return min(1, Double(usage.total) / Double(window))
    }

    var body: some View {
        Button {
            message = ""
            open = true
        } label: {
            Text(fraction.map { "\(Int(($0 * 100).rounded()))%" } ?? "\(usage.total)")
                .font(.ui(12))
                .foregroundStyle(CodexTheme.textMuted)
        }
        .buttonStyle(.plain)
        .help("컨텍스트 사용량")
        .popover(isPresented: $open, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("컨텍스트 \(usage.total.formatted()) tokens")
                    .font(.ui(13, .semibold))
                if let fraction {
                    ProgressView(value: fraction)
                }
                ForEach((usage.parts ?? [:]).filter { $0.value > 0 }.sorted { $0.value > $1.value }, id: \.key) { part in
                    HStack {
                        Text(part.key)
                        Spacer()
                        Text(part.value.formatted())
                    }
                    .font(.ui(12))
                    .foregroundStyle(CodexTheme.textSecondary)
                }
                Button(busy ? "Compact…" : "Compact") {
                    busy = true
                    Task {
                        message = await appState.compactActiveTask()
                        busy = false
                    }
                }
                .disabled(busy || appState.isStreaming)
                if !message.isEmpty {
                    Text(message)
                        .font(.ui(12))
                        .foregroundStyle(CodexTheme.textSecondary)
                }
            }
            .padding(14)
            .frame(width: 260)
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
