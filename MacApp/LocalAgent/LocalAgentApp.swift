import SwiftUI

@main
struct LocalAgentApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Seyeon") {
            RootView()
                .environmentObject(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                // Rebuild on theme or text size changes; server lifecycle lives outside.
                .id("\(appState.appearance.rawValue)-\(appState.textScale)")
                .frame(minWidth: 820, minHeight: 600)
                .task { await appState.bootstrap() }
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

        Settings {
            AppSettingsView()
                .environmentObject(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                .frame(width: 460, height: 460)
        }
    }
}
