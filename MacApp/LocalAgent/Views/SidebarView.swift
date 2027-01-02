import SwiftUI

struct SidebarView: View {
    @EnvironmentObject private var appState: AppState
    @State private var searchOpen = false
    @State private var query = ""
    @State private var results: [AgentTask] = []
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Seyeon")
                    .font(.ui(15, .semibold))
                Spacer()
                Button {
                    appState.sidebarVisible = false
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.ui(13))
                        .foregroundStyle(CodexTheme.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("사이드바 숨기기 (⌘B)")
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)
            .padding(.bottom, 6)

            actionRow(icon: "square.and.pencil", title: "New task") {
                appState.newTask()
            }
            actionRow(icon: "magnifyingglass", title: "Search") {
                searchOpen.toggle()
                query = ""
                searchFocused = searchOpen
            }

            if searchOpen {
                TextField("task 검색", text: $query)
                    .textFieldStyle(.plain)
                    .font(.ui(13))
                    .focused($searchFocused)
                    .onExitCommand {
                        searchOpen = false
                        query = ""
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(CodexTheme.canvas)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(CodexTheme.border))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
            }

            taskList

            userRow
        }
        .padding(.bottom, 8)
        .background(CodexTheme.sidebar)
        .foregroundStyle(CodexTheme.textPrimary)
        .task(id: trimmedQuery) {
            results = []
            guard !trimmedQuery.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled else { return }
            let found = await appState.searchTasks(trimmedQuery)
            if !Task.isCancelled { results = found }
        }
    }

    private func actionRow(icon: String, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.ui(13))
                    .frame(width: 18)
                Text(title)
                    .font(.ui(13))
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 8)
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text)
            .font(.ui(12))
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.horizontal, 10)
            .padding(.top, 16)
            .padding(.bottom, 4)
    }

    private var taskList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                if !trimmedQuery.isEmpty {
                    sectionLabel(results.isEmpty ? "검색 결과 없음" : "검색 결과")
                    ForEach(results) { task in
                        searchRow(task)
                    }
                } else {
                    let pinned = appState.tasks.filter(\.pinned)
                    let others = appState.tasks.filter { !$0.pinned }
                    if !pinned.isEmpty {
                        sectionLabel("Pinned")
                        ForEach(pinned) { task in
                            TaskRow(task: task, selected: task.id == appState.activeTaskId)
                        }
                    }
                    sectionLabel("Tasks")
                    ForEach(others) { task in
                        TaskRow(task: task, selected: task.id == appState.activeTaskId)
                    }
                }
            }
            .padding(.horizontal, 8)
        }
        .scrollIndicators(.hidden)
        .frame(maxHeight: .infinity)
    }

    private func searchRow(_ task: AgentTask) -> some View {
        Button {
            Task { await appState.openTask(task) }
        } label: {
            Text(task.title.isEmpty ? "New task" : task.title)
                .font(.ui(13))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(task.id == appState.activeTaskId ? CodexTheme.selection : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var userRow: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.crop.circle")
                .font(.ui(14))
            Text(appState.userId.isEmpty ? "User" : appState.userId)
                .font(.ui(13))
                .lineLimit(1)
            Spacer()
            SettingsLink {
                Image(systemName: "gearshape")
                    .font(.ui(13))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("설정 (⌘,)")
            Button {
                appState.logOff()
            } label: {
                Image(systemName: "rectangle.portrait.and.arrow.right")
                    .font(.ui(13))
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("나가기")
        }
        .foregroundStyle(CodexTheme.textSecondary)
        .padding(.horizontal, 18)
        .padding(.top, 8)
    }
}

struct TaskRow: View {
    @EnvironmentObject private var appState: AppState
    let task: AgentTask
    var selected: Bool = false

    @State private var isHovered = false
    @State private var isRenaming = false
    @State private var renameDraft = ""
    @FocusState private var renameFocused: Bool

    private var showActions: Bool { !isRenaming && (isHovered || selected) }

    var body: some View {
        HStack(spacing: 4) {
            if isRenaming {
                TextField("Task title", text: $renameDraft)
                    .textFieldStyle(.plain)
                    .font(.ui(13))
                    .foregroundStyle(CodexTheme.textPrimary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(CodexTheme.elevated)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .stroke(CodexTheme.border, lineWidth: 1)
                    )
                    .focused($renameFocused)
                    .onSubmit { commitRename() }
                    .onExitCommand { cancelRename() }
            } else {
                Text(task.title.isEmpty ? "New task" : task.title)
                    .font(.ui(13))
                    .foregroundStyle(CodexTheme.textPrimary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        Task { await appState.selectTask(task.id) }
                    }
            }

            if showActions {
                Button {
                    Task { await appState.deleteTask(task.id) }
                } label: {
                    Image(systemName: "trash")
                        .font(.ui(11))
                        .foregroundStyle(CodexTheme.textMuted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Delete")

                Menu {
                    Button {
                        beginRename()
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button {
                        Task { await appState.togglePinTask(task.id) }
                    } label: {
                        Label(task.pinned ? "Unpin" : "Pin", systemImage: "pin")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.ui(12, .semibold))
                        .foregroundStyle(CodexTheme.textMuted)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .help("More")
            }
        }
        // 아이콘(20) + 여유 — hover 전후에도 행 높이·세로 정렬 유지
        .frame(minHeight: 32, alignment: .center)
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected || isHovered || isRenaming ? CodexTheme.selection : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .onHover { hovering in
            isHovered = hovering
        }
        .onChange(of: renameFocused) { _, focused in
            if isRenaming && !focused {
                commitRename()
            }
        }
    }

    private func beginRename() {
        renameDraft = task.title
        isRenaming = true
        DispatchQueue.main.async {
            renameFocused = true
        }
    }

    private func commitRename() {
        guard isRenaming else { return }
        isRenaming = false
        renameFocused = false
        let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != task.title else { return }
        Task { await appState.renameTask(task.id, title: trimmed) }
    }

    private func cancelRename() {
        isRenaming = false
        renameFocused = false
        renameDraft = task.title
    }
}
