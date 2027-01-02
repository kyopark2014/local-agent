import AppKit
import Foundation

/// Markdown → NSAttributedString. Foundation parser keeps native selection/copy working.
enum MarkdownAttributedString {
    static func make(_ markdown: String) -> NSAttributedString {
        let source = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty else { return NSAttributedString() }

        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .full
        options.failurePolicy = .returnPartiallyParsedIfPossible

        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return plain(source)
        }

        let output = NSMutableAttributedString()
        var currentBlock: BlockSignature?
        var tableColumn = 0

        for run in parsed.runs {
            let text = String(parsed.characters[run.range])
            guard !text.isEmpty else { continue }

            let signature = BlockSignature(intent: run.presentationIntent)
            if signature != currentBlock {
                if currentBlock != nil {
                    output.append(plain("\n"))
                    if signature.needsParagraphGap(after: currentBlock) {
                        output.append(plain("\n"))
                    }
                }
                if let prefix = signature.leadingPrefix(previous: currentBlock) {
                    output.append(styled(prefix, run: run, signature: signature))
                }
                currentBlock = signature
                tableColumn = 0
            } else if signature.isTableCell, signature.tableColumn != tableColumn {
                output.append(styled("    ", run: run, signature: signature))
            }
            tableColumn = signature.tableColumn ?? tableColumn

            output.append(styled(text, run: run, signature: signature))
        }

        return output.length > 0 ? output : plain(source)
    }

    static func copyToPasteboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
    }

    private static func plain(_ text: String) -> NSAttributedString {
        NSAttributedString(string: text, attributes: baseAttributes(size: 13, weight: .regular))
    }

    private static func styled(
        _ text: String,
        run: AttributedString.Runs.Run,
        signature: BlockSignature
    ) -> NSAttributedString {
        var attributes = baseAttributes(
            size: signature.fontSize,
            weight: signature.fontWeight
        )

        if signature.isCodeBlock || run.inlinePresentationIntent?.contains(.code) == true {
            attributes[.font] = NSFont.monospacedSystemFont(
                ofSize: signature.isCodeBlock ? 12.5 : 12,
                weight: .regular
            )
            attributes[.backgroundColor] = CodexTheme.nsCodeBg
        }

        if let inline = run.inlinePresentationIntent {
            if inline.contains(.stronglyEmphasized) {
                attributes[.font] = NSFont.systemFont(ofSize: signature.fontSize, weight: .semibold)
            }
            if inline.contains(.emphasized) {
                let font = (attributes[.font] as? NSFont) ?? NSFont.systemFont(ofSize: signature.fontSize)
                attributes[.font] = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask)
            }
            if inline.contains(.strikethrough) {
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
            }
        }

        if let link = run.link {
            attributes[.link] = link
            attributes[.foregroundColor] = CodexTheme.nsAccent
            attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
        }

        if signature.isBlockQuote {
            attributes[.foregroundColor] = CodexTheme.nsTextSecondary
        }

        return NSAttributedString(string: text, attributes: attributes)
    }

    private static func baseAttributes(size: CGFloat, weight: NSFont.Weight) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3
        paragraph.paragraphSpacing = 2
        return [
            .font: NSFont.systemFont(ofSize: size, weight: weight),
            .foregroundColor: CodexTheme.nsTextPrimary,
            .paragraphStyle: paragraph,
        ]
    }
}

private struct BlockSignature: Equatable {
    var headerLevel: Int?
    var listOrdinal: Int?
    var orderedList = false
    var codeBlock = false
    var blockQuote = false
    var tableColumn: Int?
    var tableHeader = false
    var identity: Int = 0

    var isCodeBlock: Bool { codeBlock }
    var isBlockQuote: Bool { blockQuote }
    var isTableCell: Bool { tableColumn != nil }

    var fontSize: CGFloat {
        switch headerLevel {
        case 1: return 18
        case 2: return 15
        case 3: return 13
        default: return codeBlock ? 12.5 : 13
        }
    }

    var fontWeight: NSFont.Weight {
        if tableHeader { return .semibold }
        return headerLevel == nil ? .regular : .semibold
    }

    static func == (lhs: BlockSignature, rhs: BlockSignature) -> Bool {
        lhs.identity == rhs.identity
            && lhs.headerLevel == rhs.headerLevel
            && lhs.listOrdinal == rhs.listOrdinal
            && lhs.orderedList == rhs.orderedList
            && lhs.codeBlock == rhs.codeBlock
            && lhs.blockQuote == rhs.blockQuote
            && lhs.isTableCell == rhs.isTableCell
            && lhs.tableHeader == rhs.tableHeader
    }

    init(intent: PresentationIntent?) {
        guard let intent else { return }
        for component in intent.components {
            identity = identity == 0 ? component.identity : identity
            switch component.kind {
            case .header(level: let level):
                headerLevel = level
                identity = component.identity
            case .paragraph:
                identity = component.identity
            case .codeBlock(_):
                codeBlock = true
                identity = component.identity
            case .blockQuote:
                blockQuote = true
            case .unorderedList:
                orderedList = false
            case .orderedList:
                orderedList = true
            case .listItem(ordinal: let ordinal):
                listOrdinal = ordinal
                identity = component.identity
            case .tableCell(columnIndex: let column):
                tableColumn = column
            case .tableHeaderRow:
                tableHeader = true
                identity = component.identity
            case .tableRow:
                identity = component.identity
            default:
                break
            }
        }
    }

    func leadingPrefix(previous: BlockSignature?) -> String? {
        if let ordinal = listOrdinal {
            return orderedList ? "\(ordinal). " : "• "
        }
        if blockQuote, previous?.blockQuote != true {
            return ""
        }
        return nil
    }

    func needsParagraphGap(after previous: BlockSignature?) -> Bool {
        guard let previous else { return false }
        if listOrdinal != nil, previous.listOrdinal != nil { return false }
        if tableColumn != nil, previous.tableColumn != nil { return false }
        return true
    }
}
