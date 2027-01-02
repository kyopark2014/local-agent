import AppKit
import Foundation

/// Markdown prose → NSAttributedString. Foundation parser keeps native selection/copy working.
enum MarkdownAttributedString {
    static func make(_ markdown: String) -> NSAttributedString {
        let source = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return NSAttributedString() }

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible

        guard let parsed = try? AttributedString(markdown: escapeSingleTildes(source), options: options) else {
            return NSAttributedString(string: source, attributes: attributes(for: Block(intent: nil)))
        }

        let output = NSMutableAttributedString()
        var current: Block?
        var markedItems = Set<Int>()

        for run in parsed.runs {
            let text = String(parsed.characters[run.range])
            guard !text.isEmpty else { continue }

            let block = Block(intent: run.presentationIntent)
            if block.identity != current?.identity {
                if current != nil {
                    // The newline belongs to the paragraph it ends.
                    output.append(NSAttributedString(string: "\n", attributes: attributes(for: current!)))
                }
                current = block
                if let item = block.listItem {
                    let first = markedItems.insert(item).inserted
                    let marker = first ? (block.ordered ? "\(block.ordinal)." : "•") : ""
                    output.append(NSAttributedString(string: marker + "\t", attributes: attributes(for: block)))
                }
            }
            output.append(styled(text, run: run, block: block))
        }

        return output
    }

    /// `6F~12F` ranges must not turn into strikethrough (the web UI disables single tildes too).
    static func escapeSingleTildes(_ markdown: String) -> String {
        markdown.components(separatedBy: "`").enumerated().map { index, part in
            index.isMultiple(of: 2)
                ? part.replacingOccurrences(of: "(?<![~\\\\])~(?!~)", with: "\\\\~", options: .regularExpression)
                : part
        }.joined(separator: "`")
    }

    static func copyToPasteboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
    }

    private static func attributes(for block: Block) -> [NSAttributedString.Key: Any] {
        let scale = CodexTheme.textScale
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 5 * scale
        paragraph.paragraphSpacing = (block.listItem == nil ? 12 : 5) * scale
        if block.headerLevel != nil {
            paragraph.paragraphSpacingBefore = 10 * scale
            paragraph.paragraphSpacing = 8 * scale
        }

        let quoteIndent: CGFloat = block.quote ? 14 * scale : 0
        if block.listItem != nil {
            let markerStart = quoteIndent + CGFloat(block.depth - 1) * 20 * scale
            let textStart = markerStart + 22 * scale
            paragraph.firstLineHeadIndent = markerStart
            paragraph.headIndent = textStart
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
        } else {
            paragraph.firstLineHeadIndent = quoteIndent
            paragraph.headIndent = quoteIndent
        }

        let size: CGFloat
        switch block.headerLevel {
        case 1: size = 20 * scale
        case 2: size = 17 * scale
        case 3: size = 15 * scale
        default: size = CodexTheme.bodySize
        }

        return [
            .font: NSFont.systemFont(ofSize: size, weight: block.headerLevel == nil ? .regular : .semibold),
            .foregroundColor: block.quote ? CodexTheme.nsTextSecondary : CodexTheme.nsTextPrimary,
            .paragraphStyle: paragraph,
        ]
    }

    private static func styled(
        _ text: String,
        run: AttributedString.Runs.Run,
        block: Block
    ) -> NSAttributedString {
        var result = attributes(for: block)
        var font = result[.font] as! NSFont

        if let inline = run.inlinePresentationIntent {
            if inline.contains(.code) {
                font = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.9, weight: .regular)
                result[.backgroundColor] = CodexTheme.nsCodeBg
            }
            if inline.contains(.stronglyEmphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
            }
            if inline.contains(.emphasized) {
                font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            if inline.contains(.strikethrough) {
                result[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
        }
        result[.font] = font

        if let link = run.link {
            result[.link] = link
            result[.foregroundColor] = CodexTheme.nsLink
        }

        return NSAttributedString(string: text, attributes: result)
    }
}

private struct Block {
    /// Innermost block; a change means a new paragraph.
    var identity = 0
    var headerLevel: Int?
    var listItem: Int?
    var ordinal = 0
    var ordered = false
    var depth = 0
    var quote = false

    init(intent: PresentationIntent?) {
        guard let intent else { return }
        identity = intent.components.first?.identity ?? 0
        // Components run from innermost to outermost.
        for component in intent.components {
            switch component.kind {
            case .header(level: let level):
                headerLevel = level
            case .blockQuote:
                quote = true
            case .listItem(ordinal: let value):
                if listItem == nil {
                    listItem = component.identity
                    ordinal = value
                }
            case .orderedList:
                if depth == 0 { ordered = true }
                depth += 1
            case .unorderedList:
                depth += 1
            default:
                break
            }
        }
    }
}
