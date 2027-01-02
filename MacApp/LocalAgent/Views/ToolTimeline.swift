import SwiftUI

/// Browser-style tool timeline: collapsed summary card, expandable step rows.
struct ToolTimelineView: View {
    let events: [ToolEvent]
    let live: Bool

    @State private var open: Bool

    init(events: [ToolEvent], live: Bool) {
        self.events = events
        self.live = live
        _open = State(initialValue: live)
    }

    private var steps: [TimelineStep] {
        ToolActivity.buildSteps(events)
    }

    var body: some View {
        if steps.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        open.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        if live {
                            Image(systemName: "chevron.right")
                                .font(.ui(11, .semibold))
                                .foregroundStyle(CodexTheme.textMuted)
                                .rotationEffect(.degrees(open ? 90 : 0))
                            Text("도구 실행 \(steps.count)단계")
                                .font(.ui(13, .semibold))
                                .foregroundStyle(CodexTheme.textSecondary)
                            Spacer(minLength: 0)
                        } else {
                            Text(ToolActivity.summaryText(steps))
                                .font(.ui(13))
                                .foregroundStyle(CodexTheme.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.down")
                                .font(.ui(11, .semibold))
                                .foregroundStyle(CodexTheme.textMuted)
                                .rotationEffect(.degrees(open ? 180 : 0))
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if open {
                    Divider().overlay(CodexTheme.border)
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(steps) { step in
                            TimelineStepRow(step: step, live: live)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    // Behind the rows, through the dot centers (14 + 9 / 2).
                    .background(alignment: .leading) {
                        Rectangle()
                            .fill(CodexTheme.border)
                            .frame(width: 1)
                            .padding(.leading, 18)
                            .padding(.vertical, 18)
                    }
                }
            }
            .background(CodexTheme.canvas)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            // Drawn inside the edge, after clipping, so the full line width stays visible.
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(CodexTheme.border, lineWidth: 1)
            )
            .onChange(of: live) { wasLive, isLive in
                if wasLive && !isLive {
                    open = false
                } else if isLive {
                    open = true
                }
            }
        }
    }
}

private struct TimelineStepRow: View {
    let step: TimelineStep
    let live: Bool
    @State private var open = false

    private var done: Bool { step.result != nil || step.info != nil }
    private var failed: Bool { ToolActivity.isError(step.result) }
    private var pending: Bool { !done && live }
    private var expandable: Bool { step.call != nil || step.result != nil || !(step.info?.data ?? "").isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                guard expandable else { return }
                withAnimation(.easeInOut(duration: 0.12)) { open.toggle() }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(dotColor)
                        .frame(width: 9, height: 9)
                        .overlay(
                            Circle().stroke(CodexTheme.canvas, lineWidth: 3)
                        )

                    Image(systemName: ToolActivity.iconKind(for: step.base).systemName)
                        .font(.ui(11, .medium))
                        .foregroundStyle(CodexTheme.textMuted)
                        .frame(width: 14)

                    Text(ToolActivity.stepLabel(step))
                        .font(.ui(13))
                        .foregroundStyle(CodexTheme.textSecondary)
                        .lineLimit(1)

                    if step.info == nil, let target = ToolActivity.target(for: step.base) {
                        Text(target)
                            .font(.ui(12, .semibold))
                            .foregroundStyle(CodexTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 8)

                    if let duration = ToolActivity.stepDuration(step) {
                        Text(duration)
                            .font(.ui(11))
                            .foregroundStyle(CodexTheme.textMuted)
                    }

                    if pending {
                        ProgressView()
                            .controlSize(.mini)
                    }

                    if expandable {
                        Image(systemName: "chevron.right")
                            .font(.ui(10, .semibold))
                            .foregroundStyle(CodexTheme.textMuted)
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                }
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!expandable)

            if open {
                VStack(alignment: .leading, spacing: 6) {
                    if let call = step.call {
                        Text(callTitle(call))
                            .font(.ui(11, .semibold))
                            .foregroundStyle(CodexTheme.textSecondary)
                        Text(ToolActivity.formatToolInput(call.input))
                            .font(.ui(12, design: .monospaced))
                            .foregroundStyle(CodexTheme.textMuted)
                            .textSelection(.enabled)
                            .contextMenu {
                                Button("Copy") {
                                    MarkdownAttributedString.copyToPasteboard(
                                        ToolActivity.formatToolInput(call.input)
                                    )
                                }
                            }
                    }
                    if let result = step.result {
                        Text("결과")
                            .font(.ui(11, .semibold))
                            .foregroundStyle(CodexTheme.textSecondary)
                        Text(ToolActivity.formatToolPayload(result.data))
                            .font(.ui(12, design: .monospaced))
                            .foregroundStyle(CodexTheme.textMuted)
                            .textSelection(.enabled)
                            .contextMenu {
                                Button("Copy") {
                                    MarkdownAttributedString.copyToPasteboard(
                                        ToolActivity.formatToolPayload(result.data)
                                    )
                                }
                            }
                    }
                    if let info = step.info {
                        Text(ToolActivity.formatToolPayload(info.data))
                            .font(.ui(12, design: .monospaced))
                            .foregroundStyle(CodexTheme.textMuted)
                            .textSelection(.enabled)
                            .contextMenu {
                                Button("Copy") {
                                    MarkdownAttributedString.copyToPasteboard(
                                        ToolActivity.formatToolPayload(info.data)
                                    )
                                }
                            }
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(CodexTheme.elevated)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(CodexTheme.border, lineWidth: 1)
                )
                .padding(.leading, 22)
                .padding(.bottom, 6)
            }
        }
    }

    private var dotColor: Color {
        if failed { return Color(red: 0.86, green: 0.35, blue: 0.35) }
        if done { return CodexTheme.success }
        if pending { return Color(red: 0.91, green: 0.64, blue: 0.23) }
        return CodexTheme.textMuted
    }

    private func callTitle(_ call: ToolEvent) -> String {
        let name = ToolActivity.bareToolName(call.tool)
        if let server = call.mcpServer, !server.isEmpty {
            return "\(name) (\(server)) — 입력"
        }
        return "\(name) — 입력"
    }
}
