import SwiftUI

/// Prose uses a selectable NSTextView; code blocks and tables get their own views.
struct MarkdownText: View {
    let content: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(MarkdownBlock.parse(content).enumerated()), id: \.offset) { _, block in
                switch block {
                case .prose(let text):
                    SelectableMarkdownText(content: text)
                        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                case .code(let language, let code):
                    CodeBlockView(language: language, code: code)
                case .mermaid(let code):
                    MermaidView(code: code).id(code)
                case .table(let rows):
                    TableBlockView(rows: rows)
                }
            }
        }
    }
}

enum MarkdownBlock: Equatable {
    case prose(String)
    case code(language: String, code: String)
    case table([[String]])
    /// Only a closed fence, so a half-streamed diagram is not drawn.
    case mermaid(String)

    /// Splits out fenced code and pipe tables. An unclosed fence (streaming) runs to the end.
    static func parse(_ markdown: String) -> [MarkdownBlock] {
        let lines = markdown.components(separatedBy: "\n")
        var blocks: [MarkdownBlock] = []
        var prose: [String] = []
        var index = 0

        func flush() {
            let text = prose.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(.prose(text)) }
            prose = []
        }

        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if let marker = trimmed.first, marker == "`" || marker == "~",
               trimmed.prefix(while: { $0 == marker }).count >= 3,
               // ```inline``` on one line is not a fence.
               marker == "~" || !trimmed.drop(while: { $0 == marker }).contains("`") {
                let fence = String(trimmed.prefix(while: { $0 == marker }))
                let language = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
                let indent = line.prefix(while: { $0 == " " }).count
                var code: [String] = []
                var closed = false
                index += 1
                while index < lines.count {
                    let end = lines[index].trimmingCharacters(in: .whitespaces)
                    if end.hasPrefix(fence), end.allSatisfy({ $0 == marker }) {
                        closed = true
                        break
                    }
                    let spaces = lines[index].prefix(while: { $0 == " " }).count
                    code.append(String(lines[index].dropFirst(min(indent, spaces))))
                    index += 1
                }
                index += 1
                flush()
                let source = code.joined(separator: "\n")
                blocks.append(closed && language.lowercased() == "mermaid"
                    ? .mermaid(source) : .code(language: language, code: source))
                continue
            }

            if trimmed.contains("|"), index + 1 < lines.count, isSeparator(lines[index + 1]) {
                var rows = [cells(trimmed)]
                index += 2
                while index < lines.count, lines[index].contains("|") {
                    rows.append(cells(lines[index]))
                    index += 1
                }
                flush()
                blocks.append(.table(rows))
                continue
            }

            prose.append(line)
            index += 1
        }
        flush()
        return blocks
    }

    private static func isSeparator(_ line: String) -> Bool {
        let value = line.trimmingCharacters(in: .whitespaces)
        return value.contains("|") && value.contains("-") && value.allSatisfy { "|-: ".contains($0) }
    }

    private static func cells(_ line: String) -> [String] {
        var value = line.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\\|", with: "\u{0}")
        if value.hasPrefix("|") { value.removeFirst() }
        if value.hasSuffix("|") { value.removeLast() }
        return value.components(separatedBy: "|").map {
            $0.replacingOccurrences(of: "\u{0}", with: "|").trimmingCharacters(in: .whitespaces)
        }
    }
}

private struct CodeBlockView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(language.isEmpty ? "code" : language)
                Spacer()
                Button {
                    MarkdownAttributedString.copyToPasteboard(code)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
                } label: {
                    Label(copied ? "복사됨" : "복사", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(.plain)
            }
            .font(.ui(11))
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            ScrollView(.horizontal) {
                Text(code)
                    .font(.ui(12.5, design: .monospaced))
                    .foregroundStyle(CodexTheme.textPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .fixedSize()
                    .padding(12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodexTheme.codeBg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CodexTheme.border))
    }
}

private struct TableBlockView: View {
    let rows: [[String]]

    private var columns: Int { rows.first?.count ?? 0 }

    var body: some View {
        Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                GridRow {
                    ForEach(0..<columns, id: \.self) { column in
                        Text(inline(column < row.count ? row[column] : ""))
                            .font(.ui(13, index == 0 ? .semibold : .regular))
                            .foregroundStyle(CodexTheme.textPrimary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 9)
                    }
                }
                if index < rows.count - 1 {
                    Divider().overlay(CodexTheme.border)
                }
            }
        }
    }

    private func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let source = MarkdownAttributedString.escapeSingleTildes(text)
        return (try? AttributedString(markdown: source, options: options)) ?? AttributedString(text)
    }
}
