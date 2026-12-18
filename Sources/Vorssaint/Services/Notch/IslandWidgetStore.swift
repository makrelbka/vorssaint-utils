// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import Foundation

/// Only these manifest fields come from disk. Trust and location always come from the loader.
struct IslandWidget: Identifiable, Codable, Equatable {
    static let heightRange = 160...640
    static let maxHTMLBytes = 1_048_576
    let id: String
    var title: String
    var symbol: String
    var height: Int
    var url: String?
    var html: String?
    var provider: String?
    var directory = URL(fileURLWithPath: "/")
    var isBundled = false

    private enum CodingKeys: String, CodingKey { case id, title, symbol, height, url, html, provider }

    static func allows(_ url: URL, bundled: Bool) -> Bool {
        guard let host = url.host?.lowercased(), !host.isEmpty, url.user == nil, url.password == nil else { return false }
        let local = ["localhost", "127.0.0.1", "[::1]"].contains(host)
        if !bundled && url.port == 18741 { return false }
        return url.scheme == "https" || (local && url.scheme == "http")
    }

    static func validID(_ id: String) -> Bool {
        (1...64).contains(id.utf8.count) && id.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    func validate() throws {
        guard Self.validID(id), !NotchModule.native.contains(where: { $0.id == id }),
              !["explore", "settings", "pin"].contains(id),
              isBundled || !["orangepi", "vpn"].contains(id.lowercased()) else {
            throw WidgetError("Use a unique, non-reserved ID of 1–64 letters, digits, _ or -.")
        }
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 64,
              title.rangeOfCharacter(from: .controlCharacters) == nil, !symbol.isEmpty, symbol.count <= 100,
              Self.heightRange.contains(height) else { throw WidgetError("Check the title, SF Symbol and height (160–640).") }
        switch (url, html, provider) {
        case (let address?, nil, nil):
            guard let page = URL(string: address), Self.allows(page, bundled: isBundled) else {
                throw WidgetError("Use HTTPS or loopback HTTP without credentials. Port 18741 belongs to the bundled monitor.")
            }
        case (nil, "index.html", nil): break
        case (nil, nil, "vpn") where isBundled && id == "vpn": break
        default: throw WidgetError("Choose one URL or a single index.html file.")
        }
    }
}

private struct WidgetError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

final class IslandWidgetStore: ObservableObject {
    static let reloadRequest = Notification.Name("local.piisland.utils.reloadWidgets")
    static let shared: IslandWidgetStore = {
        #if PI_ISLAND_TESTS
        return IslandWidgetStore(bundled: URL(fileURLWithPath: "Resources/IslandWidgets"),
                                 folder: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        #else
        return IslandWidgetStore(bundled: Bundle.main.resourceURL!.appending(path: "IslandWidgets"),
                                 folder: URL.applicationSupportDirectory.appending(path: "Pi Island/Widgets"))
        #endif
    }()

    let folder: URL
    private let bundled: URL
    private let files = FileManager.default
    private(set) var widgets: [IslandWidget] = []
    private(set) var errors: [String] = []
    @Published private(set) var revision = 0
    private var byID: [String: IslandWidget] = [:]
    subscript(id: String) -> IslandWidget? { byID[id] }

    init(bundled: URL, folder: URL) {
        self.bundled = bundled
        self.folder = folder
        reload()
    }

    private static func read(_ file: URL, limit: Int) throws -> Data {
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size > 0, size <= limit else {
            throw WidgetError("\(file.lastPathComponent) must be a non-empty regular file of at most \(limit) bytes.")
        }
        let data = try Data(contentsOf: file)
        guard String(data: data, encoding: .utf8) != nil else { throw WidgetError("Expected UTF-8 text.") }
        return data
    }

    static func load(_ directory: URL, bundled: Bool = false) throws -> IslandWidget {
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw WidgetError("Expected a widget folder, not a link.") }
        let data = try read(directory.appending(path: "widget.json"), limit: 16_384)
        var widget = try JSONDecoder().decode(IslandWidget.self, from: data)
        widget.directory = directory
        widget.isBundled = bundled
        guard directory.lastPathComponent == widget.id else { throw WidgetError("Folder name must match the widget ID.") }
        try widget.validate()
        if let html = widget.html { _ = try read(directory.appending(path: html), limit: IslandWidget.maxHTMLBytes) }
        return widget
    }

    func reload() {
        var found: [IslandWidget] = []
        var issues: [String] = []
        var ids = Set<String>()
        for root in [bundled, folder] {
            do {
                if root == folder && !files.fileExists(atPath: root.path) { continue }
                let entries = try files.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)
                for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where entry.hasDirectoryPath {
                    do {
                        let widget = try Self.load(entry, bundled: root == bundled)
                        guard ids.insert(widget.id.lowercased()).inserted else { throw WidgetError("Duplicate widget ID.") }
                        found.append(widget)
                    } catch { issues.append("\(entry.lastPathComponent): \(error.localizedDescription)") }
                }
            } catch { issues.append(error.localizedDescription) }
        }
        widgets = found
        byID = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
        errors = issues
        revision += 1
    }

    func save(_ widget: IslandWidget, importing html: URL? = nil) throws {
        guard !widget.isBundled else { throw WidgetError("Bundled widgets are read-only.") }
        try widget.validate()
        let directory = folder.appending(path: widget.id, directoryHint: .isDirectory)
        let exists = files.fileExists(atPath: directory.path)
        if exists {
            guard let previous = self[widget.id], !previous.isBundled,
                  previous.directory == widget.directory, try Self.load(previous.directory) == previous else {
                throw WidgetError("This ID exists or changed on disk. Reload before editing.")
            }
        }
        let source = try html.map { try Self.read($0, limit: IslandWidget.maxHTMLBytes) }
        try write(widget, to: directory, source: source, creating: !exists)
    }

    private func write(_ widget: IslandWidget, to directory: URL, source: Data?, creating: Bool) throws {
        let page = directory.appending(path: "index.html")
        if widget.html != nil && source == nil { _ = try Self.read(page, limit: IslandWidget.maxHTMLBytes) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let manifest = try encoder.encode(widget)
        guard manifest.count <= 16_384 else { throw WidgetError("Manifest exceeds 16 KiB.") }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        if creating { try files.createDirectory(at: directory, withIntermediateDirectories: false) }
        do {
            if let source, widget.html != nil { try source.write(to: page, options: .atomic) }
            try manifest.write(to: directory.appending(path: "widget.json"), options: .atomic)
        } catch {
            if creating { try? files.removeItem(at: directory) }
            throw error
        }
        reload()
    }

    func remove(_ widget: IslandWidget) throws {
        guard !widget.isBundled, self[widget.id] == widget, try Self.load(widget.directory) == widget else {
            throw WidgetError("Only an unchanged personal widget can be moved to Trash.")
        }
        try files.trashItem(at: widget.directory, resultingItemURL: nil)
        reload()
    }

    func createExample(id: String = "clock-" + String(UUID().uuidString.prefix(8))) throws -> IslandWidget {
        let widget = IslandWidget(id: id, title: "Local clock", symbol: "clock", height: 200, html: "index.html")
        try widget.validate()
        let page = """
        <!doctype html><meta charset="utf-8"><title>Local clock</title>
        <style>body{background:#101820;color:#eef6ff;font:16px system-ui;text-align:center;padding:24px}
        time{display:block;color:#9be2d5;font:600 44px ui-monospace;margin:14px}</style>
        Local time<time></time>
        <script>function tick(){document.querySelector('time').textContent=new Date().toLocaleTimeString()}
        tick();setInterval(tick,1000)</script>
        """
        let destination = folder.appending(path: id, directoryHint: .isDirectory)
        guard !files.fileExists(atPath: destination.path) else { throw WidgetError("The widget folder already exists.") }
        try write(widget, to: destination, source: Data(page.utf8), creating: true)
        guard let saved = self[id] else { throw WidgetError("Could not load the new widget.") }
        return saved
    }
}
