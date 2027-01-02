import AppKit
import SwiftUI
import WebKit

/// A ```mermaid block drawn as a diagram. The source stays available, and is
/// shown instead when mermaid cannot draw it.
struct MermaidView: View {
    let code: String

    @State private var height: CGFloat?
    @State private var errorText: String?
    @State private var showCode = false
    @State private var copied = false
    @State private var exporter = MermaidExporter()

    private static var lastHeights: [String: CGFloat] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                if let errorText {
                    Text("diagram 그리기 실패")
                        .help(errorText)
                }
                Spacer()
                if errorText == nil {
                    Button(showCode ? "그림 보기" : "코드 보기") { showCode.toggle() }
                }
                // Copies what is on screen: the picture, or the source.
                Button(copied ? "복사됨" : "복사") {
                    Task {
                        if showCode || errorText != nil {
                            MarkdownAttributedString.copyToPasteboard(code)
                        } else if !(await exporter.copyImage()) {
                            return
                        }
                        copied = true
                        try? await Task.sleep(for: .seconds(1.2))
                        copied = false
                    }
                }
                .help(showCode || errorText != nil ? "코드 복사" : "그림 복사")
            }
            .buttonStyle(.plain)
            .font(.ui(11))
            .foregroundStyle(CodexTheme.textMuted)
            .padding(.horizontal, 12)
            .padding(.top, 8)

            if showCode || errorText != nil {
                ScrollView(.horizontal) {
                    Text(code)
                        .font(.ui(12.5, design: .monospaced))
                        .foregroundStyle(CodexTheme.textPrimary)
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(12)
                }
            } else {
                MermaidWebView(code: code, exporter: exporter) { result in
                    switch result {
                    case .success(let value):
                        Self.lastHeights[code] = value
                        height = value
                    case .failure(let error):
                        errorText = error.message
                    }
                }
                .frame(height: height ?? Self.lastHeights[code] ?? 160)
                .padding(8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CodexTheme.codeBg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(CodexTheme.border))
    }
}

struct MermaidError: Error { let message: String }

/// Turns the drawn diagram into a PNG.
@MainActor
final class MermaidExporter {
    weak var webView: WKWebView?

    func copyImage(to pasteboard: NSPasteboard = .general) async -> Bool {
        guard let png = await png() else { return false }
        pasteboard.clearContents()
        return pasteboard.setData(png, forType: .png)
    }

    /// Goes through PDF so the picture stays sharp at twice the diagram's own
    /// size, even when it is shown smaller to fit the column.
    private func png() async -> Data? {
        guard let webView,
              let values = try? await webView.evaluateJavaScript("""
                  (() => { const el = document.querySelector("#out svg");
                    const r = el.getBoundingClientRect();
                    return [r.x, r.y, r.width, r.height, el.viewBox.baseVal.width]; })()
                  """) as? [Double],
              values.count == 5, values[2] > 0, values[3] > 0
        else { return nil }
        let margin = 12.0
        let configuration = WKPDFConfiguration()
        configuration.rect = CGRect(x: values[0], y: values[1], width: values[2], height: values[3])
        guard let data = try? await webView.pdf(configuration: configuration),
              let provider = CGDataProvider(data: data as CFData),
              let page = CGPDFDocument(provider)?.page(at: 1)
        else { return nil }

        let box = page.getBoxRect(.mediaBox)
        let scale = min(2 * max(1, values[4] / values[2]), 8000 / max(box.width, box.height))
        let width = Int(((box.width + margin * 2) * scale).rounded())
        let height = Int(((box.height + margin * 2) * scale).rounded())
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        // Opaque, so the lines stay visible wherever it is pasted.
        let gray = CodexTheme.appearance == .dark ? 0.094 : 1.0
        context.setFillColor(CGColor(srgbRed: gray, green: gray, blue: gray, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: margin - box.minX, y: margin - box.minY)
        context.drawPDFPage(page)
        guard let image = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

private struct MermaidWebView: NSViewRepresentable {
    let code: String
    let exporter: MermaidExporter
    let onResult: (Result<CGFloat, MermaidError>) -> Void

    /// Read once. Bundled in the app; a development build reads it from the repo.
    private static let library: String? = {
        let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js")
            ?? PythonProcessManager.projectRoot
            .appendingPathComponent("MacApp/LocalAgent/Resources/mermaid.min.js")
        return try? String(contentsOf: url, encoding: .utf8)
    }()

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> McpAppScrollWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "host")
        if let library = Self.library {
            configuration.userContentController.addUserScript(
                WKUserScript(source: library, injectionTime: .atDocumentStart, forMainFrameOnly: true)
            )
        }
        let webView = McpAppScrollWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        exporter.webView = webView
        webView.underPageBackgroundColor = .clear
        webView.setValue(false, forKey: "drawsBackground")
        webView.loadHTMLString(page(), baseURL: nil)
        return webView
    }

    func updateNSView(_ webView: McpAppScrollWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleNSView(_ webView: McpAppScrollWebView, coordinator: Coordinator) {
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "host")
        webView.stopLoading()
    }

    /// Same settings as the agent-skills web chat.
    private func page() -> String {
        let data = (try? JSONSerialization.data(withJSONObject: code, options: .fragmentsAllowed)) ?? Data()
        let source = (String(data: data, encoding: .utf8) ?? "\"\"")
            .replacingOccurrences(of: "<", with: "\\u003c")
        let theme = CodexTheme.appearance == .dark ? "classic-dark" : "classic"
        let fontSize = Int((14 * CodexTheme.textScale).rounded())
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:">
        <style>html,body{margin:0;padding:0;background:transparent;overflow:hidden}
        #out svg{display:block;margin:0 auto;max-width:100%;height:auto}</style></head><body>
        <div id="out"></div>
        <script>
        const post = (m) => window.webkit.messageHandlers.host.postMessage(m);
        (async () => {
          try {
            const font = '-apple-system, system-ui, sans-serif';
            const narrow = { useMaxWidth: false };
            mermaid.initialize({
              startOnLoad: false, securityLevel: "strict", theme: "\(theme)", fontFamily: font,
              themeVariables: { fontFamily: font, fontSize: "\(fontSize)px" },
              flowchart: { useMaxWidth: false, padding: 12, nodeSpacing: 36, rankSpacing: 36 },
              sequence: narrow, class: narrow, state: narrow, er: narrow, gantt: narrow
            });
            const { svg } = await mermaid.render("diagram", \(source));
            const out = document.getElementById("out");
            out.innerHTML = svg;
            const el = out.querySelector("svg");
            const box = el.viewBox.baseVal;
            if (box && box.width > 0) {
              el.setAttribute("width", Math.ceil(box.width));
              el.setAttribute("height", Math.ceil(box.height));
              el.style.maxWidth = "100%";
              el.style.height = "auto";
            }
            new ResizeObserver(() => post({ height: Math.ceil(out.getBoundingClientRect().height) })).observe(out);
          } catch (err) {
            post({ error: String((err && err.message) || err) });
          }
        })();
        </script></body></html>
        """
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var parent: MermaidWebView
        init(_ parent: MermaidWebView) { self.parent = parent }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if let error = body["error"] as? String {
                parent.onResult(.failure(MermaidError(message: error)))
            } else if let height = (body["height"] as? NSNumber)?.doubleValue, height > 0 {
                parent.onResult(.success(CGFloat(height)))
            }
        }

        /// Links inside a diagram do not navigate.
        func webView(
            _ webView: WKWebView,
            decidePolicyFor action: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(action.request.url?.scheme == "about" ? .allow : .cancel)
        }
    }
}
