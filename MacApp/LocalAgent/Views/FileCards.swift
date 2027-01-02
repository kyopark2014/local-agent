import AppKit
import SwiftUI

/// Finds files on this Mac that a reply mentions, so they can be opened with a click.
enum FileReferences {
    /// Documents and media only: opening a script or an app would run it.
    static let openable: Set<String> = [
        "pdf", "ppt", "pptx", "doc", "docx", "xls", "xlsx", "csv", "tsv", "key", "pages", "numbers",
        "hwp", "hwpx", "txt", "md", "json", "yaml", "yml", "xml", "html", "htm",
        "png", "jpg", "jpeg", "gif", "webp", "heic", "svg",
        "mp3", "wav", "m4a", "mp4", "mov", "srt", "vtt",
    ]

    // A path starts here: absolute, home-relative, or inside the project's artifacts folder.
    private static let start = try! NSRegularExpression(
        pattern: #"(?<![A-Za-z0-9_.~/:\-])(~/|/|(?:\./)?(?:application/)?artifacts/)"#
    )
    // It may end after any extension. Names can contain spaces, so every end is tried.
    private static let end = try! NSRegularExpression(pattern: #"\.[A-Za-z0-9]{1,8}(?![A-Za-z0-9])"#)

    static func find(in text: String, root: URL) -> [URL] {
        var found: [URL] = []
        var seen = Set<String>()
        for line in text.split(separator: "\n") {
            let line = String(line) as NSString
            var consumed = 0
            let whole = NSRange(location: 0, length: line.length)
            let ends = end.matches(in: line as String, range: whole).map { NSMaxRange($0.range) }
            for match in start.matches(in: line as String, range: whole) where match.range.location >= consumed {
                let from = match.range.location
                // Longest first, so "report.v2.pdf" wins over "report.v2".
                for to in ends.reversed() where to > from && to - from <= 1024 {
                    let raw = line.substring(with: NSRange(location: from, length: to - from))
                    guard let url = existingFile(raw, root: root) else { continue }
                    if seen.insert(url.path).inserted { found.append(url) }
                    consumed = to
                    break
                }
            }
        }
        return found
    }

    private static func existingFile(_ raw: String, root: URL) -> URL? {
        var path = (raw.removingPercentEncoding ?? raw) as NSString
        if path.hasPrefix("~/") {
            path = path.expandingTildeInPath as NSString
        } else if !path.isAbsolutePath {
            var relative = path as String
            if relative.hasPrefix("./") { relative.removeFirst(2) }
            if relative.hasPrefix("artifacts/") { relative = "application/" + relative }
            path = root.appendingPathComponent(relative).path as NSString
        }
        let url = URL(fileURLWithPath: path as String).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return nil }
        return url
    }

    /// Judged by what a symlink points to, not by its own name.
    static func canOpen(_ url: URL) -> Bool {
        openable.contains(url.resolvingSymlinksInPath().pathExtension.lowercased())
    }
}

struct FileCards: View {
    let text: String
    @State private var files: [URL] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(files, id: \.self) { FileCard(url: $0) }
        }
        .task(id: text) {
            files = FileReferences.find(in: text, root: PythonProcessManager.projectRoot)
        }
    }
}

private struct FileCard: View {
    let url: URL
    @Environment(\.openWindow) private var openWindow

    private func open() {
        if MarkdownViewer.handles(url) {
            openWindow(id: markdownWindowID, value: url)
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 28, height: 28)
                Text(url.lastPathComponent)
                    .font(.ui(13, .medium))
                    .foregroundStyle(CodexTheme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
            }
            // The name opens the file too; scripts and apps only show in Finder.
            .contentShape(Rectangle())
            .onTapGesture { if FileReferences.canOpen(url) { open() } }
            if FileReferences.canOpen(url) {
                Button("열기", action: open)
            }
            Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        .controlSize(.regular)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: 520)
        .background(CodexTheme.elevated)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .help(url.path)
    }
}
