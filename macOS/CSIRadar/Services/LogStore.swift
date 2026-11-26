//
//  LogStore.swift
//  CSIRadar
//
//  Unified Log Storage, Real-Time Capture & Export Engine
//  Captures binary framed ESP32 logs (0x05), macOS application logs, and flasher logs.
//

import Foundation
import SwiftUI
import AppKit

@MainActor
public final class LogStore: ObservableObject {
    public static let shared = LogStore()

    @Published public private(set) var entries: [DeviceLogEntry] = []
    @Published public var filterSource: LogSourceFilter = .all
    @Published public var filterLevel: LogLevelFilter = .all
    @Published public var searchText: String = ""
    @Published public var isAutoScrollEnabled: Bool = true
    @Published public var isPaused: Bool = false

    public let maxCapacity: Int = 2000

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss.SSS"
        return df
    }()

    public init() {}

    // MARK: - Ingestion API

    public func log(_ source: LogSource, level: LogLevel = .info, message: String, uptimeMs: UInt32 = 0) {
        guard !isPaused else { return }

        let cleanMsg = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanMsg.isEmpty else { return }

        let entry = DeviceLogEntry(
            timestamp: Date(),
            uptimeMs: uptimeMs,
            source: source,
            level: level,
            message: cleanMsg
        )

        appendEntry(entry)
    }

    public func appendEntry(_ entry: DeviceLogEntry) {
        entries.append(entry)
        if entries.count > maxCapacity {
            entries.removeFirst(entries.count - maxCapacity)
        }
    }

    public func clear() {
        entries.removeAll()
    }

    // MARK: - Filtered View

    public var filteredEntries: [DeviceLogEntry] {
        entries.filter { entry in
            if filterSource != .all && entry.source.rawValue != filterSource.rawValue {
                return false
            }
            if filterLevel != .all {
                switch filterLevel {
                case .error:
                    if entry.level != .error { return false }
                case .warn:
                    if entry.level != .warn && entry.level != .error { return false }
                case .info:
                    if entry.level == .debug { return false }
                case .debug:
                    break
                case .all:
                    break
                }
            }
            if !searchText.isEmpty {
                return entry.message.localizedCaseInsensitiveContains(searchText)
            }
            return true
        }
    }

    // MARK: - Export

    public func exportLogsText() -> String {
        var output = ""
        for entry in entries {
            let timeStr = Self.dateFormatter.string(from: entry.timestamp)
            output += "[\(timeStr)] [\(entry.source.rawValue)] [\(entry.level.title)] \(entry.message)\n"
        }
        return output
    }

    public func promptExportLogs() {
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.plainText]
        savePanel.canCreateDirectories = true
        savePanel.nameFieldStringValue = "csi_radar_logs_\(Int(Date().timeIntervalSince1970)).log"

        if savePanel.runModal() == .OK, let targetURL = savePanel.url {
            let text = exportLogsText()
            try? text.write(to: targetURL, atomically: true, encoding: .utf8)
            log(.app, level: .info, message: "Exported \(entries.count) logs to \(targetURL.lastPathComponent)")
        }
    }
}

public enum LogSourceFilter: String, CaseIterable, Identifiable {
    case all = "ALL"
    case esp32 = "ESP32"
    case app = "APP"
    case flasher = "FLASHER"

    public var id: String { rawValue }
}

public enum LogLevelFilter: String, CaseIterable, Identifiable {
    case all = "ALL"
    case error = "ERR"
    case warn = "WARN"
    case info = "INFO"
    case debug = "DEBUG"

    public var id: String { rawValue }
}
