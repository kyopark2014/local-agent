import AppKit
import SwiftUI

let markdownWindowID = "markdown"

/// A window that shows a Markdown file on this Mac, formatted like a reply.
struct MarkdownViewer: View {
    let url: URL
    @State private var parts: [Part] = []
    @State private var source = ""
    @State private var errorText: String?
    @State private var copied = false

    static func handles(_ url: URL) -> Bool {
        ["md", "markdown"].contains(url.resolvingSymlinksInPath().pathExtension.lowercased())
    }

    /// Text, or a picture on its own line.
    enum Part: Equatable {
        case text(String)
        case image(URL)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .font(.ui(12))
                    .foregroundStyle(CodexTheme.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Spacer(minLength: 12)
                Button(copied ? "복사됨" : "원문 복사") {
                    MarkdownAttributedString.copyToPasteboard(source)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                }
                .disabled(source.isEmpty)
                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("기본 앱으로 열기") { NSWorkspace.shared.open(url) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if let errorText {
                        Text(errorText)
                            .foregroundStyle(CodexTheme.textMuted)
                    }
                    ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                        switch part {
                        case .text(let text):
                            MarkdownText(content: text)
                        case .image(let image):
                            if let picture = NSImage(contentsOf: image) {
                                Image(nsImage: picture)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(maxWidth: min(picture.size.width, CodexTheme.contentMaxWidth))
                            }
                        }
                    }
                }
                .padding(.vertical, 20)
                .chatContentColumn()
            }
        }
        .background(CodexTheme.canvas)
        .navigationTitle(url.lastPathComponent)
        .onAppear(perform: load)
        // Picks up edits made while the window was in the background.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in load() }
    }

    private func load() {
        do {
            let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            guard size <= 1_000_000 else {
                errorText = "파일이 커서 여기에서는 표시하지 않습니다. 기본 앱으로 열어 주세요."
                return
            }
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text != source else { return }
            source = text
            parts = Self.split(text, folder: url.deletingLastPathComponent())
            errorText = nil
        } catch {
            errorText = "파일을 읽지 못했습니다: \(error.localizedDescription)"
        }
    }

    /// Pulls out local images, which the chat renderer does not draw. Lines
    /// inside code fences are left as they are.
    static func split(_ markdown: String, folder: URL) -> [Part] {
        var parts: [Part] = []
        var text: [String] = []
        var fence: String?
        func flush() {
            let joined = text.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { parts.append(.text(joined)) }
            text = []
        }
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = fence {
                if trimmed.hasPrefix(open) { fence = nil }
            } else if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                fence = String(trimmed.prefix(3))
            } else if trimmed.hasPrefix("!["), trimmed.hasSuffix(")"),
                      let start = trimmed.range(of: "](") {
                var path = String(trimmed[start.upperBound..<trimmed.index(before: trimmed.endIndex)])
                path = path.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
                path = path.removingPercentEncoding ?? path
                if !path.contains("://") {
                    let image = URL(fileURLWithPath: path, relativeTo: folder).standardizedFileURL
                    if FileManager.default.fileExists(atPath: image.path) {
                        flush()
                        parts.append(.image(image))
                        continue
                    }
                }
            }
            text.append(line)
        }
        flush()
        return parts
    }
}
