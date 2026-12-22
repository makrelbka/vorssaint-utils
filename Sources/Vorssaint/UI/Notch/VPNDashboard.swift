// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

@MainActor
private final class VPNPanelModel: ObservableObject {
    @Published private(set) var device: VPNDevice?
    @Published private(set) var snapshot: VPNSnapshot?
    @Published private(set) var action: VPNAction?
    @Published private(set) var error: String?
    @Published var confirmation: (action: VPNAction, question: String)?

    private var request: Task<Void, Never>?

    func monitor(_ target: VPNDevice) async {
        guard !Task.isCancelled else { return }
        close()
        device = target
        while !Task.isCancelled {
            send(.status)
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
        }
    }

    func close() {
        request?.cancel()
        request = nil
        device = nil
        snapshot = nil
        action = nil
        confirmation = nil
        error = nil
    }

    func send(_ command: VPNAction) {
        guard action == nil, confirmation == nil else { return }
        switch command {
        case .start: confirmation = (command, "Включить VPN?")
        case .stop: confirmation = (command, "Отключить VPN?")
        case .restart: confirmation = (command, "Перезапустить VPN? Связь прервётся ненадолго.")
        case .mode("direct"): confirmation = (command, "Направить весь трафик в обход VPN?")
        default: run(command)
        }
    }

    func confirm() {
        guard let confirmation else { return }
        self.confirmation = nil
        run(confirmation.action)
    }

    private func run(_ command: VPNAction) {
        guard let device else { return }
        action = command
        error = nil
        request = Task {
            guard !Task.isCancelled else { return }
            do {
                let result = try await VPNClient.perform(command, on: device)
                guard !Task.isCancelled else { return }
                // Refresh the route without moving a measured row under the pointer.
                if command == .status, let snapshot, snapshot.probed, result.running {
                    self.snapshot = result.retainingProbes(from: snapshot)
                } else {
                    snapshot = result
                }
            } catch {
                guard !Task.isCancelled else { return }
                // A command may have succeeded before its post-state read failed.
                // Retry status, never repeat a service change automatically.
                snapshot = nil
                self.error = error.localizedDescription
            }
            action = nil
        }
    }
}

@MainActor
struct VPNDashboard: View {
    @AppStorage(DefaultsKey.notchVPNDevice) private var device: VPNDevice = VPNClient.hasOrangePi ? .orangePi : .mac
    @AppStorage(DefaultsKey.notchVPNHost) private var host = ""
    @StateObject private var model = VPNPanelModel()

    var body: some View {
        VStack(spacing: 10) {
            deviceBar
            if model.device != device {
                loading
            } else if let error = model.error {
                NotchEmptyView(symbol: "exclamationmark.triangle", message: error) {
                    NotchPillButton(title: "Повторить", prominent: true) { model.send(.status) }
                }
            } else if let snapshot = model.snapshot {
                if let confirmation = model.confirmation {
                    confirmationBar(confirmation.question)
                }
                ScrollView {
                    LazyVStack(spacing: 10, pinnedViews: [.sectionHeaders]) {
                        service(snapshot)
                        if snapshot.running {
                            Section {
                                servers(snapshot)
                            } header: {
                                routing(snapshot).background(.black)
                            }
                        }
                    }
                    .disabled(model.action != nil || model.confirmation != nil)
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(device)
            } else {
                loading
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white)
        .buttonStyle(NotchButtonStyle(cornerRadius: 9, lifts: false))
        .padding(10)
        .background(.black)
        .task(id: device == .mac ? nil : host) { await model.monitor(device) }
        .onDisappear { model.close() }
    }

    private var deviceBar: some View {
        HStack(spacing: 6) {
            ForEach(VPNDevice.allCases, id: \.self) { target in
                Button { device = target } label: {
                    Label(target == .mac ? "Этот Mac" : "Orange Pi · SSH",
                          systemImage: target == .mac ? "laptopcomputer" : "network")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .frame(maxWidth: .infinity, minHeight: 30)
                        .background(.white.opacity(device == target ? 0.18 : 0.06), in: RoundedRectangle(cornerRadius: 9))
                }
                .disabled(model.action != nil && model.action != .status && model.action != .ping)
                .accessibilityAddTraits(device == target ? .isSelected : [])
                .help(target == .mac ? "Управлять VPN на этом Mac" : "Управлять VPN на удалённом Orange Pi по SSH")
            }
            if model.action != nil || model.device != device {
                ProgressView().controlSize(.small).frame(width: 28, height: 28)
                    .accessibilityLabel(model.action == .ping ? "Проверка всех серверов" : "Обновление VPN")
            } else {
                NotchIconButton(symbol: "arrow.clockwise", title: "Обновить состояние VPN") { model.send(.status) }
                    .disabled(model.confirmation != nil)
            }
        }
    }

    private var loading: some View {
        Text("Получаем состояние VPN…")
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func confirmationBar(_ question: String) -> some View {
        VStack(spacing: 6) {
            Text(question).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            HStack {
                // Keep confirmation away from the original trailing button on a double click.
                NotchPillButton(title: "Подтвердить", prominent: true) { model.confirm() }
                Spacer()
                NotchPillButton(title: "Отмена") { model.confirmation = nil }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(.orange.opacity(0.18), in: RoundedRectangle(cornerRadius: 10))
    }

    private func service(_ snapshot: VPNSnapshot) -> some View {
        let bypass = snapshot.running && (snapshot.mode == "direct" || snapshot.route == "PROXY → DIRECT")
        let protected = snapshot.running && !bypass
        return HStack(spacing: 6) {
            VStack(alignment: .leading, spacing: 4) {
                Label(snapshot.running ? "VPN включён" : "VPN выключен",
                      systemImage: protected ? "shield.fill" : "shield.slash")
                    .font(.headline)
                    .foregroundStyle(protected ? Color.mint : .orange)
                if bypass {
                    Text("Трафик в обход VPN").font(.caption).foregroundStyle(.orange)
                } else if !snapshot.route.isEmpty {
                    Text(snapshot.route)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .help(snapshot.route)
                }
            }
            Spacer(minLength: 0)
            NotchIconButton(symbol: "arrow.triangle.2.circlepath", title: "Перезапустить VPN") { model.send(.restart) }
            NotchPillButton(title: snapshot.running ? "Выключить" : "Включить", prominent: true) {
                model.send(snapshot.running ? .stop : .start)
            }
        }
        .padding(10)
        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
    }

    private func routing(_ snapshot: VPNSnapshot) -> some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                mode("rule", "По правилам", snapshot.mode)
                mode("global", "Глобально", snapshot.mode)
                mode("direct", "Напрямую", snapshot.mode)
            }
            HStack(spacing: 6) {
                if snapshot.hasSubscription {
                    selection("Авто", .auto, selected: snapshot.route.hasPrefix("PROXY → AUTO →"))
                        .help("Автоматический выбор сервера")
                    if snapshot.servers.contains(where: \.primary) {
                        selection("С возвратом", .failover, selected: snapshot.route.hasPrefix("PROXY → FAILOVER →"))
                            .help("Вернуться к приоритетному серверу после сбоя")
                    }
                }
                Button { model.send(.ping) } label: {
                    Label(model.action == .ping ? "Проверяем…" : "Пинг всех серверов", systemImage: "wave.3.right")
                        .fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(.black)
                        .padding(.horizontal, 10).frame(height: 30)
                        .background(.mint, in: RoundedRectangle(cornerRadius: 9))
                }
                .layoutPriority(1)
            }
        }
    }

    private func mode(_ value: String, _ title: String, _ current: String) -> some View {
        let selected = value == current
        return selection(title, .mode(value), selected: selected)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func selection(_ title: String, _ command: VPNAction, selected: Bool = false) -> some View {
        Button { if !selected { model.send(command) } } label: {
            Text(title)
                .lineLimit(1).minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity, minHeight: 30)
                .foregroundStyle(selected ? Color.mint : .white)
                .background(selected ? Color.mint.opacity(0.16) : .white.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func servers(_ snapshot: VPNSnapshot) -> some View {
        let servers = snapshot.servers
        let subscription = snapshot.hasSubscription
        return LazyVStack(spacing: 3) {
            HStack {
                Text("Серверы · \(servers.count)").fontWeight(.semibold)
                Spacer()
                if subscription && !servers.isEmpty {
                    if let primary = servers.first(where: \.primary) {
                        Button { model.send(.primary(nil)) } label: {
                            Label("Снять приоритет", systemImage: "star.slash").padding(5)
                        }
                        .help("Снять приоритет: \(primary.name)")
                        .foregroundStyle(.yellow)
                    } else {
                        Label("Приоритет", systemImage: "star").foregroundStyle(.secondary).padding(5)
                    }
                }
            }
            .font(.caption)
            ForEach(servers) { server in
                HStack(spacing: 4) {
                    Button { model.send(.primary(server)) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: server.active ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(server.active ? Color.mint : .white.opacity(0.4))
                            Text(server.name).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            Text(server.delay.map { "\($0) мс" } ?? (snapshot.probed ? "Таймаут" : "—"))
                                .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                        }
                        .padding(.horizontal, 8).frame(height: 30)
                        .contentShape(Rectangle())
                    }
                    .disabled(!subscription)
                    .accessibilityAddTraits(server.primary ? .isSelected : [])
                    .accessibilityValue(server.active ? "Сейчас подключён" : "")
                    .help(subscription ? "Сделать основным с автовозвратом: \(server.name)" : "Единственный сервер")
                    if subscription {
                        Button { model.send(.primary(server.primary ? nil : server)) } label: {
                            Image(systemName: server.primary ? "star.fill" : "star")
                                .foregroundStyle(server.primary ? Color.yellow : .white.opacity(0.55))
                                .frame(width: 32, height: 30).contentShape(Rectangle())
                        }
                        .help(server.primary ? "Снять приоритет" : "Сделать приоритетным")
                        .accessibilityLabel("\(server.primary ? "Снять приоритет" : "Сделать приоритетным"): \(server.name)")
                    }
                }
                .background(server.active ? Color.mint.opacity(0.10) : .white.opacity(0.045), in: RoundedRectangle(cornerRadius: 9))
            }
        }
    }
}
