import SwiftUI

/// Selectable Markdown renderer. Native NSTextView so results can be copied with right-click.
struct MarkdownText: View {
    let content: String

    var body: some View {
        SelectableMarkdownText(content: content)
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}
