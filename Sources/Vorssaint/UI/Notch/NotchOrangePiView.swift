// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import WebKit

struct NotchOrangePiView: View {
    let size: CGSize
    @State private var unavailable = false

    var body: some View {
        Dashboard(unavailable: $unavailable)
            .frame(width: size.width, height: size.height)
            .overlay {
                if unavailable {
                    Label("Orange Pi · 127.0.0.1:18741", systemImage: "network.slash")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.black)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// The collector serves its own graphs, period selector and refresh loop.
/// Keep WebKit alive only while the island (or its settings preview) shows this page.
private struct Dashboard: NSViewRepresentable {
    static let home = URL(string: "http://127.0.0.1:18741/")!
    @Binding var unavailable: Bool

    func makeCoordinator() -> Coordinator { Coordinator(unavailable: $unavailable) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.appearance = NSAppearance(named: .darkAqua)
        view.underPageBackgroundColor = .black
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: Self.home))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.retry?.cancel()
        view.navigationDelegate = nil
        view.stopLoading()
    }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let unavailable: Binding<Bool>
        var retry: Task<Void, Never>?

        init(unavailable: Binding<Bool>) { self.unavailable = unavailable }

        func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard action.targetFrame?.isMainFrame == true, action.request.url == Dashboard.home else { return .cancel }
            return .allow
        }

        func webView(_ view: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
            guard let http = response.response as? HTTPURLResponse, http.statusCode == 200,
                  http.url == Dashboard.home, http.mimeType == "text/html" else {
                reconnect(view)
                return .cancel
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
            retry?.cancel()
            retry = Task { [weak view] in
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                view?.load(URLRequest(url: Dashboard.home))
            }
        }
    }
}
