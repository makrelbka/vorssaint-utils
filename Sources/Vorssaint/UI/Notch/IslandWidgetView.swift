// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import SwiftUI
import WebKit

struct IslandWidgetView: View {
    let widget: IslandWidget
    let size: CGSize
    var onSize: ((CGFloat?, CGFloat?) -> Void)?

    init(widget: IslandWidget, size: CGSize, onSize: ((CGFloat?, CGFloat?) -> Void)? = nil) {
        self.widget = widget
        self.size = size
        self.onSize = onSize
    }

    var body: some View {
        Group {
            if widget.isBundled, widget.id == "vpn", widget.provider == "vpn" {
                VPNDashboard()
            } else if let page = WidgetPage(widget) {
                WebPanel(page: page, title: widget.title, onSize: onSize)
                    .id(page)
                    .id(widget.id) // Separate stores even if two widgets share a URL.
            } else {
                Label("Widget unavailable", systemImage: "exclamationmark.triangle")
            }
        }
        .frame(width: size.width, height: size.height)
        .background(.black)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private enum WidgetPage: Hashable {
    case web(URL, bundled: Bool)
    case html(URL)

    init?(_ widget: IslandWidget) {
        if let address = widget.url, let url = URL(string: address),
           IslandWidget.allows(url, bundled: widget.isBundled) {
            self = .web(url, bundled: widget.isBundled)
        } else if let name = widget.html {
            self = .html(widget.directory.appending(path: name))
        } else {
            return nil
        }
    }

    func allows(_ url: URL?, mainFrame: Bool) -> Bool {
        guard let url else { return false }
        switch self {
        case .html:
            return url.absoluteString == (mainFrame ? "about:blank" : "about:srcdoc")
        case let .web(home, bundled):
            // No implicit/explicit default-port distinction within one origin.
            return mainFrame && IslandWidget.allows(url, bundled: bundled)
                && home.scheme?.lowercased() == url.scheme?.lowercased()
                && home.host()?.lowercased() == url.host()?.lowercased()
                && (home.port ?? defaultPort(home)) == (url.port ?? defaultPort(url))
        }
    }

    private func defaultPort(_ url: URL) -> Int { url.scheme?.lowercased() == "https" ? 443 : 80 }

    /// Read only the manifest's regular file. WebKit never receives a file URL or a read grant.
    static func document(at url: URL) async throws -> String {
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= IslandWidget.maxHTMLBytes,
              let data = try file.read(upToCount: IslandWidget.maxHTMLBytes + 1),
              data.count <= IslandWidget.maxHTMLBytes,
              let html = String(data: data, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }

        // srcdoc inherits this document's policy. Without allow-same-origin the child
        // cannot change the sandbox, inspect the parent or gain a persistent origin.
        let source = html.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
        return """
        <!doctype html><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; form-action 'none'; base-uri 'none'; connect-src 'none'">
        <style>body{margin:0;background:black}iframe{display:block;width:100vw;height:100vh;border:0}</style>
        <iframe sandbox="allow-scripts" srcdoc="\(source)"></iframe>
        """
    }
}

private struct WebPanel: View {
    let page: WidgetPage
    let title: String
    let onSize: ((CGFloat?, CGFloat?) -> Void)?
    @State private var unavailable = false

    var body: some View {
        Dashboard(page: page, unavailable: $unavailable, onSize: onSize)
            .overlay {
                if unavailable {
                    Label("\(title) unavailable · Retrying…", systemImage: "arrow.clockwise")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                }
            }
    }
}

private struct Dashboard: NSViewRepresentable {
    let page: WidgetPage
    @Binding var unavailable: Bool
    let onSize: ((CGFloat?, CGFloat?) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(page: page, unavailable: $unavailable, onSize: onSize) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.add(context.coordinator, name: "piIslandSize")
        configuration.userContentController.addUserScript(WKUserScript(
            source: Self.sizeScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        if case .html = page {
            // WebRTC's ICE traffic is not covered by CSP connect-src.
            configuration.userContentController.addUserScript(WKUserScript(source: """
                for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection']) {
                    Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false });
                }
                """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        }
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.appearance = NSAppearance(named: .darkAqua)
        view.underPageBackgroundColor = .black
        view.unregisterDraggedTypes()
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        context.coordinator.load(view)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.loading?.cancel()
        view.configuration.userContentController.removeScriptMessageHandler(forName: "piIslandSize")
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
    }

    private static let sizeScript = """
    (function() {
      if (window.__piIslandSizeInstalled) return;
      window.__piIslandSizeInstalled = true;
      let pending = false;
      let lastHeight = -1;
      let lastWidth = -1;
      function report() {
        const body = document.body;
        if (!body) return;
        const meta = document.querySelector('meta[name="pi-island-width"]');
        const metaWidth = meta ? Number(meta.content) : NaN;
        const width = Number.isFinite(metaWidth) && metaWidth > 0 ? Math.ceil(metaWidth) : -1;
        const style = getComputedStyle(body);
        const margin = (parseFloat(style.marginTop) || 0) + (parseFloat(style.marginBottom) || 0);
        const height = Math.ceil(Math.max(body.scrollHeight, body.getBoundingClientRect().height) + margin);
        if (!Number.isFinite(height) || height <= 0) return;
        if (height === lastHeight && width === lastWidth) return;
        lastHeight = height;
        lastWidth = width;
        window.webkit.messageHandlers.piIslandSize.postMessage({height: height, width: width > 0 ? width : null});
      }
      function schedule() {
        if (pending) return;
        pending = true;
        requestAnimationFrame(() => { pending = false; report(); });
      }
      window.__piIslandReportSize = schedule;
      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', schedule);
      else schedule();
      window.addEventListener('load', schedule);
      window.addEventListener('resize', schedule);
      if (document.body) {
        new ResizeObserver(schedule).observe(document.body);
        new MutationObserver(schedule).observe(document.body, {subtree: true, childList: true, characterData: true, attributes: true});
      }
      setTimeout(schedule, 250);
      setTimeout(schedule, 1000);
    })();
    """

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
        let page: WidgetPage
        let unavailable: Binding<Bool>
        let onSize: ((CGFloat?, CGFloat?) -> Void)?
        var loading: Task<Void, Never>?
        private var configured = false
        private var lastHeight: CGFloat?
        private var lastWidth: CGFloat?
        private static var filters: [String: WKContentRuleList] = [:]

        init(page: WidgetPage, unavailable: Binding<Bool>, onSize: ((CGFloat?, CGFloat?) -> Void)? = nil) {
            self.page = page
            self.unavailable = unavailable
            self.onSize = onSize
        }

        nonisolated func userContentController(_ userContentController: WKUserContentController,
                                               didReceive message: WKScriptMessage) {
            guard message.name == "piIslandSize", let body = message.body as? [String: Any] else { return }
            let height = (body["height"] as? NSNumber)?.doubleValue
            let width = (body["width"] as? NSNumber)?.doubleValue
            Task { @MainActor [weak self] in self?.receive(height: height, width: width) }
        }

        private func receive(height: Double?, width: Double?) {
            var changed = false
            if let height, height.isFinite, height > 0 {
                let rounded = ceil(CGFloat(height))
                if lastHeight != rounded { lastHeight = rounded; changed = true }
            }
            if let width, width.isFinite, width > 0 {
                let rounded = ceil(CGFloat(width))
                if lastWidth != rounded { lastWidth = rounded; changed = true }
            }
            guard changed else { return }
            onSize?(lastHeight, lastWidth)
        }

        // Navigation delegates do not see subresource loads. Install these rules before
        // the first load, including for loopback pages on other ports.
        private func configure(_ view: WKWebView) async throws {
            let key: String, rules: String
            switch page {
            case .web(_, bundled: true): return
            case .web(_, bundled: false):
                key = "IslandWidget.NoCollector"
                rules = #"[{"trigger":{"url-filter":"^http://[^/]*:18741/"},"action":{"type":"block"}}]"#
            case .html:
                key = "IslandWidget.Offline"
                rules = #"""
                [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
                 {"trigger":{"url-filter":"^about:"},"action":{"type":"ignore-previous-rules"}},
                 {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}}]
                """#
            }
            if Self.filters[key] == nil {
                Self.filters[key] = try await WKContentRuleListStore.default()
                    .compileContentRuleList(forIdentifier: key, encodedContentRuleList: rules)
            }
            guard let filter = Self.filters[key] else { throw CocoaError(.fileReadUnknown) }
            view.configuration.userContentController.add(filter)
        }

        func load(_ view: WKWebView) {
            loading?.cancel()
            loading = Task { [weak view] in
                do {
                    if unavailable.wrappedValue { try await Task.sleep(for: .seconds(5)) }
                    guard let view else { return }
                    if !configured {
                        try await configure(view)
                        configured = true
                    }
                    try Task.checkCancellation()
                    switch page {
                    case let .web(url, _):
                        view.load(URLRequest(url: url))
                    case let .html(url):
                        let html = try await WidgetPage.document(at: url)
                        try Task.checkCancellation()
                        view.loadHTMLString(html, baseURL: nil)
                    }
                } catch {
                    if !Task.isCancelled, let view { reconnect(view) }
                }
            }
        }

        func webView(_ view: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                     initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping @MainActor ([URL]?) -> Void) {
            completionHandler(nil)
        }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let frame = action.targetFrame else { return .cancel }
            guard page.allows(action.request.url, mainFrame: frame.isMainFrame) else {
                if frame.isMainFrame, view.isLoading, action.navigationType == .other { reconnect(view) }
                return .cancel
            }
            return .allow
        }

        func webView(_ view: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
            guard !page.allows(view.url, mainFrame: true) else { return }
            view.stopLoading()
            reconnect(view)
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard page.allows(response.response.url, mainFrame: response.isForMainFrame) else {
                if response.isForMainFrame { reconnect(view) }
                return .cancel
            }
            if case .web = page {
                guard let http = response.response as? HTTPURLResponse, http.statusCode == 200,
                      http.mimeType == "text/html" else {
                    reconnect(view)
                    return .cancel
                }
            }
            return .allow
        }

        func webView(_ view: WKWebView, didFinish navigation: WKNavigation!) {
            unavailable.wrappedValue = false
            view.evaluateJavaScript("window.__piIslandReportSize && window.__piIslandReportSize()", completionHandler: nil)
        }

        func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { reconnect(view) }
        }

        func webView(_ view: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if (error as? URLError)?.code != .cancelled { reconnect(view) }
        }

        func webViewWebContentProcessDidTerminate(_ view: WKWebView) { reconnect(view) }

        private func reconnect(_ view: WKWebView) {
            unavailable.wrappedValue = true
            load(view)
        }
    }
}
