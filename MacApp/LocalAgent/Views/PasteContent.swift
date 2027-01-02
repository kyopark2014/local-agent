import AppKit

/// Decides what ⌘V in the chat window should attach.
enum PasteContent {
    case imageFiles([URL])
    case image(NSImage)

    private static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp"]

    /// `characters(byApplyingModifiers: .command)` is "v" under the Korean input source too,
    /// where `charactersIgnoringModifiers` reports "ㅍ".
    static func isPasteShortcut(_ event: NSEvent) -> Bool {
        event.modifierFlags.contains(.command)
            && event.characters(byApplyingModifiers: .command)?.lowercased() == "v"
    }

    /// Nil leaves the paste to the text field.
    static func read(_ pasteboard: NSPasteboard) -> PasteContent? {
        // Files copied in Finder also carry their name and icon: attach the file, not the icon.
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
           !urls.isEmpty {
            let images = urls.filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            return images.isEmpty ? nil : .imageFiles(images)
        }
        // Text copied from documents often has a picture of itself too: paste the text.
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !text.isEmpty, !(text.hasPrefix("http") && !text.contains(where: \.isWhitespace)) {
            return nil
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                return .image(image)
            }
        }
        return (pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage)
            .map(PasteContent.image)
    }
}
