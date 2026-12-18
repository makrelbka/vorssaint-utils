// SPDX-License-Identifier: GPL-3.0-or-later

import Combine
import Foundation
import SQLite3

/// The two readings on the closed island. The collector owns the database.
struct NotchOrangePiReading: Equatable {
    let cpu: String
    let temperature: String

    private static let path = URL.applicationSupportDirectory
        .appending(path: "OrangePiMonitor/history.sqlite3").path

    private struct Sample: Decodable {
        struct System: Decodable {
            let cpu_percent: Double
            let temperature_c: Double
        }
        let system: System
    }

    private static func latest() -> (reading: Self, expires: Date)? {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else { return nil }
        sqlite3_busy_timeout(db, 250)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        // A missing value in the newest row must not uncover an older value.
        let query = "SELECT t, data FROM samples ORDER BY t DESC, rowid DESC LIMIT 1"
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW, sqlite3_column_type(statement, 0) == SQLITE_INTEGER else { return nil }
        let sampled = Date(timeIntervalSince1970: sqlite3_column_double(statement, 0))
        guard (0..<30).contains(Date().timeIntervalSince(sampled)),
              let bytes = sqlite3_column_blob(statement, 1) else { return nil }
        // Decode before finalizing the statement, while SQLite owns the bytes.
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes),
                        count: Int(sqlite3_column_bytes(statement, 1)), deallocator: .none)
        guard let system = try? JSONDecoder().decode(Sample.self, from: data).system else { return nil }
        let reading = Self(cpu: String(format: "%.0f%%", locale: .current, system.cpu_percent),
                           temperature: String(format: "%.0f°C", locale: .current, system.temperature_c))
        return (reading, sampled.addingTimeInterval(30))
    }

    /// Expire at the sample's deadline, not at the first poll after it. A new
    /// sample replaces the pending expiration even if its digits are unchanged.
    static func observe(_ update: @escaping (Self?) -> Void) -> AnyCancellable {
        Timer.publish(every: 10, on: .main, in: .common).autoconnect()
            .prepend(Date())
            .receive(on: DispatchQueue(label: "notch.orangePi", qos: .utility))
            .map { _ in latest() }
            .receive(on: DispatchQueue.main)
            .map { sample -> AnyPublisher<Self?, Never> in
                let empty = Just<Self?>(nil)
                guard let sample, sample.expires > Date() else { return empty.eraseToAnyPublisher() }
                return empty.delay(for: .seconds(sample.expires.timeIntervalSinceNow), scheduler: DispatchQueue.main)
                    .prepend(sample.reading).eraseToAnyPublisher()
            }
            .switchToLatest()
            .removeDuplicates()
            .sink(receiveValue: update)
    }
}
