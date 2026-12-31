// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import AppKit
import SwiftUI

struct IslandForkUpdateSettings: View {
    @State private var status: String?
    @State private var failure: String?
    @State private var running = false

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Update Pi Island")
                Text("Pulls orange-pi, rebuilds the app with bundled widgets and restarts Pi Island.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button("Update") {
                update()
            }
            .disabled(running)
        }
        if let status {
            Text(status).font(.caption).foregroundStyle(.secondary)
        }
        if let failure {
            Text(failure).font(.caption).foregroundStyle(.red)
        }
        HStack(spacing: 12) {
            Button("Open log") {
                NSWorkspace.shared.activateFileViewerSelecting([PiIslandUpdater.logURL])
            }
            Text("Requires Git, Python 3 and Xcode Command Line Tools.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private func update() {
        guard !running else { return }
        running = true
        do {
            try PiIslandUpdater.start()
            failure = nil
            status = "Update started. Pi Island will restart after the build."
        } catch {
            running = false
            status = nil
            failure = error.localizedDescription
        }
    }
}
