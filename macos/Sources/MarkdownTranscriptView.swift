import AppKit
import Foundation
import OSLog
import WebKit

private let markdownWebLogger = Logger(
    subsystem: "io.github.pdeathlok.codex-watchmate",
    category: "markdown-web"
)

struct MarkdownTranscriptEntry: Codable, Equatable {
    let role: String
    let content: String
}

final class MarkdownTranscriptView: NSView, WKNavigationDelegate {
    private let webView: WKWebView
    private var isReady = false
    private var pendingPayload = "W10="
    private var pendingAssistantUpdate: (content: String, isStreaming: Bool)?

    override init(frame frameRect: NSRect) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        webView = WKWebView(frame: .zero, configuration: configuration)
        super.init(frame: frameRect)

        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.underPageBackgroundColor = .clear
        webView.setAccessibilityLabel("咩咩与 Codex 的 Markdown 对话")
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        loadRenderer()
    }

    required init?(coder: NSCoder) {
        nil
    }

    func render(_ entries: [MarkdownTranscriptEntry]) {
        do {
            pendingPayload = try JSONEncoder().encode(entries).base64EncodedString()
            pendingAssistantUpdate = nil
            applyPendingPayload()
        } catch {
            markdownWebLogger.error("Unable to encode transcript: \(error.localizedDescription, privacy: .public)")
        }
    }

    func updateLastAssistant(content: String, isStreaming: Bool) {
        pendingAssistantUpdate = (content, isStreaming)
        applyPendingAssistantUpdate()
    }

    private func loadRenderer() {
        guard let pageURL = Bundle.main.url(
            forResource: "chat",
            withExtension: "html",
            subdirectory: "Markdown"
        ) else {
            markdownWebLogger.error("Markdown renderer page is missing")
            webView.loadHTMLString(
                "<html><body style='font:13px -apple-system;color:#d33'>Markdown 渲染资源缺失</body></html>",
                baseURL: nil
            )
            return
        }
        webView.loadFileURL(
            pageURL,
            allowingReadAccessTo: pageURL.deletingLastPathComponent()
        )
    }

    private func applyPendingPayload() {
        guard isReady else { return }
        let script = """
        window.codexWatchmateRender(
          JSON.parse(new TextDecoder().decode(
            Uint8Array.from(atob('\(pendingPayload)'), character => character.charCodeAt(0))
          ))
        );
        """
        webView.evaluateJavaScript(script) { _, error in
            if let error {
                markdownWebLogger.error(
                    "Markdown render failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    private func applyPendingAssistantUpdate() {
        guard isReady, let update = pendingAssistantUpdate else { return }
        let payload = Data(update.content.utf8).base64EncodedString()
        let script = """
        window.codexWatchmateUpdateLastAssistant(
          new TextDecoder().decode(
            Uint8Array.from(atob('\(payload)'), character => character.charCodeAt(0))
          ),
          \(update.isStreaming ? "true" : "false")
        );
        """
        webView.evaluateJavaScript(script) { _, error in
            if let error {
                markdownWebLogger.error(
                    "Streaming Markdown update failed: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        applyPendingPayload()
        applyPendingAssistantUpdate()
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }

        if navigationAction.navigationType == .linkActivated {
            if let scheme = url.scheme?.lowercased(),
               ["https", "http", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }

        if url.isFileURL || url.absoluteString == "about:blank" {
            decisionHandler(.allow)
        } else {
            decisionHandler(.cancel)
        }
    }
}
