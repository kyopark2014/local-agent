import AppKit
import SwiftUI

/// Background for a composer box: a click on its padding or border focuses the text field.
/// Sits behind the content, so the field and buttons keep their own clicks.
struct ClickToFocusBackground: View {
    let color: Color
    let focus: FocusState<Bool>.Binding

    var body: some View {
        color
            .contentShape(Rectangle())
            .onTapGesture {
                guard !focus.wrappedValue else { return }
                focus.wrappedValue = true
                // Focusing selects all the text, so typing would replace the draft.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return }
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                }
            }
    }
}
