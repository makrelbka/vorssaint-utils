// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum IslandWidgetTests {
    static func run(_ suite: TestSuite) {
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
}
