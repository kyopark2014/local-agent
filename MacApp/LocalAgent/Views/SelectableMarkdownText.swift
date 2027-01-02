import AppKit
import SwiftUI

/// Native text view so results can be selected and copied with right-click, like the browser.
struct SelectableMarkdownText: NSViewRepresentable {
    let content: String

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> SelectableMarkdownContainer {
        let view = SelectableMarkdownContainer()
        view.apply(content: content)
        return view
    }

    func updateNSView(_ nsView: SelectableMarkdownContainer, context: Context) {
        nsView.apply(content: content)
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        nsView: SelectableMarkdownContainer,
        context: Context
    ) -> CGSize? {
        let width = proposal.width ?? nsView.bounds.width
        guard width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.fittingHeight(for: width))
    }

    final class Coordinator {}
}

final class SelectableMarkdownContainer: NSView {
    private let textView = CopyableResultTextView()
    private var lastContent = ""
    private var lastAppearance = CodexTheme.appearance
    private var lastWidth: CGFloat = 0

    override var isFlipped: Bool { true }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.isRichText = true
        textView.allowsUndo = false
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true
        textView.textContainerInset = .zero
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.heightTracksTextView = false
        applyLinkAttributes()
        addSubview(textView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func apply(content: String) {
        let appearance = CodexTheme.appearance
        guard content != lastContent || appearance != lastAppearance else { return }
        lastContent = content
        lastAppearance = appearance
        applyLinkAttributes()
        textView.fullMarkdown = content
        textView.textStorage?.setAttributedString(MarkdownAttributedString.make(content))
        lastWidth = 0
        needsLayout = true
        invalidateIntrinsicContentSize()
    }

    private func applyLinkAttributes() {
        textView.linkTextAttributes = [
            .foregroundColor: CodexTheme.nsAccent,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .cursor: NSCursor.pointingHand,
        ]
    }

    func fittingHeight(for width: CGFloat) -> CGFloat {
        layoutText(width: width)
        let used = textView.layoutManager?.usedRect(for: textView.textContainer!).height ?? 0
        return max(ceil(used), 16)
    }

    override func layout() {
        super.layout()
        layoutText(width: bounds.width)
        textView.frame = bounds
    }

    override var intrinsicContentSize: NSSize {
        let width = bounds.width > 0 ? bounds.width : 400
        return NSSize(width: NSView.noIntrinsicMetric, height: fittingHeight(for: width))
    }

    private func layoutText(width: CGFloat) {
        let safeWidth = max(width, 1)
        guard abs(safeWidth - lastWidth) > 0.5 || textView.frame.width != safeWidth else { return }
        lastWidth = safeWidth
        textView.frame = NSRect(x: 0, y: 0, width: safeWidth, height: 10_000)
        textView.textContainer?.containerSize = NSSize(width: safeWidth, height: .greatestFiniteMagnitude)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
    }
}

final class CopyableResultTextView: NSTextView {
    var fullMarkdown = ""

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event) ?? NSMenu()
        let hasSelection = selectedRange().length > 0
        if !hasSelection {
            let copyItem = NSMenuItem(
                title: "Copy",
                action: #selector(copyFullResult(_:)),
                keyEquivalent: ""
            )
            copyItem.target = self
            if menu.items.contains(where: { $0.title == "Copy" || $0.title == "복사" }) == false {
                menu.insertItem(copyItem, at: 0)
                menu.insertItem(.separator(), at: 1)
            }
        }
        return menu
    }

    @objc func copyFullResult(_ sender: Any?) {
        let selected = selectedRange()
        if selected.length > 0, let storage = textStorage {
            let text = storage.attributedSubstring(from: selected).string
            MarkdownAttributedString.copyToPasteboard(text)
            return
        }
        let visible = string.trimmingCharacters(in: .whitespacesAndNewlines)
        MarkdownAttributedString.copyToPasteboard(visible.isEmpty ? fullMarkdown : visible)
    }

    override func copy(_ sender: Any?) {
        if selectedRange().length > 0 {
            super.copy(sender)
            return
        }
        copyFullResult(sender)
    }
}

struct MessageCopyButton: View {
    let text: String
    @State private var copied = false

    var body: some View {
        Button {
            MarkdownAttributedString.copyToPasteboard(plainCopyText)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                copied = false
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 12, weight: .medium))
                Text(copied ? "복사됨" : "복사")
                    .font(.system(size: 12))
            }
            .foregroundStyle(copied ? CodexTheme.accent : CodexTheme.textSecondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(CodexTheme.elevated)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("결과 복사")
        .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var plainCopyText: String {
        let rendered = MarkdownAttributedString.make(text).string
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rendered.isEmpty ? text : rendered
    }
}
