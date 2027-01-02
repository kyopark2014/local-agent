import AppKit
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Group {
            if appState.isLoading {
                LoadingView()
            } else if appState.needsOnboarding {
                OnboardingView()
            } else {
                ContentView()
            }
        }
        .preferredColorScheme(appState.appearance.colorScheme)
        .background(CodexTheme.canvas)
        .overlay(alignment: .top) {
            if let err = appState.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.white)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(Color.red.opacity(0.85))
                    .onTapGesture { appState.errorMessage = nil }
            }
        }
    }
}

/// Shown while the local server starts and the last conversation loads.
struct LoadingView: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("로딩중…")
                .font(.ui(14))
                .foregroundStyle(CodexTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.canvas)
    }
}

struct OnboardingView: View {
    @EnvironmentObject private var appState: AppState
    @State private var draft = ""
    @FocusState private var fieldFocused: Bool

    private var canContinue: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        ZStack {
            Color.black.opacity(appState.appearance == .light ? 0.18 : 0.6)
                .ignoresSafeArea()

            VStack(spacing: 16) {
                modalCard
                statusBadge
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(CodexTheme.canvas)
        .onAppear {
            draft = appState.userId
            fieldFocused = true
        }
    }

    private var modalCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Seyeon")
                .font(.ui(18, .semibold))
                .foregroundStyle(CodexTheme.textPrimary)
                .padding(.bottom, 8)

            Text("시작하려면 User ID를 입력하세요.")
                .font(.ui(14))
                .foregroundStyle(CodexTheme.textSecondary)
                .padding(.bottom, 16)

            TextField("예: user01", text: $draft)
                .textFieldStyle(.plain)
                .font(.ui(14))
                .foregroundStyle(CodexTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CodexTheme.elevated)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            fieldFocused
                                ? CodexTheme.accent.opacity(0.55)
                                : CodexTheme.border,
                            lineWidth: 1
                        )
                )
                .focused($fieldFocused)
                .focusEffectDisabled()
                .onSubmit { submit() }
                .padding(.bottom, 16)

            HStack {
                Spacer(minLength: 0)
                Button(action: submit) {
                    Text("시작")
                        .font(.ui(13, .medium))
                        .foregroundStyle(CodexTheme.canvas)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    canContinue
                                        ? CodexTheme.accent
                                        : CodexTheme.accent.opacity(0.45)
                                )
                        )
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .keyboardShortcut(.defaultAction)
                .disabled(!canContinue)
            }
        }
        .padding(24)
        .frame(width: 420)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(CodexTheme.sidebar)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(CodexTheme.border, lineWidth: 1)
        )
    }

    private func submit() {
        guard canContinue else { return }
        Task { await appState.completeOnboarding(userId: draft) }
    }

    private var statusBadge: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color(for: appState.serverStatus))
                .frame(width: 8, height: 8)
            Text(appState.serverStatus.label)
                .font(.caption)
                .foregroundStyle(CodexTheme.textSecondary)
        }
    }

    private func color(for status: ServerStatus) -> Color {
        switch status {
        case .ready: return CodexTheme.success
        case .starting: return .orange
        case .offline: return .gray
        case .error: return .red
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @State private var dragStartWidth: Double?

    var body: some View {
        HStack(spacing: 0) {
            if appState.sidebarVisible {
                SidebarView()
                    .frame(width: appState.sidebarWidth)

                Rectangle()
                    .fill(CodexTheme.border)
                    .frame(width: 1)
                    .overlay(resizeHandle)
                    .zIndex(1)
            }

            ChatView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(CodexTheme.canvas)
    }

    private var resizeHandle: some View {
        Color.clear
            .frame(width: 8)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartWidth ?? appState.sidebarWidth
                        dragStartWidth = start
                        appState.sidebarWidth = min(420, max(200, start + value.translation.width))
                    }
                    .onEnded { _ in dragStartWidth = nil }
            )
    }
}
