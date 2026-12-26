// SPDX-License-Identifier: Apache-2.0

import Foundation
@testable import OpenBeanKit
import XCTest
@testable import HeardSyncKit

final class HeardSyncKitTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HeardSyncKitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    // MARK: - Endpoint & Meta Schema

    func testEndpointNormalization() {
        XCTAssertEqual(HeardEndpoint.defaultPort, 4327)
        XCTAssertEqual(
            HeardEndpoint.uploadURL(base: "http://192.168.1.50:4327/")?.absoluteString,
            "http://192.168.1.50:4327/api/v1/ingest/upload"
        )
        XCTAssertEqual(
            HeardEndpoint.healthURL(base: "https://heard.tail.ts.net")?.absoluteString,
            "https://heard.tail.ts.net/healthz"
        )
        XCTAssertNil(HeardEndpoint.uploadURL(base: "ftp://example.com"))
        XCTAssertNil(HeardEndpoint.uploadURL(base: "   "))
    }

    func testIngestMetaStrictlyMatchesHeardSchema() throws {
        let item = RecordingItem(
            id: 1_765_700_000,
            durationMs: 120_000,
            onRecorder: true,
            downloaded: true,
            verifiedDurationSeconds: 120.0,
            sha256: String(repeating: "a", count: 64),
            deviceSerial: "sn123456",
            deviceName: "soundcore Work"
        )
        let meta = HeardIngestMeta(item: item, sha256: String(repeating: "A", count: 64))
        let data = try JSONEncoder().encode(meta)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        // Only keys allowed by heard/contracts/ingest-meta.schema.json (additionalProperties: false)
        let allowedKeys: Set<String> = [
            "schema_version", "session_client_id", "chunk_index", "is_final_chunk",
            "source_type", "source_app", "device_name", "channel_layout",
            "sample_rate_hz", "codec", "started_at", "ended_at", "duration_ms",
            "sha256", "title_hint", "tags", "external_source", "external_id",
        ]
        XCTAssertTrue(Set(json.keys).isSubset(of: allowedKeys), "Unexpected keys: \(Set(json.keys).subtracting(allowedKeys))")
        XCTAssertEqual(json["schema_version"] as? String, "1.0")
        XCTAssertEqual(json["source_type"] as? String, "offline_bean")
        XCTAssertEqual(json["channel_layout"] as? String, "mono_mixed")
        XCTAssertEqual(json["codec"] as? String, "ogg_opus")
        XCTAssertEqual(json["sample_rate_hz"] as? Int, 48_000)
        XCTAssertEqual(json["sha256"] as? String, String(repeating: "a", count: 64))
        XCTAssertEqual(json["external_source"] as? String, "anker_d3200")
        XCTAssertEqual(json["external_id"] as? String, "sn123456:1765700000")
        XCTAssertEqual(json["duration_ms"] as? Int, 120_000)
        XCTAssertNotNil(json["started_at"] as? String)
        XCTAssertNotNil(json["ended_at"] as? String)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains(":null"))

        // Even with zero duration and nil deviceName, optional fields must be omitted (never null)
        let minimalItem = RecordingItem(id: 1_765_700_000, durationMs: 0, onRecorder: true, downloaded: true)
        let minimalData = try JSONEncoder().encode(HeardIngestMeta(item: minimalItem, sha256: String(repeating: "b", count: 64)))
        XCTAssertFalse(String(decoding: minimalData, as: UTF8.self).contains("null"))
    }

    // MARK: - Store & Marks Persistence

    func testRecordingStorePersistsDownloadsMarksAndResetsInFlightUploads() throws {
        let store = try RecordingStore(rootURL: tempDir)
        let file = RecordingFile(id: 1_765_700_100, endTime: 1_765_700_160, durationMs: 60_000)
        store.mergeDeviceFiles([file], deviceSerial: "d3200abc", deviceName: "D3200")
        XCTAssertEqual(store.pendingDownloads().count, 1)

        let audioPath = store.audioURL(for: file.id)
        let payload = Data("OggS-fake-audio".utf8)
        try payload.write(to: audioPath)
        let digest = try FileDigest.sha256Hex(of: audioPath)

        try store.recordCompletedDownload(
            file: file,
            verifiedDuration: 60.02,
            sha256: digest.hex,
            fileSize: digest.size,
            marks: [12.4, 3.2],
            deviceSerial: "d3200abc",
            deviceName: "D3200"
        )
        XCTAssertEqual(store.pendingDownloads().count, 0)
        XCTAssertEqual(store.pendingUploads().count, 1)
        XCTAssertEqual(store.item(for: file.id)?.marks, [3.2, 12.4])
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.marksSidecarURL(for: file.id).path))

        store.markUploading(fileId: file.id)

        // Simulate app restart while upload was in-flight: must reset to pendingUpload
        let reloaded = try RecordingStore(rootURL: tempDir)
        XCTAssertEqual(reloaded.item(for: file.id)?.uploadState, .pendingUpload)
        XCTAssertEqual(reloaded.pendingUploads().count, 1)
        XCTAssertEqual(reloaded.pendingUploads(includeFailed: false).count, 1)

        // Failed items must be excluded when includeFailed == false (e.g. interrupted BLE sync auto-upload),
        // while remaining included for manual retry (includeFailed == true)
        reloaded.markUploadFailed(fileId: file.id, message: "请求超时")
        XCTAssertEqual(reloaded.pendingUploads(includeFailed: false).count, 0)
        XCTAssertEqual(reloaded.pendingUploads(includeFailed: true).count, 1)
        XCTAssertEqual(reloaded.pendingUploads().count, 1)
    }

    // MARK: - Two-Phase Deletion Safety

    func testTwoPhaseDeleteRefusesBeforeServerAck() {
        var item = RecordingItem(
            id: 1_765_700_200,
            durationMs: 60_000,
            onRecorder: true,
            downloaded: true,
            verifiedDurationSeconds: 60.0,
            uploadState: .pendingUpload
        )

        // Phase 1 passes, Phase 2 blocks
        XCTAssertEqual(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 60.0, recorderRecording: false, busy: false),
            .notUploaded
        )

        // Phase 1 duration mismatch blocks before Phase 2
        item.uploadState = .uploaded(HeardUploadAck(jobId: "j1", sessionId: "s1", assetId: "a1"))
        XCTAssertEqual(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 45.0, recorderRecording: false, busy: false),
            .localGate(.durationMismatch(local: 45.0, expected: 60.0))
        )

        // Recording active blocks
        XCTAssertEqual(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 60.0, recorderRecording: true, busy: false),
            .localGate(.recording)
        )

        // Both Phase 1 and Phase 2 satisfied -> allowed
        XCTAssertNil(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 60.2, recorderRecording: false, busy: false)
        )

        // Long Lifelog recording ACK (role: "raw", empty assetId/sessionId, non-empty rawRecordingId) -> verified & allowed
        let lifelogAck = HeardUploadAck(jobId: "job-raw-1", sessionId: "", assetId: "", rawRecordingId: "raw-001")
        XCTAssertEqual(lifelogAck.verifiedIdentifier, "raw-001")
        XCTAssertTrue(lifelogAck.isVerified)
        item.uploadState = .uploaded(lifelogAck)
        XCTAssertNil(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 60.2, recorderRecording: false, busy: false)
        )

        // Unverified ACK (both assetId and rawRecordingId empty) -> blocked
        let emptyAck = HeardUploadAck(jobId: "job-empty", sessionId: "", assetId: "", rawRecordingId: "  ")
        XCTAssertNil(emptyAck.verifiedIdentifier)
        XCTAssertFalse(emptyAck.isVerified)
        item.uploadState = .uploaded(emptyAck)
        XCTAssertEqual(
            TwoPhaseDeletePolicy.check(item: item, localDecodedSeconds: 60.2, recorderRecording: false, busy: false),
            .notUploaded
        )

        // LocalizedError surfaces clear Chinese business copy rather than Swift enum reflection error codes
        let notUploadedErr: any Error = TwoPhaseDeletePolicy.Refusal.notUploaded
        XCTAssertEqual(notUploadedErr.localizedDescription, "尚未收到 heard 服务端上传确认，禁止删除录音豆原音")
        XCTAssertFalse(notUploadedErr.localizedDescription.contains("HeardSyncKit."))

        let localGateErr: any Error = TwoPhaseDeletePolicy.Refusal.localGate(.recording)
        XCTAssertEqual(localGateErr.localizedDescription, "录音豆正在录音，录完再删")
        XCTAssertFalse(localGateErr.localizedDescription.contains("OpenBeanKit."))
    }

    // MARK: - Multipart Streaming Upload Client

    func testUploadStreamsMultipartAndParses201And200Deduplicated() async throws {
        let audioURL = tempDir.appendingPathComponent("1765700300.ogg")
        let audioBytes = Data("OggS\u{00}\u{02}test-opus-stream".utf8)
        try audioBytes.write(to: audioURL)
        let digest = try FileDigest.sha256Hex(of: audioURL)

        let item = RecordingItem(
            id: 1_765_700_300,
            durationMs: 10_000,
            onRecorder: true,
            downloaded: true,
            verifiedDurationSeconds: 10.0,
            sha256: digest.hex,
            deviceSerial: "sn01",
            deviceName: "Anker D3200"
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = HeardUploadClient(session: URLSession(configuration: config))

        // Case 1: 201 Created
        var capturedAuth: String?
        var capturedContentType: String?
        var capturedBody: Data?
        MockURLProtocol.handler = { req, body in
            capturedAuth = req.value(forHTTPHeaderField: "Authorization")
            capturedContentType = req.value(forHTTPHeaderField: "Content-Type")
            capturedBody = body
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let json = #"{"job_id":"job-1","session_id":"sess-1","asset_id":"asset-1","deduplicated":false,"status":"queued"}"#
            return (resp, Data(json.utf8))
        }

        let ack1 = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "secret-tok")
        XCTAssertEqual(capturedAuth, "Bearer secret-tok")
        XCTAssertTrue(capturedContentType?.hasPrefix("multipart/form-data; boundary=HeardAnker-") == true)
        let bodyString = String(decoding: try XCTUnwrap(capturedBody), as: UTF8.self)
        XCTAssertTrue(bodyString.contains("name=\"meta\""))
        XCTAssertTrue(bodyString.contains("name=\"audio\"; filename=\"anker_1765700300.ogg\""))
        XCTAssertTrue(bodyString.contains(digest.hex))
        XCTAssertTrue(bodyString.contains("test-opus-stream"))
        XCTAssertEqual(ack1.assetId, "asset-1")
        XCTAssertFalse(ack1.deduplicated)

        // Case 2: 200 OK deduplicated
        MockURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"job_id":"job-1","session_id":"sess-1","asset_id":"asset-1","deduplicated":true,"status":"queued"}"#
            return (resp, Data(json.utf8))
        }
        let ack2 = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "secret-tok")
        XCTAssertTrue(ack2.deduplicated)
        XCTAssertEqual(ack2.assetId, "asset-1")

        // Case 3: 401 Unauthorized
        MockURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"error":"unauthorized"}"#.utf8))
        }
        do {
            _ = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "bad")
            XCTFail("Expected unauthorized")
        } catch let err as HeardUploadError {
            XCTAssertEqual(err, .unauthorized)
        }

        // Case 4: Lifelog continuous recording (role: "raw", empty asset_id & session_id, non-empty raw_recording_id) 201 & 200
        MockURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let json = #"{"role":"raw","job_id":"job_lifelog_1","session_id":"","asset_id":"","raw_recording_id":"raw-001","deduplicated":false,"status":"queued"}"#
            return (resp, Data(json.utf8))
        }
        let rawAck201 = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "secret-tok")
        XCTAssertEqual(rawAck201.assetId, "")
        XCTAssertEqual(rawAck201.sessionId, "")
        XCTAssertEqual(rawAck201.rawRecordingId, "raw-001")
        XCTAssertEqual(rawAck201.verifiedIdentifier, "raw-001")
        XCTAssertTrue(rawAck201.isVerified)
        XCTAssertFalse(rawAck201.deduplicated)

        MockURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            let json = #"{"role":"raw","raw_recording_id":"raw-001","deduplicated":true}"#
            return (resp, Data(json.utf8))
        }
        let rawAck200 = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "secret-tok")
        XCTAssertEqual(rawAck200.rawRecordingId, "raw-001")
        XCTAssertEqual(rawAck200.verifiedIdentifier, "raw-001")
        XCTAssertTrue(rawAck200.isVerified)
        XCTAssertTrue(rawAck200.deduplicated)

        // Case 5: Both asset_id and raw_recording_id empty -> must reject as invalidResponse
        MockURLProtocol.handler = { req, _ in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let json = #"{"job_id":"job-x","session_id":"","asset_id":"","raw_recording_id":""}"#
            return (resp, Data(json.utf8))
        }
        do {
            _ = try await client.upload(item: item, audioURL: audioURL, baseURL: "http://127.0.0.1:4327", token: "secret-tok")
            XCTFail("Expected invalidResponse when both asset_id and raw_recording_id are empty")
        } catch let err as HeardUploadError {
            XCTAssertEqual(err, .invalidResponse("响应缺少 asset_id / raw_recording_id"))
        }
    }

    func testDefaultUploadClientSessionTimeoutsAndCancelFlagThreadSafety() async {
        let defaultClient = HeardUploadClient()
        XCTAssertEqual(defaultClient.session.configuration.timeoutIntervalForRequest, 120)
        XCTAssertEqual(defaultClient.session.configuration.timeoutIntervalForResource, 1800)

        let flag = CancelFlag()
        XCTAssertFalse(flag.isCancelled)
        let bgRead1 = await Task.detached { flag.isCancelled }.value
        XCTAssertFalse(bgRead1)
        await Task.detached { flag.cancel() }.value
        let bgRead2 = await Task.detached { flag.isCancelled }.value
        XCTAssertTrue(bgRead2)
        flag.reset()
        XCTAssertFalse(flag.isCancelled)
    }

    // MARK: - Runtime Hotspot Entitlement Auto-Detection

    func testHotspotCapabilityDetectsPaidVsFreeProvisioningProfiles() {
        let binaryPrefix = Data([0x30, 0x82, 0x10, 0x00, 0x06, 0x09])
        let binarySuffix = Data([0x31, 0x82, 0x01, 0xFF])

        let paidPlist = """
        <plist version="1.0"><dict>
          <key>Entitlements</key>
          <dict>
            <key>application-identifier</key><string>TEAMID.local.heard.anker</string>
            <key>com.apple.developer.networking.HotspotConfiguration</key><true/>
          </dict>
        </dict></plist>
        """
        let paidBlob = binaryPrefix + Data(paidPlist.utf8) + binarySuffix
        XCTAssertTrue(HotspotCapability.hasAutoJoinEntitlement(provisioningData: paidBlob))

        let freePlist = """
        <plist version="1.0"><dict>
          <key>Entitlements</key>
          <dict>
            <key>application-identifier</key><string>FREEID.local.heard.anker</string>
            <key>get-task-allow</key><true/>
          </dict>
        </dict></plist>
        """
        let freeBlob = binaryPrefix + Data(freePlist.utf8) + binarySuffix
        XCTAssertFalse(HotspotCapability.hasAutoJoinEntitlement(provisioningData: freeBlob))

        XCTAssertFalse(HotspotCapability.hasAutoJoinEntitlement(provisioningData: Data("corrupt".utf8)))
    }

    // MARK: - Large File Transfer Prompt & Wi-Fi Guardrails

    func testHeardSettingsBackwardCompatibleDecodingDefaultsLargeFilePromptToTrue() throws {
        // Legacy v1 JSON persisted before promptWifiForLargeFiles existed
        let legacyJSON = """
        {
          "serverBaseURL": "http://192.168.1.24:4327",
          "autoSyncOnCharge": true,
          "autoUploadAfterPull": false,
          "autoDeleteAfterUpload": false
        }
        """
        let decoded = try JSONDecoder().decode(HeardSettings.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(decoded.serverBaseURL, "http://192.168.1.24:4327")
        XCTAssertTrue(decoded.autoSyncOnCharge)
        XCTAssertTrue(decoded.promptWifiForLargeFiles)
        XCTAssertFalse(decoded.autoUploadAfterPull)
        XCTAssertFalse(decoded.autoDeleteAfterUpload)

        var updated = decoded
        updated.promptWifiForLargeFiles = false
        let roundTrip = try JSONDecoder().decode(HeardSettings.self, from: try JSONEncoder().encode(updated))
        XCTAssertFalse(roundTrip.promptWifiForLargeFiles)
    }

    func testLargeTransferAdviceEvaluatesShortVsLargeRecordings() {
        // 5 min recording (~2.4 MB) -> quick over BLE, should NOT trigger prompt
        let shortItem = RecordingItem(id: 1_765_700_001, durationMs: 5 * 60 * 1000)
        XCTAssertNil(LargeTransferAdvice.evaluate(pending: [shortItem]))

        // 15 min recording (~7.2 MB) -> ~3.4 min over 35 KB/s BLE, should NOT trigger prompt
        let mediumItem = RecordingItem(id: 1_765_700_002, durationMs: 15 * 60 * 1000)
        XCTAssertNil(LargeTransferAdvice.evaluate(pending: [mediumItem]))

        // Two files totaling 1h 42m 45s (~49.3 MB) -> MUST trigger prompt
        let long1 = RecordingItem(id: 1_765_700_400, durationMs: (88 * 60 + 15) * 1000)
        let long2 = RecordingItem(id: 1_765_692_100, durationMs: (14 * 60 + 30) * 1000)
        let advice = LargeTransferAdvice.evaluate(pending: [long1, long2])
        XCTAssertNotNil(advice)
        if let advice {
            XCTAssertEqual(advice.fileCount, 2)
            XCTAssertEqual(advice.formattedDuration, "1:42:45")
            XCTAssertGreaterThan(advice.estimatedMB, 49.0)
            XCTAssertGreaterThan(advice.bluetoothSeconds, advice.wifiSeconds * 5)
            XCTAssertGreaterThan(advice.savedSeconds, 1000)
            XCTAssertGreaterThanOrEqual(advice.speedupFactor, 8)
            XCTAssertEqual(advice.id, "1765692100-1765700400")
        }

        // Empty list -> nil
        XCTAssertNil(LargeTransferAdvice.evaluate(pending: []))
    }

    func testWifiTransferGuardChecksHardwarePrerequisites() {
        XCTAssertEqual(
            WifiTransferGuard.check(isReady: false, pendingDownloadCount: 2, micBattery: 80, recording: false),
            .notReady
        )
        XCTAssertEqual(
            WifiTransferGuard.check(isReady: true, pendingDownloadCount: 0, micBattery: 80, recording: false),
            .noPendingDownloads
        )
        XCTAssertEqual(
            WifiTransferGuard.check(isReady: true, pendingDownloadCount: 2, micBattery: 80, recording: true),
            .recording
        )
        XCTAssertEqual(
            WifiTransferGuard.check(isReady: true, pendingDownloadCount: 2, micBattery: 30, recording: false),
            .lowBattery(30)
        )
        XCTAssertNil(
            WifiTransferGuard.check(isReady: true, pendingDownloadCount: 2, micBattery: 31, recording: false)
        )
        XCTAssertTrue(WifiTransferGuard.BlockReason.recording.isDanger)
        XCTAssertTrue(WifiTransferGuard.BlockReason.lowBattery(20).isHardwareBlock)
        XCTAssertFalse(WifiTransferGuard.BlockReason.lowBattery(20).isDanger)
    }

    // MARK: - UX Enhancements: RollingLog Date Format, Token Save/Clear, Spool Resume Progress

    func testRollingLogFormatsMonthDayTimestampAndLoadsLegacyLines() throws {
        let logURL = tempDir.appendingPathComponent("app.log")
        try "[11:43:05.123] 旧版无日期日志行\n".write(to: logURL, atomically: true, encoding: .utf8)

        let log = RollingLog()
        log.configure(fileURL: logURL)

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let day1 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 25, hour: 23, minute: 59, second: 58)))
        let day2 = try XCTUnwrap(cal.date(from: DateComponents(year: 2026, month: 12, day: 26, hour: 0, minute: 0, second: 2)))

        log.write("跨天前事件", at: day1)
        log.write("跨天后事件", at: day2)

        let lines = log.snapshot()
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "[11:43:05.123] 旧版无日期日志行")
        XCTAssertTrue(lines[1].hasPrefix("[12-25 23:59:58."), "Unexpected format: \(lines[1])")
        XCTAssertTrue(lines[1].hasSuffix("] 跨天前事件"))
        XCTAssertTrue(lines[2].hasPrefix("[12-26 00:00:02."), "Unexpected format: \(lines[2])")
        XCTAssertTrue(lines[2].hasSuffix("] 跨天后事件"))

        log.clear()
        XCTAssertTrue(log.snapshot().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logURL.path))
    }

    func testTokenStoreSaveVsEmptyClearSemantics() throws {
        let store = InMemoryTokenStore()
        XCTAssertFalse(store.hasSavedToken)

        let saveOutcome = try store.applyTokenInput("  heard-secret-token  \n")
        XCTAssertEqual(saveOutcome, .saved)
        XCTAssertEqual(saveOutcome.uiFeedbackMessage, "Token 已安全保存到 Keychain")
        XCTAssertEqual(saveOutcome.logMessage, "已更新 heard Bearer Token（存入 Keychain）")
        XCTAssertTrue(store.hasSavedToken)
        XCTAssertEqual(store.loadToken(), "heard-secret-token")

        let clearOutcome = try store.applyTokenInput("   \n ")
        XCTAssertEqual(clearOutcome, .cleared)
        XCTAssertEqual(clearOutcome.uiFeedbackMessage, "已清除 Keychain 中的 Token")
        XCTAssertEqual(clearOutcome.logMessage, "已清除 heard Bearer Token")
        XCTAssertFalse(store.hasSavedToken)
        XCTAssertNil(store.loadToken())
    }

    func testSpoolProgressEstimationMatchesFrameSpoolRecordLayout() throws {
        let store = try RecordingStore(rootURL: tempDir)
        // 100 frames * 20ms = 2,000ms recording
        let file = RecordingFile(id: 1_765_800_000, endTime: 1_765_800_002, durationMs: 2_000)
        store.mergeDeviceFiles([file], deviceSerial: "sn01", deviceName: "D3200")
        let item = try XCTUnwrap(store.item(for: file.id))

        // 1. No .part file -> nil
        XCTAssertNil(store.cachedSpoolFraction(for: item))

        let spoolURL = store.spoolURL(for: file.id)

        // 2. Empty (0-byte) or sub-record (< 164-byte) .part file -> nil
        try Data().write(to: spoolURL)
        XCTAssertNil(store.cachedSpoolFraction(for: item))
        try Data(repeating: 0xAA, count: FrameSpool.recordSize - 1).write(to: spoolURL)
        XCTAssertNil(store.cachedSpoolFraction(for: item))

        // 3. Real FrameSpool with 45 frames written out of 100 expected -> 0.45
        try? FileManager.default.removeItem(at: spoolURL)
        do {
            let spool = try FrameSpool(url: spoolURL, keepExisting: false)
            let frame = [UInt8](repeating: 0x78, count: OggOpus.frameSize)
            for seq in 0..<45 {
                XCTAssertTrue(spool.put(seq: UInt32(seq), frame: frame))
            }
            spool.close()
        }
        let frac45 = try XCTUnwrap(store.cachedSpoolFraction(for: item))
        XCTAssertEqual(frac45, 0.45, accuracy: 0.001)

        // 4. Over-expected frame count clamps cleanly to 1.0, and zero duration returns nil
        try Data(repeating: 0, count: FrameSpool.recordSize * 120).write(to: spoolURL)
        XCTAssertEqual(store.cachedSpoolFraction(for: item), 1.0)
        XCTAssertNil(RecordingStore.estimateSpoolFraction(spoolURL: spoolURL, durationMs: 0))

        // 5. Once marked downloaded, cachedSpoolFraction returns nil
        let audioURL = store.audioURL(for: file.id)
        try Data("OggS".utf8).write(to: audioURL)
        try store.recordCompletedDownload(
            file: file,
            verifiedDuration: 2.0,
            sha256: String(repeating: "c", count: 64),
            fileSize: 4,
            marks: [],
            deviceSerial: "sn01",
            deviceName: "D3200"
        )
        let completedItem = try XCTUnwrap(store.item(for: file.id))
        XCTAssertNil(store.cachedSpoolFraction(for: completedItem))
    }

    // MARK: - P0 Regression Tests: Manual Wi-Fi Sheet Dismiss & BLE err=4 Spool Preservation

    func testManualWifiPromptStateProgrammaticDismissDoesNotCancelTransfer() {
        var state = ManualWifiPromptState()
        let prompt = ManualWifiPrompt(ssid: "WiFi-heard-a1b2", password: "1762900000000", deviceIP: "192.168.43.1")

        // 1. Transfer starts and manual Wi-Fi prompt is shown
        state.beginTransfer()
        state.setPrompt(prompt)
        XCTAssertEqual(state.prompt, prompt)
        XCTAssertFalse(state.cancelFlag.isCancelled)

        // 2. Hotspot connected -> joinManually programmatically sets prompt = nil,
        //    then 0.5s later SwiftUI .sheet animation finishes and fires dismissIfPresented()
        state.setPrompt(nil)
        XCTAssertNil(state.prompt)
        state.dismissIfPresented()
        XCTAssertFalse(state.cancelFlag.isCancelled, "Programmatic sheet close after joining hotspot must NOT cancel WSS transfer")

        // 3. Interactive user swipe-down while prompt is still presented MUST cancel transfer
        state.beginTransfer()
        state.setPrompt(prompt)
        XCTAssertFalse(state.cancelFlag.isCancelled)
        state.dismissIfPresented()
        XCTAssertNil(state.prompt)
        XCTAssertTrue(state.cancelFlag.isCancelled, "Swiping down while ManualWifiSheet is presented must cancel transfer")

        // 4. Explicit Cancel button tap cancels transfer and subsequent SwiftUI dismiss callback stays idempotent
        state.beginTransfer()
        state.setPrompt(prompt)
        state.cancelTransfer()
        XCTAssertNil(state.prompt)
        XCTAssertTrue(state.cancelFlag.isCancelled)
        state.dismissIfPresented()
        XCTAssertTrue(state.cancelFlag.isCancelled)
    }

    func testFinalizeSpoolPreserves31MBCacheOnDeviceBusyErr4AndResumeMismatch() async throws {
        let store = try RecordingStore(rootURL: tempDir)
        let file = RecordingFile(id: 1_798_092_939, endTime: 1_798_092_943, durationMs: 4_000) // 200 expected frames
        store.mergeDeviceFiles([file], deviceSerial: "d3200cn", deviceName: "Anker D3200")
        let item = try XCTUnwrap(store.item(for: file.id))
        let spoolURL = store.spoolURL(for: file.id)
        let marksURL = spoolURL.appendingPathExtension("marks")

        // Seed 80 valid Opus frames + 1 bookmark in .part (simulating 31 MB partial resume cache)
        do {
            let seedSpool = try FrameSpool(url: spoolURL, keepExisting: false)
            let validFrame = [UInt8](repeating: 0x78, count: OggOpus.frameSize)
            for seq in 0..<80 {
                let flags: UInt8 = (seq == 25) ? SliceFlags.mark : 0
                XCTAssertTrue(seedSpool.put(seq: UInt32(seq), frame: validFrame, flags: flags))
            }
            seedSpool.close()
        }
        let expectedPartBytes = 80 * FrameSpool.recordSize
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: spoolURL.path)[.size] as? Int), expectedPartBytes)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marksURL.path))

        // Build a real 1A/07 FileHead packet with errorCode = 4 (device busy)
        var headRaw: [UInt8] = [0x09, 0xFF, 0x00, 0x00, 0x01, 0x1A, 0x07, 97, 0x00]
        let idLE: [UInt8] = [
            UInt8(file.id & 0xFF),
            UInt8((file.id >> 8) & 0xFF),
            UInt8((file.id >> 16) & 0xFF),
            UInt8((file.id >> 24) & 0xFF),
        ]
        headRaw += idLE
        headRaw += [0xA0, 0x81, 0x00, 0x00] // wire size
        headRaw += [UInt8](repeating: 0, count: 78)
        headRaw.append(4) // err=4 (device busy)
        headRaw.append(Frame.checksum(headRaw[...]))
        let err4Packet = Packet(raw: headRaw)
        XCTAssertEqual(FileHead(frame: err4Packet.raw)?.errorCode, 4)

        // Case A: Resume attempt hits err=4 via Downloader.runResuming
        let channel = StubTransferChannel()
        do {
            let resumeSpool = try FrameSpool(url: spoolURL, keepExisting: true)
            XCTAssertEqual(resumeSpool.count, 80)
            let err4Result = try await Downloader.runResuming(
                channel: channel,
                crypto: SessionCrypto(),
                file: file,
                spool: resumeSpool,
                idle: 0.2,
                tick: 0.02,
                doneGrace: 0.05,
                behavior: .backgroundSafe,
                request: { offset in
                    XCTAssertEqual(offset, UInt32(80 * 166))
                    channel.deliver(err4Packet)
                },
                progress: { _ in }
            )
            XCTAssertEqual(err4Result.stop, .deviceError)

            let disposition = try await store.finalizeSpoolDownload(
                item: item,
                spool: resumeSpool,
                result: err4Result,
                deviceSerial: "d3200cn",
                deviceName: "Anker D3200"
            )
            XCTAssertEqual(
                disposition,
                .preservedPartial(stopBatch: true, notice: "录音豆正忙（err=4），已保留断点缓存，稍后自动续传")
            )
        }

        // Verify .part and .marks were NOT deleted and retain all 80 frames + bookmark 25!
        XCTAssertTrue(FileManager.default.fileExists(atPath: spoolURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: marksURL.path))
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: spoolURL.path)[.size] as? Int), expectedPartBytes)
        do {
            let verifySpool = try FrameSpool(url: spoolURL, keepExisting: true)
            defer { verifySpool.close() }
            XCTAssertEqual(verifySpool.count, 80)
            XCTAssertEqual(verifySpool.marks, [25])
        }

        // Case B: resumeMismatch also preserves .part and signals stopBatch = true
        do {
            let resumeSpool = try FrameSpool(url: spoolURL, keepExisting: true)
            var seqRanges = SeqRanges()
            for s in 0..<80 { seqRanges.insert(UInt32(s)) }
            let mismatchResult = DownloadResult(
                fileId: file.id,
                head: FileHead(frame: headRaw),
                offset: UInt32(80 * 166),
                fromSeq: 80,
                firstSliceSeq: 12,
                received: seqRanges,
                newFrames: 0,
                gotDone: false,
                seconds: 0.2,
                stop: .resumeMismatch,
                check: DownloadCheck.Result(verdict: .incomplete("mismatch"), expectedFrames: 200, firstSeq: 0, missing: 120),
                tocConsistency: 1.0
            )
            let disposition = try await store.finalizeSpoolDownload(
                item: item,
                spool: resumeSpool,
                result: mismatchResult,
                deviceSerial: "d3200cn",
                deviceName: "Anker D3200"
            )
            if case let .preservedPartial(stopBatch, _) = disposition {
                XCTAssertTrue(stopBatch)
            } else {
                XCTFail("Expected preservedPartial for resumeMismatch")
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: spoolURL.path))
        }

        // Case C: Genuinely corrupted cached audio (TOC consistency < 0.8 on .done) DOES clean up corrupt .part
        do {
            let badSpool = try FrameSpool(url: spoolURL, keepExisting: true)
            var seqRanges = SeqRanges()
            for s in 0..<80 { seqRanges.insert(UInt32(s)) }
            let corruptResult = DownloadResult(
                fileId: file.id,
                head: nil,
                offset: 0,
                fromSeq: 0,
                firstSliceSeq: 0,
                received: seqRanges,
                newFrames: 80,
                gotDone: true,
                seconds: 1.0,
                stop: .done,
                check: DownloadCheck.Result(verdict: .rejected("解出来的不像 Opus（TOC 一致率 12%）"), expectedFrames: 80, firstSeq: 0, missing: 0),
                tocConsistency: 0.12
            )
            do {
                _ = try await store.finalizeSpoolDownload(
                    item: item,
                    spool: badSpool,
                    result: corruptResult,
                    deviceSerial: "d3200cn",
                    deviceName: "Anker D3200"
                )
                XCTFail("Expected corruptedCache error")
            } catch {
                XCTAssertEqual(error as? SpoolFinalizeError, .corruptedCache("解出来的不像 Opus（TOC 一致率 12%）"))
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: marksURL.path))
        }
    }

    @MainActor
    func testAsyncFinalizeSpoolDownloadAndMultipartUploadRunOffMainActor() async throws {
        let store = try RecordingStore(rootURL: tempDir)
        let file = RecordingFile(id: 1_798_100_000, endTime: 1_798_100_002, durationMs: 2_000)
        store.mergeDeviceFiles([file], deviceSerial: "d3200cn", deviceName: "Anker D3200")
        let item = try XCTUnwrap(store.item(for: file.id))
        let spoolURL = store.spoolURL(for: file.id)

        // Write 100 valid 20ms Opus frames ([0xBC] TOC + zero padding) -> 2.0s decoded audio
        let spool = try FrameSpool(url: spoolURL, keepExisting: false)
        var validOpusFrame = [UInt8](repeating: 0, count: OggOpus.frameSize)
        validOpusFrame[0] = 0xBC
        var seqRanges = SeqRanges()
        for seq in 0..<100 {
            let flags: UInt8 = (seq == 20) ? SliceFlags.mark : 0
            XCTAssertTrue(spool.put(seq: UInt32(seq), frame: validOpusFrame, flags: flags))
            seqRanges.insert(UInt32(seq))
        }
        spool.flush()

        let completeResult = DownloadResult(
            fileId: file.id,
            head: nil,
            offset: 0,
            fromSeq: 0,
            firstSliceSeq: 0,
            received: seqRanges,
            newFrames: 100,
            gotDone: true,
            seconds: 0.5,
            stop: .done,
            check: DownloadCheck.Result(verdict: .complete, expectedFrames: 100, firstSeq: 0, missing: 0),
            tocConsistency: 1.0
        )

        let verifyingFlag = CancelFlag()
        // Calling from @MainActor exercises dispatchPrecondition(condition: .notOnQueue(.main)) inside Task.detached
        let disposition = try await store.finalizeSpoolDownload(
            item: item,
            spool: spool,
            result: completeResult,
            deviceSerial: "d3200cn",
            deviceName: "Anker D3200",
            onBeginVerifying: {
                verifyingFlag.cancel()
            }
        )
        XCTAssertTrue(verifyingFlag.isCancelled)
        guard case let .completed(decodedSeconds, frames, filled, marksCount, _) = disposition else {
            return XCTFail("Expected .completed, got \(disposition)")
        }
        XCTAssertEqual(frames, 100)
        XCTAssertEqual(filled, 0)
        XCTAssertEqual(marksCount, 1)
        XCTAssertEqual(decodedSeconds, 2.0, accuracy: 0.08)
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: spoolURL.appendingPathExtension("marks").path))

        let savedItem = try XCTUnwrap(store.item(for: file.id))
        XCTAssertTrue(savedItem.downloaded)
        XCTAssertEqual(savedItem.marks, [0.4])
        XCTAssertEqual(savedItem.uploadState, .pendingUpload)

        // Force HeardUploadClient to compute SHA-256 and stream multipart file while invoked from @MainActor
        var itemWithoutCachedSHA = savedItem
        itemWithoutCachedSHA.sha256 = nil
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = HeardUploadClient(session: URLSession(configuration: config))
        MockURLProtocol.handler = { req, body in
            XCTAssertGreaterThan(body.count, 500)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"job_id":"j1","session_id":"s1","asset_id":"a1","deduplicated":false}"#.utf8))
        }
        let ack = try await client.upload(
            item: itemWithoutCachedSHA,
            audioURL: store.audioURL(for: file.id),
            baseURL: "http://127.0.0.1:4327",
            token: "tok"
        )
        XCTAssertEqual(ack.assetId, "a1")
    }

    func testNetworkRecoveryWaiterWaitsToLeaveHotspotSubnetAndSettleDNS() async {
        // Still on recorder hotspot subnet 192.168.43.x -> NOT ready even if path reports satisfied
        XCTAssertFalse(
            NetworkRecoveryWaiter.isNetworkReadyForUpload(
                pathSatisfied: true,
                currentWifiAddress: "192.168.43.100",
                hotspotDeviceIP: "192.168.43.1"
            )
        )
        // Left hotspot to home Wi-Fi 192.168.1.24 with satisfied path -> ready
        XCTAssertTrue(
            NetworkRecoveryWaiter.isNetworkReadyForUpload(
                pathSatisfied: true,
                currentWifiAddress: "192.168.1.24",
                hotspotDeviceIP: "192.168.43.1"
            )
        )
        // Left hotspot to Cellular (en0 nil) with satisfied path -> ready
        XCTAssertTrue(
            NetworkRecoveryWaiter.isNetworkReadyForUpload(
                pathSatisfied: true,
                currentWifiAddress: nil,
                hotspotDeviceIP: "192.168.43.1"
            )
        )
        // Path unsatisfied -> NOT ready
        XCTAssertFalse(
            NetworkRecoveryWaiter.isNetworkReadyForUpload(
                pathSatisfied: false,
                currentWifiAddress: nil,
                hotspotDeviceIP: "192.168.43.1"
            )
        )

        // Simulate real transition: 2 polls on 192.168.43.100 -> 1 poll unsatisfied -> home Wi-Fi satisfied + DNS settle
        final class NetSim: @unchecked Sendable {
            private let lock = NSLock()
            var polls = 0
            var sleeps: [TimeInterval] = []

            func recordSleep(_ s: TimeInterval) {
                lock.lock(); sleeps.append(s); lock.unlock()
            }

            func state() -> (satisfied: Bool, wifi: String?) {
                lock.lock()
                defer { lock.unlock() }
                polls += 1
                switch polls {
                case 1, 2: return (true, "192.168.43.100")
                case 3: return (false, nil)
                default: return (true, "192.168.1.50")
                }
            }
        }

        let sim = NetSim()
        let recovered = await NetworkRecoveryWaiter.waitUntilReady(
            hotspotDeviceIP: "192.168.43.1",
            timeout: 5,
            pollInterval: 0.1,
            dnsSettleDelay: 1.0,
            sleep: { sec in sim.recordSleep(sec) },
            isPathSatisfied: { sim.state().satisfied },
            currentWifiAddress: { sim.state().wifi }
        )
        XCTAssertTrue(recovered)
        XCTAssertTrue(sim.sleeps.contains(1.0), "Must include 1.0s DNS settle delay once network recovers")

        // Stuck on offline hotspot until timeout -> returns false
        let timedOut = await NetworkRecoveryWaiter.waitUntilReady(
            hotspotDeviceIP: "192.168.43.1",
            timeout: 0.08,
            pollInterval: 0.03,
            dnsSettleDelay: 0.01,
            isPathSatisfied: { true },
            currentWifiAddress: { "192.168.43.100" }
        )
        XCTAssertFalse(timedOut)
    }

    // MARK: - iOS 27 Redesign Telemetry, Disk Size Backfill, and Log Parsing Tests

    func testUploadClientProgressCallbackAndStreamingDelegate() async throws {
        final class ProgressRecorder: @unchecked Sendable {
            private let lock = NSLock()
            private var storage: [(sent: Int64, total: Int64)] = []

            func record(sent: Int64, total: Int64) {
                lock.lock()
                storage.append((sent, total))
                lock.unlock()
            }

            func snapshot() -> [(sent: Int64, total: Int64)] {
                lock.lock()
                defer { lock.unlock() }
                return storage
            }
        }

        // 1. End-to-end HeardUploadClient.upload(..., onProgress: ...)
        let audioURL = tempDir.appendingPathComponent("progress_test.ogg")
        let payload = Data(repeating: 0x4F, count: 32 * 1024)
        try payload.write(to: audioURL)
        let digest = try FileDigest.sha256Hex(of: audioURL)

        let item = RecordingItem(
            id: 1_798_200_001,
            durationMs: 4_000,
            downloaded: true,
            verifiedDurationSeconds: 4.0,
            sha256: digest.hex,
            fileSizeBytes: digest.size,
            uploadState: .pendingUpload
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        let client = HeardUploadClient(session: URLSession(configuration: config))
        MockURLProtocol.handler = { req, body in
            XCTAssertGreaterThan(body.count, payload.count)
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"job_id":"j-prog","session_id":"s-prog","asset_id":"a-prog","deduplicated":false}"#.utf8))
        }

        let recorder = ProgressRecorder()
        let ack = try await client.upload(
            item: item,
            audioURL: audioURL,
            baseURL: "https://heard.dludud.icu",
            token: "secret-token",
            onProgress: { sent, total in
                recorder.record(sent: sent, total: total)
            }
        )
        XCTAssertEqual(ack.assetId, "a-prog")

        let events = recorder.snapshot()
        XCTAssertGreaterThanOrEqual(events.count, 2)
        XCTAssertEqual(events.first?.sent, 0)
        XCTAssertGreaterThan(events.first?.total ?? 0, Int64(payload.count))
        XCTAssertEqual(events.last?.sent, events.last?.total)

        var previousSent: Int64 = 0
        for ev in events {
            XCTAssertGreaterThanOrEqual(ev.sent, previousSent)
            XCTAssertLessThanOrEqual(ev.sent, ev.total)
            previousSent = ev.sent
        }

        // 2. Direct multi-chunk streaming verification on UploadTaskProgressDelegate
        let streamRecorder = ProgressRecorder()
        let delegate = UploadTaskProgressDelegate(expectedBytesFallback: 10_000) { sent, total in
            streamRecorder.record(sent: sent, total: total)
        }
        let dummySession = URLSession(configuration: .ephemeral)
        let dummyTask = dummySession.dataTask(with: URL(string: "https://example.com")!)
        defer { dummySession.invalidateAndCancel() }

        delegate.emitInitial()
        delegate.urlSession(dummySession, task: dummyTask, didSendBodyData: 2_500, totalBytesSent: 2_500, totalBytesExpectedToSend: 10_000)
        // Unknown total (-1) falls back cleanly to expectedBytesFallback (10_000)
        delegate.urlSession(dummySession, task: dummyTask, didSendBodyData: 5_000, totalBytesSent: 7_500, totalBytesExpectedToSend: -1)
        delegate.emitCompletedIfNeeded()
        // Calling emitCompletedIfNeeded() again is idempotent (no duplicate 100% callback)
        delegate.emitCompletedIfNeeded()

        let streamEvents = streamRecorder.snapshot()
        XCTAssertEqual(streamEvents.map(\.sent), [0, 2_500, 7_500, 10_000])
        XCTAssertEqual(streamEvents.map(\.total), [10_000, 10_000, 10_000, 10_000])
    }

    func testRecordingStoreBackfillsMissingFileSizeBytesFromDiskOnLoad() throws {
        let store = try RecordingStore(rootURL: tempDir)
        let idNilSize: UInt32 = 1_798_300_010
        let idZeroSize: UInt32 = 1_798_300_020
        let idNotDownloaded: UInt32 = 1_798_300_030

        try Data(repeating: 0x55, count: 42_000).write(to: store.audioURL(for: idNilSize))
        try Data(repeating: 0x66, count: 1_500_000).write(to: store.audioURL(for: idZeroSize))

        let seedItems: [RecordingItem] = [
            RecordingItem(
                id: idNilSize,
                durationMs: 5_000,
                onRecorder: true,
                downloaded: true,
                verifiedDurationSeconds: 5.0,
                sha256: String(repeating: "a", count: 64),
                fileSizeBytes: nil,
                uploadState: .pendingUpload
            ),
            RecordingItem(
                id: idZeroSize,
                durationMs: 180_000,
                onRecorder: false,
                downloaded: true,
                verifiedDurationSeconds: 180.0,
                sha256: String(repeating: "b", count: 64),
                fileSizeBytes: 0,
                uploadState: .uploading
            ),
            RecordingItem(
                id: idNotDownloaded,
                durationMs: 60_000,
                onRecorder: true,
                downloaded: false,
                fileSizeBytes: nil,
                uploadState: .notDownloaded
            ),
        ]

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(seedItems).write(to: store.indexURL, options: .atomic)

        // Reloading RecordingStore must O(1) stat-backfill missing/zero fileSizeBytes for downloaded Ogg files
        // and reset crashed `.uploading` state back to `.pendingUpload`
        let reloaded = try RecordingStore(rootURL: tempDir)

        let backfilledA = try XCTUnwrap(reloaded.item(for: idNilSize))
        XCTAssertEqual(backfilledA.fileSizeBytes, 42_000)
        XCTAssertEqual(backfilledA.displaySizeBytes, 42_000)
        XCTAssertEqual(backfilledA.formattedSize, "42 KB")

        let backfilledB = try XCTUnwrap(reloaded.item(for: idZeroSize))
        XCTAssertEqual(backfilledB.fileSizeBytes, 1_500_000)
        XCTAssertEqual(backfilledB.displaySizeBytes, 1_500_000)
        XCTAssertEqual(backfilledB.formattedSize, "1.5 MB")
        XCTAssertEqual(backfilledB.uploadState, .pendingUpload)

        let pendingC = try XCTUnwrap(reloaded.item(for: idNotDownloaded))
        XCTAssertNil(pendingC.fileSizeBytes)
        // 60s @ 64 kbps (8,000 B/s) = 480,000 B estimated
        XCTAssertEqual(pendingC.displaySizeBytes, 480_000)
        XCTAssertEqual(pendingC.formattedSize, "480 KB")
        XCTAssertEqual(RecordingItem.formatByteSize(512), "512 B")
    }

    func testLogEntryParsingCategoryClassificationAndFiltering() {
        let errorLine = LogEntry.parse("[12-26 13:34:01.983] BLE 下载停止：设备报错（文件头 err=4）")
        XCTAssertEqual(errorLine.timestamp, "12-26 13:34:01.983")
        XCTAssertEqual(errorLine.message, "BLE 下载停止：设备报错（文件头 err=4）")
        XCTAssertEqual(errorLine.category, .error)
        XCTAssertEqual(errorLine.category.badgeTitle, "错误")

        let wifiAscii = LogEntry.parse("[12-26 13:56:10.120] Wi-Fi: WebSocket 已连上（0.6 秒）")
        XCTAssertEqual(wifiAscii.timestamp, "12-26 13:56:10.120")
        XCTAssertEqual(wifiAscii.category, .wifi)
        XCTAssertEqual(wifiAscii.category.badgeTitle, "Wi-Fi")

        // OpenBeanKit uses non-breaking hyphen U+2011 in "Wi‑Fi"
        let wifiNbHyphen = LogEntry.parse("[12-26 13:56:52.033] Wi\u{2011}Fi 文件 1798092939（1/2）：完成；917 KB/s")
        XCTAssertEqual(wifiNbHyphen.category, .wifi)

        let hotspotLine = LogEntry.parse("[12-26 13:55:58.001] 请求录音豆开热点（WiFi-heard-3a9f），2 个文件")
        XCTAssertEqual(hotspotLine.category, .wifi)

        let legacyBle = LogEntry.parse("[11:43:05.123] BLE: 已连接录音豆（Anker D3200）")
        XCTAssertEqual(legacyBle.timestamp, "11:43:05.123")
        XCTAssertEqual(legacyBle.category, .ble)
        XCTAssertEqual(legacyBle.category.badgeTitle, "BLE")

        let verifyLine = LogEntry.parse("[12-26 13:57:12.708] 落盘校验通过 1798092939：9812.4s，SHA256=abcdef123456…")
        XCTAssertEqual(verifyLine.category, .verify)
        XCTAssertEqual(verifyLine.category.badgeTitle, "校验")

        let uploadLine = LogEntry.parse("[12-26 13:58:04.221] 上传 heard 成功 1798092939：raw=raw_019b")
        XCTAssertEqual(uploadLine.category, .upload)
        XCTAssertEqual(uploadLine.category.badgeTitle, "入库")

        let generalLine = LogEntry.parse("[12-26 14:00:00.000] 已更新 heard Bearer Token（存入 Keychain）")
        XCTAssertEqual(generalLine.category, .general)
        XCTAssertEqual(generalLine.category.badgeTitle, "系统")

        let rawUnbracketed = LogEntry.parse("无时间戳行但包含连接失败关键字")
        XCTAssertEqual(rawUnbracketed.timestamp, "")
        XCTAssertEqual(rawUnbracketed.message, "无时间戳行但包含连接失败关键字")
        XCTAssertEqual(rawUnbracketed.category, .error)

        let allEntries = [errorLine, wifiAscii, wifiNbHyphen, hotspotLine, legacyBle, verifyLine, uploadLine, generalLine]
        XCTAssertEqual(allEntries.filter(LogFilter.all.matches).count, 8)
        XCTAssertEqual(allEntries.filter(LogFilter.error.matches), [errorLine])
        XCTAssertEqual(allEntries.filter(LogFilter.wifi.matches), [wifiAscii, wifiNbHyphen, hotspotLine])
        XCTAssertEqual(allEntries.filter(LogFilter.ble.matches), [legacyBle])
    }
}

private final class StubTransferChannel: TransferChannel {
    private let q = DispatchQueue(label: "test.stub.channel")
    var onPacket: ((Packet) -> Void)?
    var isConnected: Bool = true

    func sync<T>(_ body: () throws -> T) rethrows -> T {
        try q.sync(execute: body)
    }

    func deliver(_ packet: Packet) {
        q.async { [weak self] in
            self?.onPacket?(packet)
        }
    }
}

private final class InMemoryTokenStore: TokenStoring, @unchecked Sendable {
    private var stored: String?

    func loadToken() -> String? { stored }

    func saveToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            stored = nil
        } else {
            stored = trimmed
        }
    }

    func deleteToken() throws {
        stored = nil
    }
}

private final class MockURLProtocol: URLProtocol {
    static var handler: ((URLRequest, Data) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = Data()
        if let httpBody = request.httpBody {
            body = httpBody
        } else if let stream = request.httpBodyStream {
            stream.open()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            while stream.hasBytesAvailable {
                let n = stream.read(&buf, maxLength: buf.count)
                if n > 0 { body.append(buf, count: n) } else { break }
            }
            stream.close()
        }
        do {
            guard let handler = Self.handler else {
                throw NSError(domain: "MockURLProtocol", code: -1)
            }
            let (resp, data) = try handler(request, body)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
