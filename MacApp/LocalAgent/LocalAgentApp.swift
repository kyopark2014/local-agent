import SwiftUI

@main
struct LocalAgentApp: App {
    @StateObject private var appState = AppState()

    var body: some Scene {
        WindowGroup("Seyeon") {
            GeometryReader { proxy in
                let scale = appState.uiScale
                RootView()
                    .environmentObject(appState)
                    .preferredColorScheme(appState.appearance.colorScheme)
                    .id(appState.appearance)
                    .frame(
                        width: proxy.size.width / scale,
                        height: proxy.size.height / scale
                    )
                    .modifier(ConditionalScaleEffect(scale: scale))
                    .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            }
            .frame(minWidth: 960, minHeight: 640)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Task") {
                    Task { await appState.createTask() }
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            CommandGroup(after: .sidebar) {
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
                .frame(width: 420, height: 360)
        }
    }
}

/// `scaleEffect` breaks native text selection; skip it at 100% zoom.
private struct ConditionalScaleEffect: ViewModifier {
    let scale: Double

    func body(content: Content) -> some View {
        if abs(scale - 1) < 0.001 {
            content
        } else {
            content.scaleEffect(scale, anchor: .topLeading)
        }
    }
}
