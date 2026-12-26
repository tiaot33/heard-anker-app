// SPDX-License-Identifier: Apache-2.0

import Foundation

public final class RollingLog: @unchecked Sendable {
    public static let shared = RollingLog()

    private let lock = NSLock()
    private var fileURL: URL?
    private var recentLines: [String] = []
    private let maxRecent = 400
    private let maxFileBytes: UInt64 = 1_048_576
    private let formatter: DateFormatter

    public init() {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MM-dd HH:mm:ss.SSS"
        self.formatter = df
    }

    public func configure(fileURL: URL) {
        lock.lock()
        defer { lock.unlock() }
        self.fileURL = fileURL
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let existing = try? String(contentsOf: fileURL, encoding: .utf8) {
            recentLines = Array(existing.split(separator: "\n", omittingEmptySubsequences: true).suffix(maxRecent).map(String.init))
        }
    }

    public func write(_ message: String, at date: Date = Date()) {
        lock.lock()
        let line = "[\(formatter.string(from: date))] \(message)"
        recentLines.append(line)
        if recentLines.count > maxRecent {
            recentLines.removeFirst(recentLines.count - maxRecent)
        }
        let url = fileURL
        lock.unlock()

        guard let url else { return }
        appendToDisk(line: line + "\n", url: url)
    }

    public func snapshot() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return recentLines
    }

    public func clear() {
        lock.lock()
        recentLines.removeAll()
        let url = fileURL
        lock.unlock()
        if let url { try? FileManager.default.removeItem(at: url) }
    }

    private func appendToDisk(line: String, url: URL) {
        let fm = FileManager.default
        if let attrs = try? fm.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? UInt64, size > maxFileBytes {
            try? fm.removeItem(at: url)
        }
        if !fm.fileExists(atPath: url.path) {
            fm.createFile(atPath: url.path, contents: nil)
        }
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        defer { try? h.close() }
        _ = try? h.seekToEnd()
        try? h.write(contentsOf: Data(line.utf8))
    }
}

public enum LogCategory: String, Equatable, CaseIterable, Sendable {
    case error
    case wifi
    case ble
    case verify
    case upload
    case general

    public var badgeTitle: String {
        switch self {
        case .error: return "错误"
        case .wifi: return "Wi-Fi"
        case .ble: return "BLE"
        case .verify: return "校验"
        case .upload: return "入库"
        case .general: return "系统"
        }
    }

    public static func classify(_ message: String) -> LogCategory {
        let errorKeywords = ["失败", "错误", "出错", "中断", "异常", "err=", "拒绝"]
        if errorKeywords.contains(where: { message.contains($0) }) {
            return .error
        }

        let uploadKeywords = ["上传 heard 成功", "已入库", "ACK"]
        if uploadKeywords.contains(where: { message.contains($0) }) {
            return .upload
        }

        let verifyKeywords = ["落盘校验", "全解码", "SHA256"]
        if verifyKeywords.contains(where: { message.contains($0) }) {
            return .verify
        }

        let wifiKeywords = ["Wi-Fi", "Wi\u{2011}Fi", "WSS", "热点", "SoftAP", "网段"]
        if wifiKeywords.contains(where: { message.contains($0) }) {
            return .wifi
        }

        let bleKeywords = ["BLE", "蓝牙", "连接", "握手", "扫描", "录音豆"]
        if bleKeywords.contains(where: { message.contains($0) }) {
            return .ble
        }

        return .general
    }
}

public enum LogFilter: String, Equatable, CaseIterable, Identifiable, Sendable {
    case all
    case error
    case wifi
    case ble

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: return "全部"
        case .error: return "错误"
        case .wifi: return "Wi-Fi"
        case .ble: return "BLE"
        }
    }

    public func matches(_ entry: LogEntry) -> Bool {
        switch self {
        case .all: return true
        case .error: return entry.category == .error
        case .wifi: return entry.category == .wifi
        case .ble: return entry.category == .ble
        }
    }
}

public struct LogEntry: Equatable, Sendable {
    public let rawLine: String
    public let timestamp: String
    public let message: String
    public let category: LogCategory

    public init(rawLine: String, timestamp: String, message: String, category: LogCategory) {
        self.rawLine = rawLine
        self.timestamp = timestamp
        self.message = message
        self.category = category
    }

    public static func parse(_ rawLine: String) -> LogEntry {
        if rawLine.hasPrefix("["),
           let closeRange = rawLine.range(of: "] ") {
            let tsStart = rawLine.index(after: rawLine.startIndex)
            let tsCandidate = String(rawLine[tsStart..<closeRange.lowerBound])
            let isTimestamp = !tsCandidate.isEmpty && tsCandidate.contains(":") && tsCandidate.allSatisfy {
                $0.isNumber || $0 == "-" || $0 == " " || $0 == ":" || $0 == "."
            }
            if isTimestamp {
                let msg = String(rawLine[closeRange.upperBound...])
                return LogEntry(
                    rawLine: rawLine,
                    timestamp: tsCandidate,
                    message: msg,
                    category: LogCategory.classify(msg)
                )
            }
        }
        return LogEntry(
            rawLine: rawLine,
            timestamp: "",
            message: rawLine,
            category: LogCategory.classify(rawLine)
        )
    }
}
