// SPDX-License-Identifier: Apache-2.0

@testable import OpenBeanKit
import XCTest

final class DeleteTests: XCTestCase {
    func testEncodeDeleteFile() {
        // 08 EE 00 00 00 | 1A 10 | 长度 0x0E（14 字节，含校验）| fileId u32 LE | 校验
        let f = Cmd.deleteFile(id: 0x6AF5_7626)
        XCTAssertEqual(f, [0x08, 0xEE, 0x00, 0x00, 0x00, 0x1A, 0x10, 0x0E, 0x00, 0x26, 0x76, 0xF5, 0x6A, 0x29])
        XCTAssertEqual(f.last, Frame.checksum(f[0..<13]))
        // fileId 的编码和 1A/07 里的一样
        let t = Cmd.transferFile(id: 0x6AF5_7626, realtime: false)
        XCTAssertEqual(Array(f[9..<13]), Array(t[13..<17]))
    }

    func testDeleteAckMatchesTransportId() {
        var a = FrameAssembler()
        let ok = a.feed(hex("09FF0000011A100B00003E")).first
        XCTAssertEqual(ok?.type, 0x1A)
        XCTAssertEqual(ok?.id, Rx.deleteFile)
        XCTAssertEqual(ok?.isSuccess, true)
        XCTAssertTrue(ok.map(Rx.isTransport) ?? false)
    }

    private func check(onRecorder: Bool = true, downloaded: Bool = true, local: Double? = 60, expected: Double = 60,
                       recording: Bool? = false, busy: Bool = false) -> DeletePolicy.Refusal? {
        DeletePolicy.check(onRecorder: onRecorder, downloaded: downloaded, localSeconds: local,
                           expectedSeconds: expected, recorderRecording: recording, busy: busy)
    }

    func testPolicyAllowsCompleteDownload() {
        XCTAssertNil(check())
        XCTAssertNil(check(local: 59.2, expected: 60))          // 1 秒内
        XCTAssertNil(check(local: 7130, expected: 7200))        // 1% 内
        XCTAssertNil(check(local: 1.06, expected: 1.06))
    }

    func testPolicyRefusals() {
        XCTAssertEqual(check(busy: true), .busy)
        XCTAssertEqual(check(recording: true), .recording)
        XCTAssertEqual(check(recording: nil), .recording)       // 读不到录音状态也不删
        XCTAssertEqual(check(onRecorder: false), .notOnRecorder)
        XCTAssertEqual(check(downloaded: false), .notDownloaded)
        XCTAssertEqual(check(local: nil), .localAudioMissing)
        XCTAssertEqual(check(local: 0), .localAudioMissing)
        XCTAssertEqual(check(expected: 0), .emptyRecording)
        XCTAssertEqual(check(local: 57, expected: 60), .durationMismatch(local: 57, expected: 60))
        XCTAssertEqual(check(local: 7000, expected: 7200), .durationMismatch(local: 7000, expected: 7200))
        XCTAssertEqual(check(local: 75, expected: 60), .durationMismatch(local: 75, expected: 60))
        // 忙的时候先报忙
        XCTAssertEqual(check(downloaded: false, busy: true), .busy)
    }

    // MARK: 语音输入文件

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func evidence(file: UInt32 = 9, byApp: Bool = true, recordingBefore: Bool? = false,
                          notified: Set<UInt32> = [9], before: Set<UInt32>? = nil) -> DictationDeletePolicy.Evidence {
        .init(fileId: file, startedByApp: byApp, recordingBeforeStart: recordingBefore, notifiedNew: notified,
              filesBeforeStart: before, startedAt: t0)
    }

    private func dcheck(_ e: DictationDeletePolicy.Evidence, device: Double? = 12, session: Double = 12,
                        recording: Bool? = false, busy: Bool = false) -> DictationDeletePolicy.Refusal? {
        DictationDeletePolicy.check(e, deviceSeconds: device, sessionSeconds: session, recorderRecording: recording, busy: busy)
    }

    func testDictationNewFileCanBeDeleted() {
        // 收到了指向它的 1A/06
        XCTAssertNil(dcheck(evidence()))
        // 没收到通知，但开始前的列表里没有它
        XCTAssertNil(dcheck(evidence(notified: [], before: [1, 2, 3])))
        // 设备时长比会话长一点点（在余量内）
        XCTAssertNil(dcheck(evidence(), device: 16.9, session: 12))
    }

    func testDictationGuessedFileIsKept() {
        // 按上一次的文件号猜的：没有通知、也没有开始前的列表
        XCTAssertEqual(dcheck(evidence(notified: [])), .notProvenNew)
        // 通知说的是另一个文件
        XCTAssertEqual(dcheck(evidence(notified: [10])), .notProvenNew)
    }

    func testDictationContinuedFileIsKept() {
        // 续写的旧文件：开始前的列表里就有它，也没有通知
        XCTAssertEqual(dcheck(evidence(notified: [], before: [9, 2, 1])), .notProvenNew)
        // 就算证据弄错了，续写的文件设备时长也会超出本次会话
        XCTAssertEqual(dcheck(evidence(), device: 1200, session: 12), .tooLong(device: 1200, session: 12))
    }

    func testDictationTooLongIsKept() {
        XCTAssertEqual(dcheck(evidence(), device: 17.1, session: 12), .tooLong(device: 17.1, session: 12))
    }

    func testDictationRecordingIsKept() {
        XCTAssertEqual(dcheck(evidence(), recording: true), .recording)
        XCTAssertEqual(dcheck(evidence(), recording: nil), .recording)
        XCTAssertEqual(dcheck(evidence(), busy: true), .busy)
        // 开始前录音豆就在录：可能接管了别人的录音
        XCTAssertEqual(dcheck(evidence(recordingBefore: true)), .recorderWasRecording)
        XCTAssertEqual(dcheck(evidence(recordingBefore: nil)), .recorderWasRecording)
    }

    func testDictationOtherRefusals() {
        XCTAssertEqual(dcheck(evidence(byApp: false)), .notStartedByApp)
        XCTAssertEqual(dcheck(evidence(), device: nil), .notOnRecorder)
    }

    func testLeftoverDictationFiles() {
        XCTAssertTrue(DictationDeletePolicy.isLeftover(isDictation: true, onRecorder: true, downloaded: false))
        // 普通录音、已经不在设备上、已经下载的，都不算
        XCTAssertFalse(DictationDeletePolicy.isLeftover(isDictation: false, onRecorder: true, downloaded: false))
        XCTAssertFalse(DictationDeletePolicy.isLeftover(isDictation: true, onRecorder: false, downloaded: false))
        XCTAssertFalse(DictationDeletePolicy.isLeftover(isDictation: true, onRecorder: true, downloaded: true))
    }

    func testVerifyAfterDelete() throws {
        func f(_ id: UInt32) -> RecordingFile { RecordingFile(id: id, endTime: nil, durationMs: 1000) }
        let before = [f(3), f(2), f(1)]
        XCTAssertNoThrow(try DeleteError.verify(deleted: 2, before: before, after: [f(3), f(1)]))
        // 期间新录的一条多出来没关系
        XCTAssertNoThrow(try DeleteError.verify(deleted: 2, before: before, after: [f(4), f(3), f(1)]))
        XCTAssertThrowsError(try DeleteError.verify(deleted: 2, before: before, after: before)) {
            guard case DeleteError.stillPresent(2) = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertThrowsError(try DeleteError.verify(deleted: 2, before: before, after: [f(3)])) {
            guard case let DeleteError.othersMissing(ids) = $0 else { return XCTFail("\($0)") }
            XCTAssertEqual(ids, [1])
        }
    }

    func testDecodedSecondsOfMuxedFile() throws {
        // 100 个只有 TOC 字节的 20 ms 帧（解码器当作静音/丢包补偿）→ 2 秒
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("openbean-delete-test-\(UUID()).ogg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(OggOpus.mux(frames: Array(repeating: [0xBC], count: 100))).write(to: url)
        let s = try XCTUnwrap(LocalAudio.decodedSeconds(url))
        XCTAssertEqual(s, 2.0, accuracy: 0.05)
    }

    func testDecodedSecondsOfMissingFile() {
        XCTAssertNil(LocalAudio.decodedSeconds(URL(fileURLWithPath: "/nonexistent/audio.ogg")))
    }

    func testLocalizedErrorDescriptionsMatchCustomDescriptions() {
        let cases: [(any Error, String)] = [
            (LinkError.bluetooth("蓝牙已关闭"), "蓝牙不可用：蓝牙已关闭"),
            (LinkError.timeout("握手"), "超时：握手"),
            (LinkError.disconnected, "连接断开"),
            (LinkError.missing("安克录音豆"), "没找到 安克录音豆"),
            (WifiSyncError.noAddress, "no Wi‑Fi address from the recorder"),
            (WifiSyncError.userDenied, "Joining the recorder's Wi‑Fi was cancelled"),
            (WifiSyncError.joinFailed("timeout"), "couldn't join the recorder's Wi‑Fi: timeout"),
            (WifiSyncError.notOnHotspot, "not on the recorder's Wi‑Fi"),
            (WifiSyncError.localNetworkDenied, "Local Network access is off"),
            (WifiSyncError.unreachable, "the recorder's Wi‑Fi doesn't answer"),
            (WifiSyncError.cancelled, "cancelled"),
            (WifiSyncError.dropped, "the Wi‑Fi connection dropped"),
            (DeletePolicy.Refusal.busy, "正在同步或语音输入，稍后再删"),
            (DeletePolicy.Refusal.recording, "录音豆正在录音，录完再删"),
            (DeletePolicy.Refusal.notOnRecorder, "录音豆上已经没有这条录音"),
            (DeletePolicy.Refusal.notDownloaded, "还没下载到本机，不能删"),
            (DeletePolicy.Refusal.localAudioMissing, "本机的音频文件不存在或无法解码，不能删"),
            (DeletePolicy.Refusal.emptyRecording, "设备上这条录音时长为 0，无法核对，不能删"),
            (DeletePolicy.Refusal.durationMismatch(local: 12.0, expected: 30.0), "本机音频 12.0 秒，设备上 30.0 秒，对不上，不能删"),
            (DictationDeletePolicy.Refusal.busy, "连接正忙"),
            (DictationDeletePolicy.Refusal.recording, "录音豆正在录音"),
            (DictationDeletePolicy.Refusal.notStartedByApp, "不是 App 发的开始命令"),
            (DictationDeletePolicy.Refusal.recorderWasRecording, "开始前录音豆就在录音（或读不到状态）"),
            (DictationDeletePolicy.Refusal.notProvenNew, "没有证据说明是这次新建的文件（猜的或续写的）"),
            (DictationDeletePolicy.Refusal.notOnRecorder, "录音豆上没有这个文件"),
            (DictationDeletePolicy.Refusal.tooLong(device: 25.0, session: 10.0), "设备上 25.0 秒，本次只有 10.0 秒，对不上"),
            (DeleteError.refused(.notDownloaded), "还没下载到本机，不能删"),
            (DeleteError.rejected(status: 0xFF), "录音豆拒绝删除（status=FF）"),
            (DeleteError.stillPresent(42), "删除后录音豆上仍有 42"),
            (DeleteError.othersMissing([1, 3]), "删除后另外 2 条录音也不见了：1, 3"),
            (CryptoError.badDevicePublicKey, "设备公钥无法解析"),
            (CryptoError.noSession, "还没有会话密钥，先做 ECDH 握手"),
        ]

        for (err, expected) in cases {
            XCTAssertEqual(err.localizedDescription, expected)
            XCTAssertFalse(err.localizedDescription.contains("OpenBeanKit."))
        }
    }
}
