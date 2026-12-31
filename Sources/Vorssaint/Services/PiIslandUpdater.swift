// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Vorssaint

import Foundation

/// Rebuilds and reinstalls the local fork from the `orange-pi` branch.
/// Bundled widgets live under `Resources/IslandWidgets` in that repository, so
/// one update replaces the app and every widget together.
enum PiIslandUpdater {
    static let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory,
                                                            in: .userDomainMask)[0]
        .appendingPathComponent("PiIslandUpdater", isDirectory: true)
    static let logURL = supportDirectory.appendingPathComponent("update.log")
    static let scriptURL = supportDirectory.appendingPathComponent("bootstrap.sh")

    private static let bootstrap = """
    #!/bin/zsh
    set -euo pipefail
    export PATH="/usr/bin:/bin:/usr/sbin:/sbin:/Library/Developer/CommandLineTools/usr/bin"
    export GIT_TERMINAL_PROMPT=0
    updater="$HOME/Library/Application Support/PiIslandUpdater"
    source="$updater/source"
    mkdir -p "$updater"
    if [[ ! -d "$source/.git" ]]; then
        rm -rf "$source"
        /usr/bin/git clone --branch orange-pi --single-branch \\
            https://github.com/makrelbka/vorssaint-utils.git "$source"
    fi
    cd "$source"
    /usr/bin/git fetch --no-tags origin orange-pi
    /usr/bin/git reset --hard FETCH_HEAD
    /usr/bin/python3 Tools/pi-update
    """

    /// Starts a detached update and returns immediately. The updater logs to
    /// `logURL`; `Tools/pi-update` quits and relaunches Pi Island after the
    /// build succeeds. A failed build leaves the current app running.
    static func start() throws {
        let manager = FileManager.default
        for executable in ["/usr/bin/git", "/usr/bin/python3", "/usr/bin/xcrun", "/usr/bin/nohup"] {
            guard manager.isExecutableFile(atPath: executable) else {
                throw NSError(domain: "PiIslandUpdater", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Missing required tool: \(executable)"
                ])
            }
        }
        try manager.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        try bootstrap.write(to: scriptURL, atomically: true, encoding: .utf8)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)

        try Data().write(to: logURL)
        let log = try FileHandle(forWritingTo: logURL)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Detach the real updater so quitting Pi Island does not stop the build.
        process.arguments = ["-c", "exec /usr/bin/nohup /bin/zsh \"$1\" &", "sh", scriptURL.path]
        process.currentDirectoryURL = supportDirectory
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:/Library/Developer/CommandLineTools/usr/bin"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = log
        process.standardError = log
        do {
            try process.run()
            process.waitUntilExit()
            try? log.close()
        } catch {
            try? log.close()
            throw error
        }
    }
}
