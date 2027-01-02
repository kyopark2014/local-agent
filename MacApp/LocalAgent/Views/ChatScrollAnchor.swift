import SwiftUI

/// Keeps the chat pinned to the bottom while a reply grows, in the same layout pass,
/// so the text does not jump after each update. A reader who scrolled up stays put.
struct ChatScrollAnchor: ViewModifier {
    let streaming: Bool

    static var pinsNatively: Bool {
        if #available(macOS 15.0, *) { return true }
        return false
    }

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *) {
            content.modifier(PinWhileAtBottom(streaming: streaming))
        } else {
            content
        }
    }
}

@available(macOS 15.0, *)
private struct PinWhileAtBottom: ViewModifier {
    let streaming: Bool
    @State private var atBottom = true

    private struct Position: Equatable {
        var offset: CGFloat
        var content: CGFloat
        var container: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            .defaultScrollAnchor(streaming && atBottom ? .bottom : .top, for: .sizeChanges)
            // Short conversations stay at the top.
            .defaultScrollAnchor(.top, for: .alignment)
            .onScrollGeometryChange(for: Position.self) { geometry in
                Position(
                    offset: geometry.contentOffset.y,
                    content: geometry.contentSize.height,
                    container: geometry.containerSize.height
                )
            } action: { old, new in
                let isNearBottom = new.content - new.container - new.offset < 40
                // Only a move by itself is the reader scrolling; growth is the reply.
                if isNearBottom {
                    atBottom = true
                } else if new.offset < old.offset {
                    atBottom = false
                }
            }
    }
}
