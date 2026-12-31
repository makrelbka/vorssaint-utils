// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum IslandWidgetTests {
    static func run(_ suite: TestSuite) {
        autoFitResults(suite)
        vpnResults(suite)
        let store = IslandWidgetStore.shared
        let files = FileManager.default
        let folder = store.folder
        guard folder.deletingLastPathComponent().standardizedFileURL == files.temporaryDirectory.standardizedFileURL,
              !files.fileExists(atPath: folder.path) else {
            suite.expect(false, "widget tests need a new temporary directory")
            return
        }
        defer {
            try? files.removeItem(at: folder)
            store.reload()
        }
        do {
            let clock = try store.createExample(id: "sample-clock")
            guard let page = NotchModule(rawValue: clock.id) else {
                suite.expect(false, "a newly installed HTML widget appears without restarting")
                return
            }
            let button = NotchQuickButton(action: .module(page), side: .bottom)
            let encoded = NotchQuickAccessConfiguration(buttons: [button]).encoded
            var change = clock
            change.title = "Time in my office"
            try store.save(change)
            let restored = try JSONDecoder().decode(NotchQuickAccessConfiguration.self, from: encoded)
            suite.expect(restored.actions == [.module(page)] && page.title(.enUS) == change.title,
                         "editing a widget preserves the pin and refreshes the title")
            let bad = folder.appending(path: "rogue")
            try files.createDirectory(at: bad, withIntermediateDirectories: false)
            let manifest = bad.appending(path: "widget.json")
            for source in [#""html":"../sample-clock/index.html""#, #""provider":"vpn","isBundled":true"#,
                           #""url":"file:///etc/hosts""#, #""url":"http://example.org""#,
                           #""url":"http://127.0.0.1:18741/""#, #""url":"https://user:pass@example.org""#] {
                let json = "{\"id\":\"rogue\",\"title\":\"Bad\",\"symbol\":\"clock\",\"height\":200,\(source)}"
                try Data(json.utf8).write(to: manifest)
                store.reload()
                suite.expect(store["rogue"] == nil && !store.errors.isEmpty && store[clock.id] != nil,
                             "invalid sources cannot escape a widget or disable valid neighbors")
            }
            try files.removeItem(at: bad)
            let file = clock.directory.appending(path: "index.html")
            try files.removeItem(at: file)
            try files.createSymbolicLink(at: file, withDestinationURL: clock.directory.appending(path: "widget.json"))
            store.reload()
            suite.expect(store[clock.id] == nil && restored.sanitized().buttons.isEmpty,
                         "a linked page cannot be opened through a saved button")
            for id in ["../escape", "orangePi", "vpn", "music", "pin"] {
                suite.expect((try? store.createExample(id: id)) == nil, "templates cannot overwrite built-ins or escape the folder")
            }
            let local = IslandWidget(id: "dev", title: "Dev", symbol: "globe", height: 300, url: "http://127.0.0.1:8123/")
            try store.save(local)
            suite.expect(NotchModule(rawValue: local.id)?.symbol == "globe", "local development URLs register as sections")
        } catch { suite.expect(false, "widget lifecycle: \(error)") }
    }

    private static func autoFitResults(_ suite: TestSuite) {
        let geometry = NotchGeometry(screen: CGRect(x: 0, y: 0, width: 1440, height: 900),
                                     safeAreaTop: 0, cameraWidth: 0, layout: .spacious)
        let base = geometry.expandedSize(module: .widget("orangePi"))
        let measured = geometry.expandedSize(module: .widget("orangePi"), widgetHeight: 180)
        suite.expect(geometry.contentSize(for: measured).height == 180,
                     "a widget page height replaces the manifest height")
        suite.expect(measured.height < base.height, "a short widget shrinks the open island")
        var fitted = geometry
        fitted.pageContentWidth = 420
        let fitSize = fitted.expandedSize(module: .widget("orangePi"), widgetHeight: 180)
        suite.expect(abs(geometry.contentSize(for: fitSize).width - 420) < 0.01,
                     "a widget preferred width fits the island content width")
    }

    private static func vpnResults(_ suite: TestSuite) {
        let listing = """
        Mode: rule
        Active: PROXY → FAILOVER → PRIMARY → First server
        1   *P  42 ms   First server
        2   .   -       Second server
        3   .   12 ms   Third server
        """
        let probes = "2)  18 ms  Second server\n1)  59 ms  First server\n3)  timeout  Third server\n"
        do {
            let result = try VPNClient.parse(probes + listing, ping: true)
            suite.expect(result.servers.map(\.id) == [2, 1, 3] && result.servers.map(\.delay) == [18, 59, nil],
                         "fresh ping order preserves provider IDs, replacing stale latency even on timeout")
            suite.expect(result.servers[1].active && result.servers[1].primary && result.servers[1].name == "First server",
                         "a priority server can also be the active route")
            let refreshed = try VPNClient.parse(listing.replacingOccurrences(of: "2   .", with: "2   P"), ping: false)
            let retained = refreshed.retainingProbes(from: result)
            suite.expect(retained.servers.first?.primary == true && retained.servers.first?.delay == 18,
                         "refresh updates flags without moving a measured server under the pointer")
            let changed = probes.replacingOccurrences(of: "Third server", with: "Replaced server")
            suite.expect((try? VPNClient.parse(changed + listing, ping: true)) == nil,
                         "never assign ping measurements to a changed subscription")
            let single = try VPNClient.parse("Mode: direct\nActive: PROXY → DIRECT\n1 . - SERVER", ping: false)
            suite.expect(!single.hasSubscription && single.mode == "direct" && single.servers[0].delay == nil,
                         "a single-server profile has no subscription priority or invented latency")
            for alias in ["-oProxyCommand=bad", "board;exit", "user@host", "board\nhost"] {
                suite.expect((try? VPNClient(device: .orangePi, alias: alias)) == nil, "SSH requires a single safe alias")
            }
        } catch { suite.expect(false, "VPN results: \(error)") }
    }
}
