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
            HStack(spacing: 2) {
                Text("Seyeon")
                    .font(.ui(15, .semibold))
                Spacer()
                headerButton("sidebar.left", help: "사이드바 숨기기 (⌘B)") {
                    appState.sidebarVisible = false
                }
                headerButton("magnifyingglass", help: "검색", active: searchOpen) {
                    if searchOpen {
                        closeSearch()
                    } else {
                        searchOpen = true
                        searchFocused = true
                    }
                }
                headerButton("rectangle.portrait.and.arrow.right", help: "나가기") {
                    appState.logOff()
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 10)
            .padding(.top, 10)
            .padding(.bottom, 6)

            if searchOpen {
                searchField
            }

            actionRow(icon: "square.and.pencil", title: "New task") {
                closeSearch()
                appState.newTask()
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

    private func closeSearch() {
        searchOpen = false
        query = ""
    }

    private func headerButton(_ icon: String, help: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.ui(13))
                .foregroundStyle(CodexTheme.textSecondary)
                .frame(width: 28, height: 28)
                .background(active ? CodexTheme.selection : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(help)
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.ui(12))
                .foregroundStyle(CodexTheme.textMuted)
            TextField("이전 task 검색", text: $query)
                .textFieldStyle(.plain)
                .font(.ui(13))
                .focused($searchFocused)
                .onExitCommand { closeSearch() }
            if !query.isEmpty {
                Button {
                    query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.ui(11))
                        .foregroundStyle(CodexTheme.textSecondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("검색어 지우기")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(CodexTheme.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(searchFocused ? CodexTheme.textMuted : CodexTheme.border))
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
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
            closeSearch()
            Task { await appState.openTask(task) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(task.title.isEmpty ? "New task" : task.title)
                    .font(.ui(13))
                    .lineLimit(1)
                if let snippet = task.snippet, !snippet.isEmpty {
                    Text(snippet.replacingOccurrences(of: "\n", with: " "))
                        .font(.ui(12))
                        .foregroundStyle(CodexTheme.textMuted)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(task.id == appState.activeTaskId ? CodexTheme.selection : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(CodexTheme.border)
                .frame(height: 1)
                .padding(.horizontal, 10)
        }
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
    @State private var isConfirmingDelete = false
    @State private var renameDraft = ""
    @FocusState private var renameFocused: Bool

    private var showActions: Bool { !isRenaming && (isHovered || selected || isConfirmingDelete) }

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
                        isConfirmingDelete = false
                        Task { await appState.selectTask(task.id) }
                    }
            }

            if showActions {
                if isConfirmingDelete {
                    deleteConfirmation
                } else {
                    Button {
                        isConfirmingDelete = true
                    } label: {
                        Image(systemName: "trash")
                            .font(.ui(11))
                            .foregroundStyle(CodexTheme.textMuted)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Delete")
                }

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
                .frame(width: 20, height: 20)
                .focusEffectDisabled()
                .help("More")
            }
        }
        // 아이콘(20) + 여유 — hover 전후에도 행 높이·세로 정렬 유지
        .frame(minHeight: 32, alignment: .center)
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected || isHovered || isRenaming || isConfirmingDelete ? CodexTheme.selection : Color.clear)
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

    /// Inline "취소 / 삭제" shown in place of the trash icon.
    private var deleteConfirmation: some View {
        HStack(spacing: 2) {
            confirmationButton("취소", text: CodexTheme.textPrimary, fill: .clear) {
                isConfirmingDelete = false
            }
            confirmationButton("삭제", text: .white, fill: Color(red: 0.94, green: 0.33, blue: 0.33)) {
                isConfirmingDelete = false
                Task { await appState.deleteTask(task.id) }
            }
        }
        .padding(2)
        .background(CodexTheme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CodexTheme.border, lineWidth: 1))
        .fixedSize()
    }

    private func confirmationButton(
        _ title: String, text: Color, fill: Color, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ui(12, .medium))
                .foregroundStyle(text)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(fill)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
    }

    private func beginRename() {
        isConfirmingDelete = false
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
