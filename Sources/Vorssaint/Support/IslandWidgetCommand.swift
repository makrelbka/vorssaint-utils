// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum IslandWidgetCommand {
    static func run(_ arguments: [String]) -> Never {
        do {
            let store = IslandWidgetStore.shared
            switch (arguments.first, arguments.count) {
            case ("list", 1), ("validate", 1):
                for widget in store.widgets { print("\(widget.id)\t\(widget.title)\t\(widget.directory.path)") }
                for issue in store.errors { fputs(issue + "\n", stderr) }
                exit(store.errors.isEmpty ? 0 : 1)
            case ("validate", 2):
                let widget = try IslandWidgetStore.load(URL(fileURLWithPath: arguments[1], isDirectory: true))
                print("Valid: \(widget.id) · \(widget.title)")
            case ("new", 2):
                let widget = try store.createExample(id: arguments[1])
                print(widget.directory.path)
                reload()
            case ("reload", 1): reload()
            default:
                fputs("Usage: PiIsland --widgets list | validate [folder] | new <id> | reload\n", stderr)
                exit(2)
            }
        } catch {
            fputs(error.localizedDescription + "\n", stderr)
            exit(1)
        }
        exit(0)
    }

    private static func reload() {
        DistributedNotificationCenter.default().postNotificationName(IslandWidgetStore.reloadRequest,
                                                                      object: nil, userInfo: nil, deliverImmediately: true)
        print("Reload requested for running Pi Island.")
    }
}
