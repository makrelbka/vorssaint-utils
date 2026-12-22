// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

enum VPNDevice: String, CaseIterable, Sendable { case mac, orangePi }

struct VPNServer: Identifiable, Sendable, Equatable {
    let id: Int
    let name: String
    let delay: Int?
    let active: Bool
    let primary: Bool
}

struct VPNSnapshot: Sendable {
    let running: Bool
    let route: String
    let mode: String
    let servers: [VPNServer]
    let probed: Bool
    var hasSubscription: Bool { servers.count != 1 || servers.first?.name != "SERVER" }

    func retainingProbes(from previous: Self) -> Self {
        guard servers.count == previous.servers.count else { return self }
        var measured: [VPNServer] = []
        measured.reserveCapacity(servers.count)
        for probe in previous.servers {
            let server = servers[probe.id - 1] // status is parsed in contiguous provider order
            guard server.name == probe.name else { return self }
            measured.append(VPNServer(id: server.id, name: server.name, delay: probe.delay,
                                      active: server.active, primary: server.primary))
        }
        return Self(running: running, route: route, mode: mode, servers: measured, probed: true)
    }
}

enum VPNAction: Sendable, Equatable {
    case status, ping, start, stop, restart, primary(VPNServer?), auto, failover, mode(String)
}

private struct VPNError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Only the native, bundled page can invoke vpnc. No widget, server name or SSH
/// setting is interpreted as a command. Device settings stay on this Mac.
struct VPNClient {
    private static let queue = DispatchQueue(label: "island.vpnc", qos: .userInitiated)
    private static let cli = "/usr/bin/sudo -n /usr/local/bin/vpnc"
    private let ssh: [String]?

    static func validAlias(_ value: String) -> Bool {
        value.wholeMatch(of: #/[A-Za-z0-9][A-Za-z0-9_.-]{0,252}/#) != nil
    }

    // Follow the collector's pinned host key even away from the home LAN.
    static let collectorDestination: [String]? = {
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/LaunchAgents/local.orangepi.monitor.collector.plist")
        struct Agent: Decodable { let ProgramArguments: [String] }
        guard let data = try? Data(contentsOf: file),
              let args = try? PropertyListDecoder().decode(Agent.self, from: data).ProgramArguments,
              args.count == 7, args[4] == "--history-ssh", validAlias(args[5]),
              let host = URL(string: args[2])?.host, validAlias(host),
              args[6].wholeMatch(of: #/\[[a-zA-Z0-9.:-]+\]:[0-9]{1,5}/#) != nil || validAlias(args[6]) else { return nil }
        return ["-oHostName=" + host, "-oHostKeyAlias=" + args[6], "--", args[5]]
    }()

    static var hasOrangePi: Bool {
        let alias = UserDefaults.standard.string(forKey: DefaultsKey.notchVPNHost) ?? ""
        return alias.isEmpty ? collectorDestination != nil : validAlias(alias)
    }

    init(device: VPNDevice, alias: String) throws {
        if device == .mac { ssh = nil; return }
        let target = alias.isEmpty ? Self.collectorDestination : (Self.validAlias(alias) ? ["--", alias] : nil)
        guard let target else { throw VPNError("Укажите SSH-алиас в Dynamic Island → Content → VPN.") }
        ssh = ["-nT", "-oBatchMode=yes", "-oConnectTimeout=5", "-oStrictHostKeyChecking=yes",
               "-oClearAllForwardings=yes", "-oForwardAgent=no", "-oControlPath=none"] + target
    }

    static func perform(_ action: VPNAction, on device: VPNDevice) async throws -> VPNSnapshot {
        let client = try Self(device: device, alias: UserDefaults.standard.string(forKey: DefaultsKey.notchVPNHost) ?? "")
        let cancellation = BoundedProcessCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { continuation.resume(with: Result { try client.run(action, cancellation) }) }
            }
        } onCancel: {
            // Collapsing the island must not interrupt a configuration write or restart.
            if action == .status || action == .ping { cancellation.cancel() }
        }
    }

    private func run(_ action: VPNAction, _ cancellation: BoundedProcessCancellation) throws -> VPNSnapshot {
        let script = try command(action)
        let result = BoundedProcessRunner.run(ssh == nil ? "/bin/sh" : "/usr/bin/ssh",
            ssh.map { $0 + [script] } ?? ["-c", script], timeout: action == .status ? 18 : 45,
            maxOutputBytes: 512 * 1024, cancellation: cancellation)
        if result.timedOut { throw VPNError("Истекло время ожидания. Обновите статус перед повтором.") }
        let text = String(decoding: result.output, as: UTF8.self)
        switch result.status {
        case 0: return try Self.parse(text, ping: action == .ping)
        case 42: return VPNSnapshot(running: false, route: "", mode: "", servers: [], probed: false)
        case 43: throw VPNError("Не найден /usr/local/bin/vpnc. Проверьте установку на устройстве.")
        case 44: throw VPNError("Список серверов изменился. Обновите его и выберите сервер заново.")
        case 255: throw VPNError("Не удалось подключиться по SSH. Проверьте сеть, ключ и алиас.")
        default:
            if text.contains("sudo:") { throw VPNError("Нет доступа к vpnc без пароля. Проверьте права sudo на устройстве.") }
            if text.contains("subscription") { throw VPNError("Для выбора приоритета нужна подписка vpnc.") }
            throw VPNError("Нет ответа от vpnc. Проверьте vpnc status и обновите данные.")
        }
    }

    func command(_ action: VPNAction) throws -> String {
        let cli = Self.cli
        var steps = ["test -x /usr/local/bin/vpnc || exit 43"]
        let args: String
        switch action {
        case .status: args = ""
        case .ping: args = "ping"
        case .start: args = "start"
        case .stop: args = "stop"
        case .restart: args = "restart"
        case .auto: args = "use auto"
        case .failover: args = "use failover"
        case .mode(let mode):
            guard ["rule", "global", "direct"].contains(mode) else { throw VPNError("Неизвестный режим.") }
            args = "mode " + mode
        case .primary(nil):
            steps.append("\(cli) primary off || exit 1")
            args = "use auto"
        case .primary(let server?):
            // Numeric IDs follow the provider order, not the latency-sorted display.
            // Check the name again before using an ID from an earlier snapshot.
            guard server.id > 0, !server.name.contains("\n"), !server.name.contains("\0") else { throw VPNError("Недопустимый сервер.") }
            let name = Data((server.name + "\n").utf8).base64EncodedString()
            steps.append("current=$(\(cli) servers) || exit 1")
            let row = "^ *\(server.id)[[:space:]]+[.*P]+[[:space:]]+(-|[0-9]+ ms)[[:space:]]+"
            steps.append("test \"$(printf '%s\\n' \"$current\" | sed -En 's/\(row)//p' | base64 | tr -d '\\n')\" = '\(name)' || exit 44")
            // A config reload can retain a manually pinned PROXY. Only FAILOVER
            // lets vpnc-guard switch to the backup and return to the primary.
            let priority = "^ *\(server.id)[[:space:]]+[*]?P[[:space:]]"
            steps.append("printf '%s\\n' \"$current\" | grep -Eq '\(priority)' || \(cli) primary \(server.id) || exit 1")
            args = "use failover"
        }
        if !args.isEmpty { steps.append("\(cli) \(args) || exit 1") }
        if ssh == nil {
            steps.append("/bin/launchctl print system/com.makrelbka.vpnc.mihomo >/dev/null 2>&1 || exit 42")
        } else {
            steps.append("/usr/bin/systemctl is-active --quiet mihomo || { test $? -eq 3 && exit 42; exit 1; }")
        }
        if action == .start || action == .restart { steps.append("sleep 2") }
        steps.append("\(cli) mode && \(cli) servers")
        return steps.joined(separator: "\n")
    }

    static func parse(_ output: String, ping: Bool) throws -> VPNSnapshot {
        let invalid = VPNError("Неполный ответ vpnc. Обновите список серверов.")
        var route = "", mode = ""
        var probes: [Int: (Substring, Int?)] = [:]
        var servers: [VPNServer] = []
        for line in output.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Mode: ") { mode = String(line.dropFirst(6)); continue }
            if line.hasPrefix("Active: ") { route = String(line.dropFirst(8)); continue }
            if ping, let row = line.wholeMatch(of: #/\s*(\d+)\)\s+(?:(\d+) ms|timeout)\s+(.+)/#), let id = Int(row.1) {
                probes[id] = (row.3, row.2.flatMap { Int($0) })
            } else if let row = line.wholeMatch(of: #/\s*(\d+)\s+(\*P?|P|\.)\s+(?:(\d+) ms|-)\s+(.+)/#), let id = Int(row.1) {
                guard id == servers.count + 1, !ping || probes[id]?.0 == row.4 else { throw invalid }
                let delay = ping ? probes[id]?.1 : row.3.flatMap { Int($0) }
                servers.append(VPNServer(id: id, name: String(row.4), delay: delay,
                                         active: row.2.contains("*"), primary: row.2.contains("P")))
            }
        }
        guard !route.isEmpty, !mode.isEmpty, !servers.isEmpty, !ping || probes.count == servers.count else { throw invalid }
        if ping { servers.sort { ($0.delay ?? .max) < ($1.delay ?? .max) } }
        return VPNSnapshot(running: true, route: route, mode: mode, servers: servers, probed: ping)
    }
}
