// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

struct IslandUpstreamSettings: View {
    @State private var checking = false
    @State private var latest: String?
    @State private var error: String?

    var body: some View {
        HStack {
            Text("Vorssaint · v\(AppInfo.version)")
            Spacer()
            if checking { ProgressView().controlSize(.small) }
            Button("Check for Source Updates") { Task { await check() } }
                .disabled(checking)
        }
        if let latest {
            let newer = latest.compare("v" + AppInfo.version, options: .numeric) == .orderedDescending
            Link(newer ? "New source available: \(latest)" : "Latest stable: \(latest)",
                 destination: URL(string: "https://github.com/vorssaint/vorssaint-utils/releases/tag/\(latest)")!)
            if newer {
                Text("Run from the fork checkout to prepare an isolated merge. Review and test it before replacing your build.")
                Text("Tools/pi-upstream prepare \(latest)").font(.body.monospaced()).textSelection(.enabled)
            }
        }
        if let error { Text(error).foregroundStyle(.secondary) }
        Text("Pi Island checks GitHub only on request. Installing the official app would not preserve the fork’s widget support.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @MainActor private func check() async {
        checking = true
        error = nil
        latest = nil
        defer { checking = false }
        do {
            struct Release: Decodable { let tag_name: String }
            let url = URL(string: "https://api.github.com/repos/vorssaint/vorssaint-utils/releases/latest")!
            let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 15))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let tag = try JSONDecoder().decode(Release.self, from: data).tag_name
            guard tag.wholeMatch(of: #/v[0-9]+\.[0-9]+\.[0-9]+/#) != nil else { throw URLError(.cannotParseResponse) }
            latest = tag
        } catch { self.error = error.localizedDescription }
    }
}
