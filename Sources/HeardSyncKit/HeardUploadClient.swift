// SPDX-License-Identifier: Apache-2.0

import CryptoKit
import Foundation

public enum FileDigest {
    /// Streams a file in 256 KiB chunks to compute lowercase hex SHA-256 without loading the file into RAM.
    public static func sha256Hex(of url: URL) throws -> (hex: String, size: Int64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        var total: Int64 = 0
        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: 256 * 1024)
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
            total += Int64(chunk.count)
        }
        let digest = hasher.finalize()
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return (hex, total)
    }
}

/// Strictly conforms to heard's contracts/ingest-meta.schema.json (schema_version "1.0", additionalProperties: false).
public struct HeardIngestMeta: Encodable, Equatable, Sendable {
    public let schemaVersion: String
    public let sourceType: String
    public let sourceApp: String
    public let deviceName: String?
    public let channelLayout: String
    public let sampleRateHz: Int
    public let codec: String
    public let startedAt: String
    public let endedAt: String?
    public let durationMs: Int64?
    public let sha256: String
    public let externalSource: String
    public let externalId: String

    enum CodingKeys: String, CodingKey {
        case schemaVersion = "schema_version"
        case sourceType = "source_type"
        case sourceApp = "source_app"
        case deviceName = "device_name"
        case channelLayout = "channel_layout"
        case sampleRateHz = "sample_rate_hz"
        case codec
        case startedAt = "started_at"
        case endedAt = "ended_at"
        case durationMs = "duration_ms"
        case sha256
        case externalSource = "external_source"
        case externalId = "external_id"
    }

    public init(item: RecordingItem, sha256: String) {
        self.schemaVersion = "1.0"
        self.sourceType = "offline_bean"
        self.sourceApp = "anker_d3200"
        let trimmedDevice = item.deviceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.deviceName = (trimmedDevice?.isEmpty == false) ? trimmedDevice : "anker_d3200"
        self.channelLayout = "mono_mixed"
        self.sampleRateHz = 48_000
        self.codec = "ogg_opus"

        let start = item.startDate
        self.startedAt = HeardISO8601.string(from: start)
        let durMs = Int64((item.durationSeconds * 1000.0).rounded())
        if durMs > 0 {
            self.durationMs = durMs
            self.endedAt = HeardISO8601.string(from: start.addingTimeInterval(Double(durMs) / 1000.0))
        } else {
            self.durationMs = nil
            self.endedAt = nil
        }
        self.sha256 = sha256.lowercased()
        self.externalSource = "anker_d3200"
        let scope = (item.deviceSerial?.isEmpty == false) ? item.deviceSerial! : "d3200"
        self.externalId = "\(scope):\(item.id)"
    }
}

public enum HeardUploadError: Error, Equatable, LocalizedError {
    case invalidServerURL
    case missingToken
    case missingAudioFile
    case unauthorized
    case payloadTooLarge
    case badRequest(String)
    case serverError(Int, String)
    case invalidResponse(String)

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "heard 服务器地址无效（需 http:// 或 https://）"
        case .missingToken: return "未配置 heard Bearer Token"
        case .missingAudioFile: return "本地音频文件不存在"
        case .unauthorized: return "heard 鉴权失败（401），请检查 HEARD_AUTH_TOKEN"
        case .payloadTooLarge: return "音频体积超过 heard 服务端上传上限（413）"
        case let .badRequest(msg): return "heard 拒绝请求（400）：\(msg)"
        case let .serverError(code, msg): return "heard 服务端错误（\(code)）：\(msg)"
        case let .invalidResponse(msg): return "heard 返回格式异常：\(msg)"
        }
    }
}

private struct ServerIngestResponse: Decodable {
    let job_id: String?
    let session_id: String?
    let asset_id: String?
    let raw_recording_id: String?
    let role: String?
    let deduplicated: Bool?
}

/// Thread-safe cancellation flag callable from any actor or background queue without MainActor isolation assertions.
public final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled: Bool

    public init(_ initial: Bool = false) {
        self.cancelled = initial
    }

    public var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func reset() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }
}

public final class HeardUploadClient: @unchecked Sendable {
    public static let defaultRequestTimeout: TimeInterval = 120
    public static let defaultResourceTimeout: TimeInterval = 1800

    public static func makeDefaultSession() -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = defaultRequestTimeout
        config.timeoutIntervalForResource = defaultResourceTimeout
        return URLSession(configuration: config)
    }

    let session: URLSession

    public init(session: URLSession = HeardUploadClient.makeDefaultSession()) {
        self.session = session
    }

    /// Checks `GET /healthz` reachability (returns server status string such as "ok").
    public func healthCheck(baseURL: String) async throws -> String {
        guard let url = HeardEndpoint.healthURL(base: baseURL) else {
            throw HeardUploadError.invalidServerURL
        }
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = 10
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else {
            throw HeardUploadError.invalidResponse("非 HTTP 响应")
        }
        guard http.statusCode == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HeardUploadError.serverError(http.statusCode, body)
        }
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let status = json["status"] as? String {
            return status
        }
        return "ok"
    }

    /// Streams `multipart/form-data` (`meta` + `audio`) to `POST /api/v1/ingest/upload` via a temporary file
    /// so multi-hour recordings never spike memory. Both HTTP 201 (new) and HTTP 200 (deduplicated) count as verified ACK.
    public func upload(
        item: RecordingItem,
        audioURL: URL,
        baseURL: String,
        token: String,
        onProgress: (@Sendable (Int64, Int64) -> Void)? = nil
    ) async throws -> HeardUploadAck {
        guard let endpoint = HeardEndpoint.uploadURL(base: baseURL) else {
            throw HeardUploadError.invalidServerURL
        }
        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else {
            throw HeardUploadError.missingToken
        }

        // Assemble multipart body & SHA-256 digest on a detached utility thread so 100+ MB files never block @MainActor.
        let prepared = try await Task.detached(priority: .utility) { () -> (boundary: String, bodyFile: URL, bodySize: Int64) in
            dispatchPrecondition(condition: .notOnQueue(.main))
            guard FileManager.default.fileExists(atPath: audioURL.path) else {
                throw HeardUploadError.missingAudioFile
            }

            let sha: String
            if let existing = item.sha256, existing.count == 64 {
                sha = existing.lowercased()
            } else {
                sha = try FileDigest.sha256Hex(of: audioURL).hex
            }

            let meta = HeardIngestMeta(item: item, sha256: sha)
            let metaData = try JSONEncoder().encode(meta)
            let boundary = "HeardAnker-\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"

            let bodyFile = FileManager.default.temporaryDirectory
                .appendingPathComponent("heard-upload-\(item.id)-\(UUID().uuidString).multipart")

            do {
                try Self.writeMultipartFile(
                    to: bodyFile,
                    boundary: boundary,
                    metaJSON: metaData,
                    audioURL: audioURL,
                    filename: "anker_\(item.id).ogg"
                )
                let size = ((try? FileManager.default.attributesOfItem(atPath: bodyFile.path)[.size]) as? NSNumber)?.int64Value ?? 0
                return (boundary, bodyFile, max(size, 1))
            } catch {
                try? FileManager.default.removeItem(at: bodyFile)
                throw error
            }
        }.value

        let boundary = prepared.boundary
        let bodyFile = prepared.bodyFile
        let bodySize = prepared.bodySize
        defer { try? FileManager.default.removeItem(at: bodyFile) }

        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let progressDelegate: UploadTaskProgressDelegate?
        if let onProgress {
            let delegate = UploadTaskProgressDelegate(expectedBytesFallback: bodySize, onProgress: onProgress)
            delegate.emitInitial()
            progressDelegate = delegate
        } else {
            progressDelegate = nil
        }

        let (data, resp) = try await session.upload(for: req, fromFile: bodyFile, delegate: progressDelegate)
        guard let http = resp as? HTTPURLResponse else {
            throw HeardUploadError.invalidResponse("非 HTTP 响应")
        }

        switch http.statusCode {
        case 200, 201:
            progressDelegate?.emitCompletedIfNeeded()
            do {
                let parsed = try JSONDecoder().decode(ServerIngestResponse.self, from: data)
                let jobId = (parsed.job_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let sessionId = (parsed.session_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let assetId = (parsed.asset_id ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let rawTrimmed = parsed.raw_recording_id?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawRecordingId = (rawTrimmed?.isEmpty == false) ? rawTrimmed : nil

                let ack = HeardUploadAck(
                    jobId: jobId,
                    sessionId: sessionId,
                    assetId: assetId,
                    rawRecordingId: rawRecordingId,
                    deduplicated: parsed.deduplicated ?? false,
                    uploadedAt: Date()
                )
                guard ack.isVerified else {
                    throw HeardUploadError.invalidResponse("响应缺少 asset_id / raw_recording_id")
                }
                return ack
            } catch let err as HeardUploadError {
                throw err
            } catch {
                let body = String(data: data, encoding: .utf8) ?? ""
                throw HeardUploadError.invalidResponse("JSON 解析失败：\(body)")
            }
        case 401:
            throw HeardUploadError.unauthorized
        case 413:
            throw HeardUploadError.payloadTooLarge
        case 400:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HeardUploadError.badRequest(body)
        default:
            let body = String(data: data, encoding: .utf8) ?? ""
            throw HeardUploadError.serverError(http.statusCode, body)
        }
    }

    static func writeMultipartFile(
        to dest: URL,
        boundary: String,
        metaJSON: Data,
        audioURL: URL,
        filename: String
    ) throws {
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let out = try FileHandle(forWritingTo: dest)
        defer { try? out.close() }

        func writeStr(_ s: String) throws {
            try out.write(contentsOf: Data(s.utf8))
        }

        // Part 1: meta
        try writeStr("--\(boundary)\r\n")
        try writeStr("Content-Disposition: form-data; name=\"meta\"\r\n")
        try writeStr("Content-Type: application/json\r\n\r\n")
        try out.write(contentsOf: metaJSON)
        try writeStr("\r\n")

        // Part 2: audio
        try writeStr("--\(boundary)\r\n")
        try writeStr("Content-Disposition: form-data; name=\"audio\"; filename=\"\(filename)\"\r\n")
        try writeStr("Content-Type: audio/ogg\r\n\r\n")

        let input = try FileHandle(forReadingFrom: audioURL)
        defer { try? input.close() }
        while true {
            let chunk: Data? = try autoreleasepool {
                try input.read(upToCount: 256 * 1024)
            }
            guard let chunk, !chunk.isEmpty else { break }
            try out.write(contentsOf: chunk)
        }

        try writeStr("\r\n--\(boundary)--\r\n")
    }
}

final class UploadTaskProgressDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let expectedBytesFallback: Int64
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var lastReportedSent: Int64 = -1
    private var lastExpected: Int64

    init(expectedBytesFallback: Int64, onProgress: @escaping @Sendable (Int64, Int64) -> Void) {
        self.expectedBytesFallback = max(1, expectedBytesFallback)
        self.lastExpected = max(1, expectedBytesFallback)
        self.onProgress = onProgress
    }

    func emitInitial() {
        lock.lock()
        lastReportedSent = 0
        let total = lastExpected
        lock.unlock()
        onProgress(0, total)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let expected = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : expectedBytesFallback
        let clampedSent = max(0, totalBytesSent)
        let clampedTotal = max(clampedSent, max(1, expected))

        lock.lock()
        lastReportedSent = clampedSent
        lastExpected = clampedTotal
        lock.unlock()

        onProgress(clampedSent, clampedTotal)
    }

    func emitCompletedIfNeeded() {
        lock.lock()
        let total = lastExpected
        let needsFinal = lastReportedSent < total
        if needsFinal {
            lastReportedSent = total
        }
        lock.unlock()

        if needsFinal {
            onProgress(total, total)
        }
    }
}
