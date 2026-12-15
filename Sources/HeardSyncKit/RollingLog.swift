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
        df.dateFormat = "HH:mm:ss.SSS"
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

    public func write(_ message: String) {
        lock.lock()
        let line = "[\(formatter.string(from: Date()))] \(message)"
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
