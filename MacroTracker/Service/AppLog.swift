//
//  AppLog.swift
//  MacroTracker
//
//  In-app diagnostic log for AI analysis and network failures.
//  Entries are published for SwiftUI (viewable in Settings > Advanced),
//  mirrored to os_log, and persisted as JSON in Application Support so
//  they survive app restarts.
//
//  Also tracks the last AI failure reason per meal so the meal list can
//  explain *why* a background analysis failed.
//

import Foundation
import OSLog

struct AppLogEntry: Codable, Identifiable {
    enum Level: String, Codable {
        case info
        case warning
        case error
    }

    let id: UUID
    let date: Date
    let level: Level
    let category: String
    let message: String
}

final class AppLog: ObservableObject {
    static let shared = AppLog()

    @Published private(set) var entries: [AppLogEntry] = []

    private let maxEntries = 300
    private let mealErrorMapKey = "meal_ai_error_map"
    private let osLogger = Logger(subsystem: "com.macrotracker", category: "AppLog")
    private let ioQueue = DispatchQueue(label: "com.macrotracker.applog", qos: .utility)

    private var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("app_log.json")
    }

    private init() {
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode([AppLogEntry].self, from: data) {
            entries = saved
        }
    }

    // MARK: - Logging

    func info(_ category: String, _ message: String) { log(.info, category, message) }
    func warning(_ category: String, _ message: String) { log(.warning, category, message) }
    func error(_ category: String, _ message: String) { log(.error, category, message) }

    private func log(_ level: AppLogEntry.Level, _ category: String, _ message: String) {
        switch level {
        case .info: osLogger.info("[\(category)] \(message)")
        case .warning: osLogger.warning("[\(category)] \(message)")
        case .error: osLogger.error("[\(category)] \(message)")
        }

        let entry = AppLogEntry(id: UUID(), date: Date(), level: level, category: category, message: message)
        if Thread.isMainThread {
            append(entry)
        } else {
            DispatchQueue.main.async { self.append(entry) }
        }
    }

    private func append(_ entry: AppLogEntry) {
        entries.append(entry)
        if entries.count > maxEntries {
            entries.removeFirst(entries.count - maxEntries)
        }
        persist()
    }

    func clear() {
        entries.removeAll()
        persist()
    }

    private func persist() {
        let snapshot = entries
        let url = fileURL
        ioQueue.async {
            if let data = try? JSONEncoder().encode(snapshot) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// Plain-text dump of all entries, newest first, for sharing/copying.
    var exportText: String {
        let formatter = ISO8601DateFormatter()
        return entries.reversed().map { entry in
            "[\(formatter.string(from: entry.date))] [\(entry.level.rawValue.uppercased())] [\(entry.category)] \(entry.message)"
        }.joined(separator: "\n")
    }

    // MARK: - Per-Meal AI Failure Reasons

    /// Records (or clears, when `message` is nil) the last AI failure reason for a meal,
    /// so the meal row can show why background analysis failed.
    func setMealError(_ message: String?, forMealID id: UUID?) {
        guard let id = id else { return }
        var map = UserDefaults.standard.dictionary(forKey: mealErrorMapKey) as? [String: String] ?? [:]
        if let message = message {
            map[id.uuidString] = message
        } else {
            map.removeValue(forKey: id.uuidString)
        }
        // Keep the map from growing unboundedly if failed meals get deleted.
        if map.count > 50 {
            map = Dictionary(uniqueKeysWithValues: Array(map.suffix(50)))
        }
        UserDefaults.standard.set(map, forKey: mealErrorMapKey)
    }

    func mealError(forMealID id: UUID?) -> String? {
        guard let id = id else { return nil }
        let map = UserDefaults.standard.dictionary(forKey: mealErrorMapKey) as? [String: String]
        return map?[id.uuidString]
    }
}
