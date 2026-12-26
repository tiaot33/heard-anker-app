// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanKit

public struct HeardUploadAck: Codable, Equatable, Sendable {
    public let jobId: String
    public let sessionId: String
    public let assetId: String
    public let rawRecordingId: String?
    public let deduplicated: Bool
    public let uploadedAt: Date

    public init(
        jobId: String,
        sessionId: String,
        assetId: String,
        rawRecordingId: String? = nil,
        deduplicated: Bool = false,
        uploadedAt: Date = Date()
    ) {
        self.jobId = jobId
        self.sessionId = sessionId
        self.assetId = assetId
        self.rawRecordingId = rawRecordingId
        self.deduplicated = deduplicated
        self.uploadedAt = uploadedAt
    }

    /// Canonical server-side record identifier: prefers non-empty `assetId`, falling back to non-empty `rawRecordingId` (Lifelog `role: "raw"` mode).
    public var verifiedIdentifier: String? {
        let trimmedAsset = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedAsset.isEmpty {
            return trimmedAsset
        }
        if let trimmedRaw = rawRecordingId?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmedRaw.isEmpty {
            return trimmedRaw
        }
        return nil
    }

    public var isVerified: Bool {
        verifiedIdentifier != nil
    }
}

public enum UploadState: Codable, Equatable, Sendable {
    case notDownloaded
    case pendingUpload
    case uploading
    case uploaded(HeardUploadAck)
    case failed(String)

    public var ack: HeardUploadAck? {
        if case let .uploaded(ack) = self { return ack }
        return nil
    }

    public var isUploaded: Bool { ack != nil }
}

public struct RecordingItem: Codable, Identifiable, Equatable, Sendable {
    public let id: UInt32
    public var durationMs: UInt32
    public var endTime: UInt32?
    public var onRecorder: Bool
    public var downloaded: Bool
    public var verifiedDurationSeconds: Double?
    public var sha256: String?
    public var fileSizeBytes: Int64?
    /// Double-tap hardware bookmark timestamps (seconds relative to recording start).
    public var marks: [Double]
    public var deviceSerial: String?
    public var deviceName: String?
    public var uploadState: UploadState
    public var deletedFromRecorderAt: Date?

    public init(
        id: UInt32,
        durationMs: UInt32,
        endTime: UInt32? = nil,
        onRecorder: Bool = true,
        downloaded: Bool = false,
        verifiedDurationSeconds: Double? = nil,
        sha256: String? = nil,
        fileSizeBytes: Int64? = nil,
        marks: [Double] = [],
        deviceSerial: String? = nil,
        deviceName: String? = nil,
        uploadState: UploadState = .notDownloaded,
        deletedFromRecorderAt: Date? = nil
    ) {
        self.id = id
        self.durationMs = durationMs
        self.endTime = endTime
        self.onRecorder = onRecorder
        self.downloaded = downloaded
        self.verifiedDurationSeconds = verifiedDurationSeconds
        self.sha256 = sha256
        self.fileSizeBytes = fileSizeBytes
        self.marks = marks
        self.deviceSerial = deviceSerial
        self.deviceName = deviceName
        self.uploadState = uploadState
        self.deletedFromRecorderAt = deletedFromRecorderAt
    }

    public var startDate: Date {
        if id > 1_500_000_000 {
            return Date(timeIntervalSince1970: TimeInterval(id))
        }
        return Date(timeIntervalSince1970: 0)
    }

    public var durationSeconds: Double {
        verifiedDurationSeconds ?? (Double(durationMs) / 1000.0)
    }

    public var recordingFile: RecordingFile {
        RecordingFile(id: id, endTime: endTime, durationMs: durationMs)
    }

    /// Real disk file size in bytes when downloaded, or estimated 64 kbps Opus payload size when not yet downloaded.
    public var displaySizeBytes: Int64 {
        if let actual = fileSizeBytes, actual > 0 {
            return actual
        }
        return Int64(SyncEstimate.audioBytes(durationMs: Double(durationMs)).rounded())
    }

    public var formattedSize: String {
        Self.formatByteSize(displaySizeBytes)
    }

    public static func formatByteSize(_ bytes: Int64) -> String {
        let b = max(0, Double(bytes))
        if b >= 1_000_000 {
            return String(format: "%.1f MB", b / 1_000_000.0)
        } else if b >= 1_000 {
            return String(format: "%.0f KB", b / 1_000.0)
        } else {
            return "\(Int(b)) B"
        }
    }
}

public struct MarksSidecar: Codable, Equatable, Sendable {
    public let fileId: UInt32
    public let startedAt: String
    public let marksSeconds: [Double]
}

public enum SpoolFinalizeError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case corruptedCache(String)
    case decodeVerificationFailed

    public var description: String {
        switch self {
        case let .corruptedCache(reason):
            return "下载校验被拒绝：\(reason)"
        case .decodeVerificationFailed:
            return "本地 Ogg Opus 全量解码校验失败"
        }
    }

    public var errorDescription: String? { description }
}

public enum SpoolFinalizeDisposition: Equatable, Sendable {
    case completed(decodedSeconds: Double, frames: Int, filled: Int, marksCount: Int, sha256Prefix: String)
    case preservedPartial(stopBatch: Bool, notice: String?)
}

/// Persists downloaded audio metadata, double-tap marks, and heard upload ACKs in a single atomic JSON index.
/// ponytail: single JSON index is plenty for thousands of recordings; switch to SQLite only if >10k items cause lag.
public final class RecordingStore {
    public let rootURL: URL
    public let audioDirURL: URL
    public let spoolDirURL: URL
    public let indexURL: URL
    public private(set) var items: [RecordingItem] = []

    private let fm = FileManager.default
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(rootURL: URL) throws {
        self.rootURL = rootURL
        self.audioDirURL = rootURL.appendingPathComponent("audio", isDirectory: true)
        self.spoolDirURL = rootURL.appendingPathComponent("spool", isDirectory: true)
        self.indexURL = rootURL.appendingPathComponent("recordings.json")

        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        self.encoder = enc

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        self.decoder = dec

        try fm.createDirectory(at: audioDirURL, withIntermediateDirectories: true)
        try fm.createDirectory(at: spoolDirURL, withIntermediateDirectories: true)
        load()
    }

    public func audioURL(for id: UInt32) -> URL {
        audioDirURL.appendingPathComponent("\(id).ogg")
    }

    public func marksSidecarURL(for id: UInt32) -> URL {
        audioDirURL.appendingPathComponent("\(id).marks.json")
    }

    public func spoolURL(for id: UInt32) -> URL {
        spoolDirURL.appendingPathComponent("\(id).part")
    }

    public func item(for id: UInt32) -> RecordingItem? {
        items.first { $0.id == id }
    }

    /// Lightweight O(1) `stat`-based estimate of cached partial download progress (`0.0...1.0`) from `<id>.part`.
    /// Each record in `FrameSpool` is `FrameSpool.recordSize` (164 bytes = 4-byte `seq` + 160-byte 20ms Opus frame).
    /// Returns `nil` when already downloaded, when no `.part` file exists, when `< 1` complete record is present, or when `durationMs == 0`.
    public func cachedSpoolFraction(for item: RecordingItem) -> Double? {
        guard !item.downloaded else { return nil }
        return Self.estimateSpoolFraction(spoolURL: spoolURL(for: item.id), durationMs: item.durationMs)
    }

    public static func estimateSpoolFraction(spoolURL: URL, durationMs: UInt32) -> Double? {
        guard durationMs > 0,
              let attrs = try? FileManager.default.attributesOfItem(atPath: spoolURL.path),
              let rawSize = (attrs[.size] as? NSNumber)?.int64Value,
              rawSize >= Int64(FrameSpool.recordSize) else {
            return nil
        }
        let cachedFrames = Double(rawSize / Int64(FrameSpool.recordSize))
        let expectedFrames = Double(durationMs) / 20.0
        guard expectedFrames > 0, cachedFrames > 0 else { return nil }
        return min(1.0, max(0.0, cachedFrames / expectedFrames))
    }

    public func pendingDownloads() -> [RecordingItem] {
        items.filter { $0.onRecorder && !$0.downloaded }.sorted { $0.id > $1.id }
    }

    public func pendingUploads(includeFailed: Bool = true) -> [RecordingItem] {
        items.filter { item in
            guard item.downloaded, !item.uploadState.isUploaded, fm.fileExists(atPath: audioURL(for: item.id).path) else {
                return false
            }
            if !includeFailed, case .failed = item.uploadState {
                return false
            }
            return true
        }.sorted { $0.id < $1.id }
    }

    public func mergeDeviceFiles(_ files: [RecordingFile], deviceSerial: String?, deviceName: String?) {
        let onDeviceIds = Set(files.map(\.id))
        var byId = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })

        for id in byId.keys where !onDeviceIds.contains(id) {
            byId[id]?.onRecorder = false
        }

        for f in files {
            if var existing = byId[f.id] {
                existing.onRecorder = true
                if f.durationMs > 0 { existing.durationMs = f.durationMs }
                if let end = f.endTime { existing.endTime = end }
                if let serial = deviceSerial, !serial.isEmpty { existing.deviceSerial = serial }
                if let name = deviceName, !name.isEmpty { existing.deviceName = name }
                byId[f.id] = existing
            } else {
                byId[f.id] = RecordingItem(
                    id: f.id,
                    durationMs: f.durationMs,
                    endTime: f.endTime,
                    onRecorder: true,
                    downloaded: false,
                    deviceSerial: deviceSerial,
                    deviceName: deviceName,
                    uploadState: .notDownloaded
                )
            }
        }

        // Drop ghost items that were never downloaded and are no longer on the recorder
        items = byId.values
            .filter { $0.onRecorder || $0.downloaded }
            .sorted { $0.id > $1.id }
        save()
    }

    public func recordCompletedDownload(
        file: RecordingFile,
        verifiedDuration: Double,
        sha256: String,
        fileSize: Int64,
        marks: [Double],
        deviceSerial: String?,
        deviceName: String?
    ) throws {
        var existing = item(for: file.id) ?? RecordingItem(
            id: file.id,
            durationMs: file.durationMs,
            endTime: file.endTime,
            onRecorder: true
        )
        existing.durationMs = file.durationMs > 0 ? file.durationMs : UInt32(max(0, (verifiedDuration * 1000).rounded()))
        if let end = file.endTime { existing.endTime = end }
        existing.downloaded = true
        existing.verifiedDurationSeconds = verifiedDuration
        existing.sha256 = sha256
        existing.fileSizeBytes = fileSize
        existing.marks = marks.sorted()
        if let serial = deviceSerial, !serial.isEmpty { existing.deviceSerial = serial }
        if let name = deviceName, !name.isEmpty { existing.deviceName = name }
        if !existing.uploadState.isUploaded {
            existing.uploadState = .pendingUpload
        }
        upsert(existing)

        // Persist double-tap marks sidecar next to audio
        if !existing.marks.isEmpty {
            let sidecar = MarksSidecar(
                fileId: existing.id,
                startedAt: HeardISO8601.string(from: existing.startDate),
                marksSeconds: existing.marks
            )
            let data = try encoder.encode(sidecar)
            try data.write(to: marksSidecarURL(for: existing.id), options: .atomic)
        }
    }

    public func markUploading(fileId: UInt32) {
        guard var it = item(for: fileId), !it.uploadState.isUploaded else { return }
        it.uploadState = .uploading
        upsert(it)
    }

    public func markUploaded(fileId: UInt32, ack: HeardUploadAck) {
        guard var it = item(for: fileId) else { return }
        it.uploadState = .uploaded(ack)
        upsert(it)
    }

    public func markUploadFailed(fileId: UInt32, message: String) {
        guard var it = item(for: fileId), !it.uploadState.isUploaded else { return }
        it.uploadState = .failed(message)
        upsert(it)
    }

    public func markDeletedFromRecorder(fileId: UInt32, at date: Date = Date()) {
        guard var it = item(for: fileId) else { return }
        it.onRecorder = false
        it.deletedFromRecorderAt = date
        upsert(it)
    }

    public func removeLocalAudio(fileId: UInt32) {
        try? fm.removeItem(at: audioURL(for: fileId))
        try? fm.removeItem(at: marksSidecarURL(for: fileId))
        try? fm.removeItem(at: spoolURL(for: fileId))
        try? fm.removeItem(at: spoolURL(for: fileId).appendingPathExtension("marks"))
    }

    /// Safely finalizes a `FrameSpool` download attempt off the main thread:
    /// - Preserves `.part` and `.marks` whenever the recorder reports transient busy (`deviceError`, e.g. `err=4`),
    ///   residual stream (`wrongFile`, `resumeMismatch`), or connection interruption (`TransferRecovery.keepsPartial`).
    /// - Executes heavy Ogg muxing, full Opus decode duration verification, and SHA-256 streaming digest on a detached
    ///   background utility task so 70–150 MB recordings never block `@MainActor`.
    public func finalizeSpoolDownload(
        item: RecordingItem,
        spool: FrameSpool,
        result: DownloadResult,
        deviceSerial: String?,
        deviceName: String?,
        onBeginVerifying: (@MainActor @Sendable () -> Void)? = nil
    ) async throws -> SpoolFinalizeDisposition {
        let partURL = spoolURL(for: item.id)
        let partMarksURL = partURL.appendingPathExtension("marks")

        switch result.stop {
        case .deviceError:
            await Task.detached(priority: .utility) { spool.close() }.value
            let errLabel = result.head.map { "err=\($0.errorCode)" } ?? "设备忙"
            return .preservedPartial(
                stopBatch: true,
                notice: "录音豆正忙（\(errLabel)），已保留断点缓存，稍后自动续传"
            )
        case .wrongFile, .resumeMismatch:
            await Task.detached(priority: .utility) { spool.close() }.value
            return .preservedPartial(
                stopBatch: true,
                notice: "录音豆仍在清理上一条传输流，已保留断点缓存，稍后续传"
            )
        default:
            break
        }

        if case let .rejected(reason) = result.check.verdict {
            let hasCorruptCachedFrames = result.received.count >= 50
                && result.tocConsistency < DownloadCheck.minTOCConsistency
            let shouldKeep = TransferRecovery.keepsPartial(stop: result.stop, verdict: result.check.verdict)
                && !hasCorruptCachedFrames
            await Task.detached(priority: .utility) {
                spool.close()
                if !shouldKeep {
                    try? FileManager.default.removeItem(at: partURL)
                    try? FileManager.default.removeItem(at: partMarksURL)
                }
            }.value
            if shouldKeep {
                let shouldStopBatch = result.stop == .disconnected || result.stop == .cancelled || result.stop == .clockJump
                return .preservedPartial(
                    stopBatch: shouldStopBatch,
                    notice: "下载暂未完成：\(reason)（已保留断点缓存）"
                )
            }
            throw SpoolFinalizeError.corruptedCache(reason)
        }

        guard result.check.verdict.isUsable, let firstSeq = result.received.first, let lastSeq = result.received.last else {
            await Task.detached(priority: .utility) { spool.close() }.value
            let shouldStopBatch = result.stop == .cancelled || result.stop == .disconnected || result.stop == .clockJump
            return .preservedPartial(stopBatch: shouldStopBatch, notice: nil)
        }

        await onBeginVerifying?()

        let dest = audioURL(for: item.id)
        let frameCount = max(result.check.expectedFrames, Int(lastSeq - firstSeq) + 1)

        let verified = try await Task.detached(priority: .utility) { () -> (
            frames: Int,
            filled: Int,
            decodedSeconds: Double,
            shaHex: String,
            fileSize: Int64,
            markSeconds: [Double]
        ) in
            dispatchPrecondition(condition: .notOnQueue(.main))
            let markSeqs = spool.marks
            let written: (frames: Int, filled: Int)
            do {
                written = try spool.writeOgg(to: dest, first: firstSeq, count: frameCount)
                spool.close()
            } catch {
                spool.close()
                throw error
            }

            guard let decodedSeconds = LocalAudio.decodedSeconds(dest), decodedSeconds > 0 else {
                try? FileManager.default.removeItem(at: dest)
                throw SpoolFinalizeError.decodeVerificationFailed
            }

            let digest = try FileDigest.sha256Hex(of: dest)
            let markSeconds = markSeqs.map { SliceFlags.seconds(seq: $0, firstSeq: firstSeq) }
            return (written.frames, written.filled, decodedSeconds, digest.hex, digest.size, markSeconds)
        }.value

        try recordCompletedDownload(
            file: item.recordingFile,
            verifiedDuration: verified.decodedSeconds,
            sha256: verified.shaHex,
            fileSize: verified.fileSize,
            marks: verified.markSeconds,
            deviceSerial: deviceSerial,
            deviceName: deviceName
        )

        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: partURL)
            try? FileManager.default.removeItem(at: partMarksURL)
        }.value

        return .completed(
            decodedSeconds: verified.decodedSeconds,
            frames: verified.frames,
            filled: verified.filled,
            marksCount: verified.markSeconds.count,
            sha256Prefix: String(verified.shaHex.prefix(12))
        )
    }

    private func upsert(_ updated: RecordingItem) {
        if let idx = items.firstIndex(where: { $0.id == updated.id }) {
            items[idx] = updated
        } else {
            items.append(updated)
            items.sort { $0.id > $1.id }
        }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              var decoded = try? decoder.decode([RecordingItem].self, from: data) else {
            items = []
            return
        }
        var didMutate = false
        for i in decoded.indices {
            // Reset any interrupted in-flight uploading state from a prior process crash/kill
            if case .uploading = decoded[i].uploadState {
                decoded[i].uploadState = .pendingUpload
                didMutate = true
            }
            // Backfill missing fileSizeBytes via O(1) stat if downloaded Ogg exists on disk
            if decoded[i].downloaded, (decoded[i].fileSizeBytes == nil || decoded[i].fileSizeBytes == 0) {
                let path = audioURL(for: decoded[i].id).path
                if let attrs = try? fm.attributesOfItem(atPath: path),
                   let size = (attrs[.size] as? NSNumber)?.int64Value,
                   size > 0 {
                    decoded[i].fileSizeBytes = size
                    didMutate = true
                }
            }
        }
        items = decoded.sorted { $0.id > $1.id }
        if didMutate {
            save()
        }
    }

    private func save() {
        if let data = try? encoder.encode(items) {
            try? data.write(to: indexURL, options: .atomic)
        }
    }
}

public enum HeardISO8601 {
    public static func string(from date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        fmt.timeZone = TimeZone(secondsFromGMT: 0)
        return fmt.string(from: date)
    }
}
