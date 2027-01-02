import AppKit
import SwiftUI

private let mainWindowID = "main"

/// Brings the main window back when the Dock icon is clicked after it was closed.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Not `hasVisibleWindows`: the Settings window alone would count as visible.
        let window = sender.windows.first {
            $0.identifier?.rawValue.hasPrefix(mainWindowID) == true
                && ($0.isVisible || $0.isMiniaturized)
        }
        if let window {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let openMainWindow {
            openMainWindow()
        } else {
            return true
        }
        return false
    }
}

/// Hands SwiftUI's `openWindow` action to the app delegate.
private struct ReopenHandler: ViewModifier {
    let appDelegate: AppDelegate
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear {
            appDelegate.openMainWindow = { openWindow(id: mainWindowID) }
        }
    }
}

@main
struct LocalAgentApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Seyeon", id: mainWindowID) {
            RootView()
                .environmentObject(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                // Rebuild on theme or text size changes; server lifecycle lives outside.
                .id("\(appState.appearance.rawValue)-\(appState.textScale)")
                .frame(minWidth: 820, minHeight: 600)
                .task { await appState.bootstrap() }
                .modifier(ReopenHandler(appDelegate: appDelegate))
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Task") {
                    appState.newTask()
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandGroup(after: .sidebar) {
                Button("Toggle Sidebar") {
                    appState.sidebarVisible.toggle()
                }
                .keyboardShortcut("b", modifiers: [.command])
                Button("Zoom In") {
                    appState.zoomIn()
                }
                .keyboardShortcut("=", modifiers: [.command])
                Button("Zoom In ") {
                    appState.zoomIn()
                }
                .keyboardShortcut("+", modifiers: [.command])
                Button("Zoom Out") {
                    appState.zoomOut()
                }
                .keyboardShortcut("-", modifiers: [.command])
                Button("Actual Size") {
                    appState.resetZoom()
                }
                .keyboardShortcut("0", modifiers: [.command])
            }
        }

        WindowGroup("Markdown", id: markdownWindowID, for: URL.self) { $url in
            if let url {
                MarkdownViewer(url: url)
                    .environmentObject(appState)
                    .preferredColorScheme(appState.appearance.colorScheme)
                    .id("\(url.path)-\(appState.appearance.rawValue)-\(appState.textScale)")
                    .frame(minWidth: 480, minHeight: 360)
            }
        }
        .defaultSize(width: 860, height: 760)

        Settings {
            AppSettingsView()
                .environmentObject(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                .frame(width: 460, height: 460)
        }
    }
}
