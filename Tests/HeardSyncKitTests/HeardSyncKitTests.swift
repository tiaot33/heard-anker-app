// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanKit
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
