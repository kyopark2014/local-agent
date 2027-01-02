import AppKit
import SwiftUI
import WebKit

/// Shows the UI of an MCP App tool result inside the conversation.
///
/// The app HTML runs in a sandboxed iframe (opaque origin) under a CSP built from
/// what its resource declares. The outer page only relays JSON-RPC messages; the
/// host side of the protocol is handled here.
struct McpAppView: View {
    let app: McpApp
    /// Keeps the measured height when the bubble is rebuilt.
    let heightKey: String

    @State private var resource: McpAppResource?
    @State private var errorText: String?
    @State private var height: CGFloat?

    private static var lastHeights: [String: CGFloat] = [:]
    private static let placeholderHeight: CGFloat = 160

    private var shownHeight: CGFloat {
        height ?? Self.lastHeights[heightKey] ?? Self.placeholderHeight
    }

    var body: some View {
        Group {
            if let errorText {
                Text("앱 화면을 불러오지 못했습니다: \(errorText)")
                    .font(.ui(12))
                    .foregroundStyle(CodexTheme.textMuted)
            } else if let resource {
                McpAppWebView(app: app, resource: resource) { newHeight in
                    Self.lastHeights[heightKey] = newHeight
                    height = newHeight
                }
                .frame(height: shownHeight)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(CodexTheme.border, lineWidth: shownHeight > 0 ? 1 : 0)
                )
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: shownHeight)
            }
        }
        .task {
            guard resource == nil else { return }
            do {
                resource = try await APIClient.shared.mcpAppResource(
                    server: app.mcpServer, uri: app.resourceUri
                )
            } catch {
                errorText = error.localizedDescription
            }
        }
    }
}

/// Passes vertical scrolling on to the conversation unless the app itself has to scroll.
final class McpAppScrollWebView: WKWebView {
    var scrollsItself = false

    override func scrollWheel(with event: NSEvent) {
        if !scrollsItself, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}

struct McpAppWebView: NSViewRepresentable {
    let app: McpApp
    let resource: McpAppResource
    let onHeight: (CGFloat) -> Void

    static let maxHeight: CGFloat = 720

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> McpAppScrollWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "host")
        let webView = McpAppScrollWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.pageZoom = CodexTheme.textScale
        context.coordinator.webView = webView
        webView.loadHTMLString(context.coordinator.hostPage(), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: McpAppScrollWebView, context: Context) {
        context.coordinator.parent = self
        if webView.pageZoom != CodexTheme.textScale {
            webView.pageZoom = CodexTheme.textScale
        }
    }

    static func dismantleNSView(_ webView: McpAppScrollWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "host")
        webView.stopLoading()
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        var parent: McpAppWebView
        weak var webView: McpAppScrollWebView?

        init(_ parent: McpAppWebView) { self.parent = parent }

        // MARK: Documents

        func hostPage() -> String {
            """
            <!doctype html><html><head><meta charset="utf-8">
            <style>html,body{margin:0;padding:0;height:100%;overflow:hidden}
            iframe{border:0;width:100%;height:100%;display:block}</style></head><body>
            <iframe id="app" sandbox="allow-scripts allow-forms allow-popups"></iframe>
            <script>
            const frame = document.getElementById("app");
            window.addEventListener("message", (e) => {
              if (e.source && e.source !== frame.contentWindow) return;
              if (e.data && e.data.jsonrpc === "2.0") {
                window.webkit.messageHandlers.host.postMessage(JSON.stringify(e.data));
              }
            });
            window.__send = (msg) => frame.contentWindow.postMessage(msg, "*");
            frame.srcdoc = \(scriptLiteral(appDocument()));
            </script></body></html>
            """
        }

        private func appDocument() -> String {
            var html = parent.resource.html
            let meta = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(policy())\">"
            if let head = html.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
                html.insert(contentsOf: meta, at: head.upperBound)
            } else {
                html = "<head>\(meta)</head>" + html
            }
            // Deliver the result inside the document too, in case the handshake is missed.
            var boot: [String: Any] = [:]
            boot["toolResult"] = parent.app.toolResult?.value
            boot["toolInput"] = parent.app.toolInput?.value
            let script = """
            <script>window.__MCP_HOST_BOOTSTRAP__ = \(scriptLiteral(boot));
            setTimeout(() => { const r = window.__MCP_HOST_BOOTSTRAP__.toolResult;
              if (r && typeof applyResult === "function") applyResult(r); }, 0);</script>
            """
            if let end = html.range(of: "</body>", options: [.backwards, .caseInsensitive]) {
                html.insert(contentsOf: script, at: end.lowerBound)
            } else {
                html += script
            }
            return html
        }

        /// Everything external is blocked except the origins the resource declared.
        private func policy() -> String {
            func origins(_ list: [String]?) -> String {
                (list ?? []).filter {
                    $0.range(of: "^(https|wss)://[^\\s;,'\"<>]+$", options: .regularExpression) != nil
                }.joined(separator: " ")
            }
            let csp = parent.resource.csp
            let res = origins(csp?.resourceDomains)
            let connect = origins(csp?.connectDomains)
            let frames = origins(csp?.frameDomains)
            return [
                "default-src 'none'",
                "script-src 'unsafe-inline' \(res)",
                "style-src 'unsafe-inline' \(res)",
                "img-src data: blob: \(res)",
                "font-src data: \(res)",
                "media-src data: blob: \(res)",
                "connect-src \(connect.isEmpty ? "'none'" : connect)",
                "frame-src \(frames.isEmpty ? "'none'" : frames)",
                "base-uri 'none'",
                "form-action 'none'",
            ].joined(separator: "; ")
        }

        /// JSON literal that is safe to place inside a <script> element.
        private func scriptLiteral(_ value: Any) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
                  let json = String(data: data, encoding: .utf8) else { return "null" }
            return json.replacingOccurrences(of: "<", with: "\\u003c")
        }

        // MARK: Protocol

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            // The app iframe can reach the handler directly; only the relay is trusted.
            guard message.frameInfo.isMainFrame,
                  let text = message.body as? String,
                  let msg = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let method = msg["method"] as? String
            else { return }
            let id = msg["id"]
            let params = msg["params"] as? [String: Any] ?? [:]

            switch method {
            case "ui/initialize":
                reply(id, result: [
                    "protocolVersion": "2026-01-26",
                    "hostCapabilities": ["openLinks": [:], "serverTools": [:], "logging": [:]],
                    "hostInfo": ["name": "Seyeon", "version": "1.0.0"],
                    "hostContext": hostContext(),
                ])
            case "ui/notifications/initialized":
                if let input = parent.app.toolInput?.value {
                    notify("ui/notifications/tool-input", params: ["arguments": input])
                }
                if let result = parent.app.toolResult?.value {
                    notify("ui/notifications/tool-result", params: result)
                }
            case "ui/notifications/size-changed":
                if let height = (params["height"] as? NSNumber)?.doubleValue {
                    resize(CGFloat(height))
                }
            case "tools/call":
                callTool(id, params: params)
            case "ui/open-link":
                let opened = (params["url"] as? String).map(open) ?? false
                reply(id, result: opened ? [:] : ["isError": true])
            case "ui/request-display-mode":
                reply(id, result: ["mode": "inline"])
            case "ui/update-model-context", "ui/message", "ping":
                reply(id, result: [:])
            default:
                reply(id, error: "Unsupported method: \(method)")
            }
        }

        private func hostContext() -> [String: Any] {
            let dark = CodexTheme.appearance == .dark
            return [
                "theme": dark ? "dark" : "light",
                "styles": ["variables": [
                    "--color-background-primary": dark ? "#181818" : "#ffffff",
                    "--color-background-secondary": dark ? "#242424" : "#f4f4f4",
                    "--color-text-primary": dark ? "#ececec" : "#0d0d0d",
                    "--color-text-secondary": dark ? "#afafaf" : "#5d5d5d",
                    "--color-border-primary": dark ? "#333333" : "#e6e6e6",
                    "--font-sans": "-apple-system, system-ui, sans-serif",
                ]],
                "platform": "desktop",
                "displayMode": "inline",
                "availableDisplayModes": ["inline"],
                "containerDimensions": [
                    "width": Int(webView?.bounds.width ?? 0),
                    "maxHeight": Int(McpAppWebView.maxHeight),
                ],
                "locale": Locale.current.identifier(.bcp47),
            ]
        }

        private func resize(_ cssHeight: CGFloat) {
            let wanted = cssHeight <= 16 ? 0 : (cssHeight * CodexTheme.textScale).rounded(.up)
            let cap = McpAppWebView.maxHeight * 1.25
            webView?.scrollsItself = wanted > cap
            parent.onHeight(min(wanted, cap))
        }

        private func callTool(_ id: Any?, params: [String: Any]) {
            let server = parent.app.mcpServer
            let name = params["name"] as? String ?? parent.app.tool
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            Task {
                do {
                    let result = try await APIClient.shared.mcpAppCallTool(
                        server: server, tool: name, arguments: arguments
                    )
                    reply(id, result: result)
                } catch {
                    reply(id, error: error.localizedDescription)
                }
            }
        }

        private func reply(_ id: Any?, result: Any) {
            guard let id else { return }
            send(["jsonrpc": "2.0", "id": id, "result": result])
        }

        private func reply(_ id: Any?, error: String) {
            guard let id else { return }
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": error]])
        }

        private func notify(_ method: String, params: Any) {
            send(["jsonrpc": "2.0", "method": method, "params": params])
        }

        private func send(_ message: [String: Any]) {
            webView?.evaluateJavaScript("window.__send(\(scriptLiteral(message)))")
        }

        // MARK: Navigation

        @discardableResult
        private func open(_ string: String) -> Bool {
            guard let url = URL(string: string), ["http", "https"].contains(url.scheme?.lowercased())
            else { return false }
            return NSWorkspace.shared.open(url)
        }

        /// The app never navigates away; clicked links open in the browser.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let url = action.request.url
            if url?.scheme == "about" {
                decisionHandler(.allow)
                return
            }
            if action.navigationType == .linkActivated, let url {
                open(url.absoluteString)
            }
            decisionHandler(.cancel)
        }

        /// target="_blank" links.
        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for action: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            if action.navigationType == .linkActivated, let url = action.request.url {
                open(url.absoluteString)
            }
            return nil
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            webView.loadHTMLString(hostPage(), baseURL: nil)
        }
    }
}
