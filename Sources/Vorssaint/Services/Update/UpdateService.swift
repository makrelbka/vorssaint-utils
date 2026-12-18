// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Combine
import Foundation

/// Pi Island has no release feed or installer. Keep the existing developer
/// preview available to the menu and island, using only the bundled notes.
final class UpdateService: ObservableObject {
    static let shared = UpdateService()

    enum State: Equatable {
        case idle
        case checking
        case upToDate
        case failed(String)
        case available(version: String)
        case downloading(progress: Double?)
        case installing
    }

    @Published private(set) var state: State = .idle
    private(set) var availableNotes: String?

    private init() {}

    func checkIfStale() {
        guard case .idle = state,
              UserDefaults.standard.bool(forKey: DefaultsKey.simulateUpdate) else { return }
        availableNotes = ReleaseNotes.rawNotes(for: AppInfo.version)
        state = .available(version: AppInfo.version)
    }

    func dismissPreview() {
        UserDefaults.standard.removeObject(forKey: DefaultsKey.simulateUpdate)
        availableNotes = nil
        state = .idle
    }
}
