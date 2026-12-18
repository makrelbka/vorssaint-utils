// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import SwiftUI
import WebKit

struct IslandWidgetView: View {
    let widget: IslandWidget
    let size: CGSize

    var body: some View {
        Group {
            if widget.isBundled, widget.id == "vpn", widget.provider == "vpn" {
                VPNDashboard()
            } else if let page = WidgetPage(widget) {
                WebPanel(page: page, title: widget.title)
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
    @State private var unavailable = false

    var body: some View {
        Dashboard(page: page, unavailable: $unavailable)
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

    func makeCoordinator() -> Coordinator { Coordinator(page: page, unavailable: $unavailable) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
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
        view.navigationDelegate = nil
        view.uiDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        let page: WidgetPage
        let unavailable: Binding<Bool>
        var loading: Task<Void, Never>?
        private var configured = false
        private static var filters: [String: WKContentRuleList] = [:]

        init(page: WidgetPage, unavailable: Binding<Bool>) {
            self.page = page
            self.unavailable = unavailable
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

// The VPN feed never enters WebKit. Only the bundled provider can start this task.
private struct VPNDashboard: View {
    private struct Sample: Decodable {
        struct Payload: Decodable { let vpn: Reading? }
        struct Reading: Decodable {
            let connected: Bool?
            let fresh: Bool?
            let age_s: Double?
            let country: String?
            let latency_ms: Double?
        }
        let t: TimeInterval
        let data: Payload?
    }

    private final class LocalOnly: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    @State private var history: [Sample]?
    @State private var offline = false

    var body: some View {
        let now = Date().timeIntervalSince1970
        let last = history?.max { $0.t < $1.t }
        let vpn = last?.data?.vpn
        let elapsed = now - (last?.t ?? 0)
        let current = !offline && (0..<30).contains(elapsed) && vpn?.fresh == true
        let connected = current ? vpn?.connected : nil
        let color: Color = connected == true ? .mint : connected == false ? .orange : .secondary
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("VPN", systemImage: "shield.lefthalf.filled").font(.headline)
                Spacer()
                if offline {
                    Text("Collector offline")
                } else if history == nil {
                    Text("Loading…")
                } else if let connected {
                    Text(connected ? "Connected" : "Disconnected").foregroundStyle(color)
                } else {
                    Text(vpn == nil ? "No VPN data" : "Stale data")
                }
            }
            HStack {
                metric("Country", connected == true ? vpn?.country ?? "—" : "—")
                metric("Latency", connected == true ? measurement(vpn?.latency_ms, "ms") : "—")
                metric("Sample age", measurement(vpn?.age_s.map { $0 + elapsed }, "s"))
            }
            HStack {
                Text("Latency · Last hour")
                Spacer()
                Label("Disconnected", systemImage: "circle.fill").foregroundStyle(.orange)
            }
            .font(.caption)
            timeline(history ?? [], now: now)
        }
        .monospacedDigit()
        .padding(16)
        .task { await monitor() }
    }

    private func measurement(_ value: Double?, _ unit: String) -> String {
        guard let value, value >= 0 else { return "—" }
        return "\(value.formatted(.number.precision(.fractionLength(0)))) \(unit)"
    }

    private func metric(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeline(_ samples: [Sample], now: TimeInterval) -> some View {
        Canvas { context, size in
            let peak = max(1, samples.lazy.compactMap { $0.data?.vpn?.latency_ms }.max() ?? 1)
            let width = max(1, size.width / 360)
            for sample in samples {
                let age = now - sample.t
                guard (0..<3600).contains(age), let vpn = sample.data?.vpn,
                      vpn.fresh == true, let connected = vpn.connected else { continue }
                let x = size.width * (1 - age / 3600)
                let height = connected ? max(2, size.height * (vpn.latency_ms ?? 0) / peak) : 4
                let bar = CGRect(x: x - width, y: size.height - height, width: width, height: height)
                context.fill(Path(bar), with: .color(connected ? .mint : .orange))
            }
        }
        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
        .accessibilityLabel("VPN latency and disconnections over the last hour")
    }

    private func monitor() async {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 5
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        while !Task.isCancelled {
            do {
                history = try await Self.fetch(session)
                offline = false
            } catch {
                guard !Task.isCancelled else { return }
                history = nil
                offline = true
            }
            try? await Task.sleep(for: .seconds(10))
        }
    }

    nonisolated private static func fetch(_ session: URLSession) async throws -> [Sample] {
        let url = URL(string: "http://127.0.0.1:18741/history?hours=1")!
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode([Sample].self, from: data)
    }
}
