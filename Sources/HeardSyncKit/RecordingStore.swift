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
}

public struct MarksSidecar: Codable, Equatable, Sendable {
    public let fileId: UInt32
    public let startedAt: String
    public let marksSeconds: [Double]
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

    public func pendingDownloads() -> [RecordingItem] {
        items.filter { $0.onRecorder && !$0.downloaded }.sorted { $0.id > $1.id }
    }

    public func pendingUploads() -> [RecordingItem] {
        items.filter {
            $0.downloaded && !$0.uploadState.isUploaded && fm.fileExists(atPath: audioURL(for: $0.id).path)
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
        // Reset any interrupted in-flight uploading state from a prior process crash/kill
        for i in decoded.indices {
            if case .uploading = decoded[i].uploadState {
                decoded[i].uploadState = .pendingUpload
            }
        }
        items = decoded.sorted { $0.id > $1.id }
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
