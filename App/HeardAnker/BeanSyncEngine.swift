// SPDX-License-Identifier: Apache-2.0

import Foundation
import HeardSyncKit
import Observation
import OpenBeanKit
import UIKit

@MainActor @Observable
final class BeanSyncEngine {
    enum ConnectionState: Equatable {
        case idle
        case searching
        case connecting
        case ready
        case failed(String)

        var label: String {
            switch self {
            case .idle: return "未连接"
            case .searching: return "正在寻找录音豆…"
            case .connecting: return "正在连接与握手…"
            case .ready: return "已连接"
            case let .failed(msg): return "连接失败：\(msg)"
            }
        }
    }

    enum SyncBanner: Equatable {
        case idle
        case syncingBLE(
            fileId: UInt32,
            index: Int,
            total: Int,
            receivedBytes: Int,
            expectedBytes: Int,
            fraction: Double,
            kbps: Double,
            remainingSeconds: Double?
        )
        case switchingToWifi(String)
        case syncingWifi(String)
        case uploading(fileId: UInt32, done: Int, total: Int)
        case error(String)
    }

    // MARK: - Observable State

    private(set) var connectionState: ConnectionState = .idle
    private(set) var deviceInfo: DeviceInfo?
    private(set) var deviceName: String = "Anker D3200"
    private(set) var authResult: Binding.AuthResult?
    private(set) var recordings: [RecordingItem] = []
    private(set) var syncBanner: SyncBanner = .idle
    private(set) var manualWifiPrompt: ManualWifiPrompt?
    private(set) var largeTransferPrompt: LargeTransferAdvice?
    private(set) var isBusy: Bool = false
    private(set) var isSyncingBLE: Bool = false
    private(set) var isSwitchingToWifi: Bool = false
    private(set) var isBindingInProgress: Bool = false
    private(set) var logLines: [String] = []
    private(set) var hasBindingCredentials: Bool = false
    private(set) var bindingAccountPreview: String?
    let hotspotMode: HotspotCapability.Mode = HotspotCapability.detectMode()

    var settings: HeardSettings {
        didSet { settings.save() }
    }

    // MARK: - Internal Services

    @ObservationIgnored private let rootURL: URL
    @ObservationIgnored private let lastDeviceFile: URL
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let uploader = HeardUploadClient()
    @ObservationIgnored private let tokenStore = KeychainTokenStore()
    @ObservationIgnored private lazy var link = Link(restoreIdentifier: ConnectPlan.restoreIdentifier)

    @ObservationIgnored private var session: D3200Session?
    @ObservationIgnored private var connectTask: Task<Void, Never>?
    @ObservationIgnored private var autoSyncTask: Task<Void, Never>?
    @ObservationIgnored private var bleSyncTask: Task<Void, Never>?
    @ObservationIgnored private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var holdReconnect = false
    @ObservationIgnored private var cancelBLERequested = false
    @ObservationIgnored private var switchingBLERequested = false
    @ObservationIgnored private var cancelWifiRequested = false
    @ObservationIgnored private var learnedBLEBytesPerSecond: Double?
    @ObservationIgnored private var dismissedLargePromptId: String?
    @ObservationIgnored private var pendingLargePromptReason: String?
    @ObservationIgnored private var started = false

    static let connectAtLaunchKey = "heard.anker.connectAtLaunch"

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        self.rootURL = appSupport.appendingPathComponent("HeardAnker", isDirectory: true)
        self.lastDeviceFile = rootURL.appendingPathComponent("last-device.txt")
        RollingLog.shared.configure(fileURL: rootURL.appendingPathComponent("app.log"))

        self.settings = HeardSettings.load()
        do {
            self.store = try RecordingStore(rootURL: rootURL)
        } catch {
            fatalError("Failed to initialize RecordingStore: \(error)")
        }
        self.recordings = store.items
        refreshBindingCredentialsStatus()
        refreshLogs()
    }

    var isReady: Bool { connectionState == .ready && session != nil }

    var pendingDownloadCount: Int { store.pendingDownloads().count }

    var pendingUploadCount: Int { store.pendingUploads().count }

    var wifiBlockReason: WifiTransferGuard.BlockReason? {
        WifiTransferGuard.check(
            isReady: isReady,
            pendingDownloadCount: pendingDownloadCount,
            micBattery: deviceInfo?.micBattery,
            recording: deviceInfo?.recording
        )
    }

    var canStartWifiTransfer: Bool {
        !isBusy && wifiBlockReason == nil
    }

    var canStartOrSwitchToWifi: Bool {
        wifiBlockReason == nil && !isSwitchingToWifi && (!isBusy || isSyncingBLE)
    }

    // MARK: - Lifecycle

    func start() {
        guard !started else { return }
        started = true
        AdaptiveHotspotJoiner.cleanUpLeftoversIfEntitled()
        log("App 启动（iOS 后台 BLE 恢复已就绪；Wi-Fi 模式：\(hotspotMode.label)）")
        if UserDefaults.standard.bool(forKey: Self.connectAtLaunchKey) {
            beginConnecting()
        }
    }

    func connectUserInitiated() {
        UserDefaults.standard.set(true, forKey: Self.connectAtLaunchKey)
        beginConnecting()
    }

    func forgetDevice() {
        UserDefaults.standard.set(false, forKey: Self.connectAtLaunchKey)
        try? FileManager.default.removeItem(at: lastDeviceFile)
        autoSyncTask?.cancel()
        autoSyncTask = nil
        cancelBLERequested = true
        switchingBLERequested = false
        largeTransferPrompt = nil
        connectTask?.cancel()
        connectTask = nil
        link.cancelConnect()
        link.disconnect()
        session = nil
        deviceInfo = nil
        authResult = nil
        connectionState = .idle
        log("已忘记已配对的录音豆")
    }

    func loadToken() -> String {
        tokenStore.loadToken() ?? ""
    }

    func saveToken(_ token: String) throws {
        try tokenStore.saveToken(token)
        log("已更新 heard Bearer Token（存入 Keychain）")
    }

    func testServerConnection() async -> Result<String, Error> {
        do {
            let status = try await uploader.healthCheck(baseURL: settings.serverBaseURL)
            log("heard 连通性检查成功（/healthz -> \(status)）")
            return .success("连接成功（/healthz: \(status)）")
        } catch {
            log("heard 连通性检查失败：\(error.localizedDescription)")
            return .failure(error)
        }
    }

    // MARK: - BLE Connection Loop (Adapted from OpenBean DeviceController)

    private func beginConnecting() {
        guard connectTask == nil else { return }
        link.sync {
            link.onDisconnect = { [weak self] in
                Task { @MainActor in self?.handleDisconnect() }
            }
            link.logHandler = { [weak self] msg in
                Task { @MainActor in self?.log("BLE: \(msg)") }
            }
        }
        connectTask = Task { [weak self] in
            await self?.connectLoop()
        }
    }

    private func handleDisconnect() {
        log(holdReconnect ? "蓝牙已断开（Wi-Fi 快传中，暂停自动重连）" : "蓝牙已断开，准备自动重连")
        session = nil
        connectionState = .searching
        connectTask?.cancel()
        connectTask = nil
        guard !holdReconnect else { return }
        connectTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await self?.connectLoop()
        }
    }

    private func connectLoop() async {
        var delay: UInt64 = 2
        attempt = 0
        while !Task.isCancelled {
            do {
                try await link.waitPoweredOn()
                try await connectOnce()
                log("已连接录音豆（\(deviceName)）")
                return
            } catch {
                connectionState = .failed(error.localizedDescription)
                log("连接失败（\(delay) 秒后重试）：\(error)")
                attempt += 1
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                delay = min(delay * 2, 30)
            }
        }
    }

    private func connectOnce(allowAutoSync: Bool = true) async throws {
        let background = UIApplication.shared.applicationState == .background
        let restored = link.takeRestored().first
        let saved = (try? String(contentsOf: lastDeviceFile, encoding: .utf8))
            .flatMap { UUID(uuidString: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        var target = restored ?? saved.flatMap { link.retrieve($0) }
        let plan = ConnectPlan.iOS(knownDevice: target != nil, background: background, attempt: attempt)
        log("连接规划（\(background ? "后台" : "前台")，第 \(attempt + 1) 次）：\(plan)")

        var connectedId: UUID?
        if case let .direct(timeout, scanAssist, fallbackScan) = plan, let p = target {
            connectionState = timeout == nil ? .searching : .connecting
            do {
                try await link.connect(p, timeout: timeout, scanAssist: scanAssist, scanServices: [UUIDs.service])
                connectedId = p.identifier
            } catch {
                guard fallbackScan else { throw error }
                log("直连失败，回退扫描：\(error)")
                target = nil
            }
        } else {
            target = nil
        }

        if target == nil {
            connectionState = .searching
            let (seconds, servicesOnly): (Double, Bool) = switch plan {
            case let .scan(s, only): (s, only)
            default: (12, background)
            }
            let found = await link.scan(seconds: seconds, services: servicesOnly ? [UUIDs.service] : nil)
            guard let first = found.first else { throw LinkError.missing("未发现安克录音豆") }
            connectionState = .connecting
            try await link.connect(first.peripheral)
            connectedId = first.peripheral.identifier
            if !first.name.isEmpty { deviceName = first.name }
        }

        if let id = connectedId {
            try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try? id.uuidString.write(to: lastDeviceFile, atomically: true, encoding: .utf8)
        }

        let s = D3200Session(link: link)
        s.observeEvents { [weak self] event in
            Task { @MainActor in self?.handleDeviceEvent(event) }
        }

        if let info = try? await s.deviceInfo() {
            deviceInfo = info
            log("设备信息：固件 \(info.firmware)，电量 \(info.micBattery.map { "\($0)%" } ?? "?")，录音中=\(info.recording.map(String.init) ?? "?")")
        }

        try await s.handshake()
        authResult = s.authResult
        if let r = s.authResult {
            log("海外固件绑定认证 0B/8B 结果：\(r)")
        }
        try? await s.syncTime()

        session = s
        connectionState = .ready
        await refreshDeviceList()

        if allowAutoSync, settings.autoSyncOnCharge, pendingDownloadCount > 0 {
            scheduleAutoSync(reason: "连上录音豆发现未拉取录音")
        }
    }

    private func handleDeviceEvent(_ event: DeviceEvent) {
        switch event {
        case let .charging(recorder, chargingCase):
            if deviceInfo != nil {
                deviceInfo?.micCharging = recorder
                deviceInfo?.caseCharging = chargingCase
            }
            if recorder {
                log("收到设备事件：录音豆放回充电盒")
                if settings.autoSyncOnCharge {
                    beginBackgroundHold()
                    scheduleAutoSync(reason: "放回充电盒")
                }
            }
        case let .battery(recorder, chargingCase):
            if deviceInfo != nil {
                if let r = recorder { deviceInfo?.micBattery = r }
                if let c = chargingCase { deviceInfo?.caseBattery = c }
            }
        case .recordingStarted:
            deviceInfo?.recording = true
            autoSyncTask?.cancel()
            largeTransferPrompt = nil
            log("收到设备事件：开始录音")
        case .recordingStopped:
            deviceInfo?.recording = false
            log("收到设备事件：停止录音")
        }
    }

    // MARK: - Device List & BLE Sync

    func refreshDeviceList() async {
        guard let s = session, !isBusy else { return }
        do {
            if let info = try? await s.deviceInfo() { deviceInfo = info }
            let files = try await s.listFiles()
            store.mergeDeviceFiles(files, deviceSerial: deviceInfo?.serial, deviceName: deviceName)
            recordings = store.items
            log("已刷新设备列表：设备上共 \(files.count) 条，待拉取 \(pendingDownloadCount) 条")
        } catch {
            log("读取文件列表失败：\(error)")
        }
    }

    private func scheduleAutoSync(reason: String) {
        autoSyncTask?.cancel()
        autoSyncTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled else { return }
            await self?.requestBLESync(reason: reason, isAutomatic: true)
        }
    }

    func requestBLESync(reason: String = "手动点击", isAutomatic: Bool = false) async {
        guard isReady, !isBusy, !isSwitchingToWifi else { return }
        if deviceInfo?.recording == true {
            log("同步跳过（\(reason)）：录音豆正在录音中")
            return
        }

        let pending = store.pendingDownloads()
        if !pending.isEmpty, settings.promptWifiForLargeFiles {
            let isForeground = UIApplication.shared.applicationState == .active
            if !isAutomatic || isForeground {
                let speed = learnedBLEBytesPerSecond ?? LargeTransferAdvice.defaultIOSBluetoothBytesPerSecond
                if let advice = LargeTransferAdvice.evaluate(pending: pending, bluetoothBytesPerSecond: speed) {
                    if isAutomatic, dismissedLargePromptId == advice.id {
                        log("大文件提醒已被用户暂缓（\(advice.fileCount) 条，约 \(advice.formattedSizeMB)），等待手动触发")
                        return
                    }
                    pendingLargePromptReason = reason
                    largeTransferPrompt = advice
                    log("检测到较大待拉取录音（\(advice.fileCount) 条，约 \(advice.formattedSizeMB)，蓝牙预计\(advice.formattedBluetoothETA) / Wi-Fi 预计\(advice.formattedWifiETA)），弹出快传确认提醒")
                    return
                }
            }
        }

        await syncAllOverBLE(reason: reason)
    }

    func confirmLargeTransferWithWifi() async {
        largeTransferPrompt = nil
        autoSyncTask?.cancel()
        await startOrSwitchToWifiSync()
    }

    func confirmLargeTransferWithBLE() async {
        let reason = pendingLargePromptReason ?? "大文件确认走蓝牙"
        largeTransferPrompt = nil
        autoSyncTask?.cancel()
        await syncAllOverBLE(reason: reason)
    }

    func dismissLargeTransferPrompt() {
        if let id = largeTransferPrompt?.id {
            dismissedLargePromptId = id
        }
        largeTransferPrompt = nil
        autoSyncTask?.cancel()
        log("用户暂不拉取当前大文件")
    }

    func stopBLESync() {
        autoSyncTask?.cancel()
        guard isSyncingBLE, !isSwitchingToWifi else { return }
        cancelBLERequested = true
        switchingBLERequested = false
        log("用户手动停止蓝牙同步（已收分片将保留待续传）")
    }

    func syncAllOverBLE(reason: String = "手动触发") async {
        autoSyncTask?.cancel()
        guard session != nil, !isBusy else { return }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runBLESync(reason: reason)
        }
        bleSyncTask = task
        await task.value
    }

    private func runBLESync(reason: String) async {
        guard let s = session else { return }
        beginBackgroundHold()
        isBusy = true
        isSyncingBLE = true
        cancelBLERequested = false
        defer {
            isSyncingBLE = false
            isBusy = false
            bleSyncTask = nil
            endBackgroundHold()
        }

        if let info = try? await s.deviceInfo() {
            deviceInfo = info
            if info.recording == true {
                log("同步跳过（\(reason)）：录音豆正在录音中")
                return
            }
        }

        guard !cancelBLERequested else {
            if !switchingBLERequested { syncBanner = .idle }
            return
        }

        do {
            let files = try await s.listFiles()
            store.mergeDeviceFiles(files, deviceSerial: deviceInfo?.serial, deviceName: deviceName)
            recordings = store.items
        } catch {
            log("同步前刷新列表失败：\(error)")
            syncBanner = .error("刷新列表失败：\(error.localizedDescription)")
            return
        }

        guard !cancelBLERequested else {
            if !switchingBLERequested { syncBanner = .idle }
            return
        }

        let pending = store.pendingDownloads()
        guard !pending.isEmpty else {
            log("同步完成（\(reason)）：没有待拉取的新录音")
            dismissedLargePromptId = nil
            syncBanner = .idle
            if settings.autoUploadAfterPull && pendingUploadCount > 0 {
                await uploadAllPendingInternal()
            }
            return
        }

        log("开始 BLE 同步（\(reason)）：共 \(pending.count) 条")
        for (idx, item) in pending.enumerated() {
            guard !Task.isCancelled, !cancelBLERequested, let activeSession = session else { break }
            let subsequentBytes = pending.dropFirst(idx + 1).reduce(0.0) {
                $0 + SyncEstimate.audioBytes(durationMs: Double($1.durationMs))
            }
            let cancelled = await downloadOneOverBLE(
                session: activeSession,
                item: item,
                index: idx,
                total: pending.count,
                subsequentBytes: subsequentBytes
            )
            if cancelled || cancelBLERequested { break }
        }

        if pendingDownloadCount == 0 {
            dismissedLargePromptId = nil
        }

        if switchingBLERequested {
            syncBanner = .switchingToWifi("正在清理蓝牙残余流并开启录音豆热点…")
            return
        }

        syncBanner = .idle
        if settings.autoUploadAfterPull && pendingUploadCount > 0 {
            await uploadAllPendingInternal()
        }
    }

    private func downloadOneOverBLE(
        session s: D3200Session,
        item: RecordingItem,
        index: Int,
        total: Int,
        subsequentBytes: Double
    ) async -> Bool {
        let spoolURL = store.spoolURL(for: item.id)
        do {
            let spool = try FrameSpool(url: spoolURL, keepExisting: true)
            defer { spool.close() }

            let result = try await s.download(
                item.recordingFile,
                spool: spool,
                idle: 20,
                behavior: .backgroundSafe,
                log: { [weak self] msg in
                    Task { @MainActor in self?.log("BLE 下载：\(msg)") }
                },
                shouldCancel: { [weak self] in
                    await MainActor.run { self?.cancelBLERequested ?? false }
                },
                progress: { [weak self] p in
                    await MainActor.run {
                        guard let self, !self.switchingBLERequested else { return }
                        let frac = p.expected > 0 ? min(1.0, Double(p.received) / Double(p.expected)) : 0
                        let measuredBps = p.elapsed > 0.5 && p.thisAttempt > 0 ? Double(p.thisAttempt) / p.elapsed : 0
                        let kbps = measuredBps / 1024.0
                        let effectiveBps = measuredBps > 4_000
                            ? measuredBps
                            : (self.learnedBLEBytesPerSecond ?? LargeTransferAdvice.defaultIOSBluetoothBytesPerSecond)
                        let currentRem = max(0.0, Double(p.expected - p.received))
                        let remSec = SyncEstimate.seconds(bytes: currentRem + subsequentBytes, bytesPerSecond: effectiveBps)
                        self.syncBanner = .syncingBLE(
                            fileId: item.id,
                            index: index,
                            total: total,
                            receivedBytes: p.received,
                            expectedBytes: p.expected,
                            fraction: frac,
                            kbps: kbps,
                            remainingSeconds: remSec > 0 ? remSec : nil
                        )
                    }
                }
            )

            if SyncEstimate.shouldLearn(bytes: result.bytesThisAttempt, seconds: result.seconds) {
                let measured = Double(result.bytesThisAttempt) / result.seconds
                learnedBLEBytesPerSecond = SyncEstimate.blend(old: learnedBLEBytesPerSecond, measured: measured)
            }

            log("BLE 文件 \(item.id)：\(result.summary)")
            try finalizeSpoolIfComplete(item: item, spool: spool, result: result)
            return result.stop == .cancelled
        } catch {
            log("BLE 下载 \(item.id) 出错：\(error)")
            if !switchingBLERequested {
                syncBanner = .error("下载 \(item.id) 失败：\(error.localizedDescription)")
            }
            return cancelBLERequested
        }
    }

    private func finalizeSpoolIfComplete(item: RecordingItem, spool: FrameSpool, result: DownloadResult) throws {
        if case let .rejected(reason) = result.check.verdict {
            spool.close()
            try? FileManager.default.removeItem(at: store.spoolURL(for: item.id))
            try? FileManager.default.removeItem(at: store.spoolURL(for: item.id).appendingPathExtension("marks"))
            throw LinkError.missing("下载校验被拒绝：\(reason)")
        }
        guard result.check.verdict.isUsable, let firstSeq = result.received.first else {
            log("文件 \(item.id) 尚未收齐（\(result.received.count)/\(result.check.expectedFrames) 片），保留断点缓存待续传")
            return
        }

        let dest = store.audioURL(for: item.id)
        let frameCount = max(result.check.expectedFrames, Int(result.received.last! - firstSeq) + 1)
        let written = try spool.writeOgg(to: dest, first: firstSeq, count: frameCount)
        spool.close()

        // Phase 1 integrity verification: full Opus decode duration check
        guard let decodedSeconds = LocalAudio.decodedSeconds(dest), decodedSeconds > 0 else {
            try? FileManager.default.removeItem(at: dest)
            throw LinkError.missing("本地 Ogg Opus 全量解码校验失败")
        }

        let digest = try FileDigest.sha256Hex(of: dest)
        let markSeconds = spool.marks.map { SliceFlags.seconds(seq: $0, firstSeq: firstSeq) }

        try store.recordCompletedDownload(
            file: item.recordingFile,
            verifiedDuration: decodedSeconds,
            sha256: digest.hex,
            fileSize: digest.size,
            marks: markSeconds,
            deviceSerial: deviceInfo?.serial,
            deviceName: deviceName
        )
        try? FileManager.default.removeItem(at: store.spoolURL(for: item.id))
        try? FileManager.default.removeItem(at: store.spoolURL(for: item.id).appendingPathExtension("marks"))
        recordings = store.items

        log(String(format: "落盘校验通过 %u：%.1fs，%d 帧（补帧 %d），打点 %d 个，SHA256=%@…",
                   item.id, decodedSeconds, written.frames, written.filled, markSeconds.count, String(digest.hex.prefix(12))))
    }

    // MARK: - Manual Wi-Fi Fast Transfer (Free Apple ID + OpenBean 4 iOS Defenses)

    func cancelWifiTransfer() {
        cancelWifiRequested = true
        manualWifiPrompt = nil
    }

    func startOrSwitchToWifiSync() async {
        autoSyncTask?.cancel()
        largeTransferPrompt = nil
        if let reason = wifiBlockReason {
            syncBanner = .error(reason.detailMessage)
            return
        }

        if isSyncingBLE {
            guard !isSwitchingToWifi else { return }
            isSwitchingToWifi = true
            cancelBLERequested = true
            switchingBLERequested = true
            syncBanner = .switchingToWifi("正在暂停蓝牙并保留已收分片…")
            log("用户主动切换 Wi-Fi 快传：正在暂停蓝牙同步并保留断点分片")
            await bleSyncTask?.value
            isSwitchingToWifi = false
            switchingBLERequested = false
            cancelBLERequested = false

            guard pendingDownloadCount > 0 else {
                log("蓝牙同步已刚好拉完全部录音，无需再开启 Wi-Fi 热点")
                dismissedLargePromptId = nil
                syncBanner = .idle
                if settings.autoUploadAfterPull && pendingUploadCount > 0 {
                    await uploadAllPendingInternal()
                }
                return
            }

            await startManualWifiSync(forceCleanStream: true)
            return
        }

        await startManualWifiSync(forceCleanStream: false)
    }

    func startManualWifiSync(forceCleanStream: Bool = false) async {
        autoSyncTask?.cancel()
        guard !isBusy, isReady else { return }
        if let reason = wifiBlockReason {
            syncBanner = .error(reason.detailMessage)
            return
        }
        let pending = store.pendingDownloads()
        guard !pending.isEmpty else { return }

        isBusy = true
        cancelWifiRequested = false
        let idleBefore = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = idleBefore
            manualWifiPrompt = nil
            holdReconnect = false
            isBusy = false
            if session == nil && connectTask == nil {
                beginConnecting()
            }
        }

        // Defense 1: if BLE was just interrupted or residual BLE slices are still arriving, drop & reconnect cleanly before opening SoftAP
        let stray = link.straySliceAge()
        let needsCleanStream = forceCleanStream || (stray.age.map { $0 < 3 } ?? false)
        if needsCleanStream {
            syncBanner = .switchingToWifi("正在清理蓝牙残余流并开启录音豆热点…")
            if forceCleanStream {
                log("Wi-Fi 防线1：刚中断蓝牙同步，先断开重连彻底清流")
            } else {
                log("Wi-Fi 防线1：检测到蓝牙残余流（\(stray.count) 包），先断开重连清流")
            }
            link.dropConnection()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            do {
                try await connectOnce(allowAutoSync: false)
            } catch {
                syncBanner = .error("清流重连失败：\(error.localizedDescription)")
                return
            }
        }
        guard let s = session else { return }
        // Defense 2: pause BLE reconnect during SoftAP so session key isn't renegotiated
        holdReconnect = true
        // Defense 3: dynamic SSID per transfer
        let suffix = String(format: "%04x", UInt16.random(in: 0...UInt16.max))
        let ssid = "WiFi-heard-\(suffix)"
        let password = WifiSyncFlow.defaultPassword

        let joiner = AdaptiveHotspotJoiner(
            mode: hotspotMode,
            onPrompt: { [weak self] prompt in
                self?.manualWifiPrompt = prompt
            },
            shouldCancel: { [weak self] in
                MainActor.assumeIsolated { self?.cancelWifiRequested ?? true }
            }
        )

        var flow = WifiSyncFlow(
            openHotspot: { [link] in
                let reply = try await link.request(
                    Cmd.openSoftAP(ssid: ssid, password: password),
                    timeout: 12,
                    label: "开启 Wi-Fi 热点"
                ) { Rx.isTransport($0) && $0.id == 0x05 }
                guard let ep = SoftAPEndpoint(frame: reply.raw) else {
                    throw WifiSyncError.noAddress
                }
                return ep
            },
            joiner: joiner,
            makeTransport: { endpoint in WifiExport(endpoint: endpoint, crypto: s.crypto) },
            ssid: ssid,
            password: password
        )
        flow.log = { [weak self] msg in
            Task { @MainActor in self?.log("Wi-Fi: \(msg)") }
        }

        let files = pending.map(\.recordingFile)
        let report = await flow.run(
            files: files,
            spool: { [store] fileId in
                try FrameSpool(url: store.spoolURL(for: fileId), keepExisting: true)
            },
            shouldCancel: { [weak self] in
                await MainActor.run { self?.cancelWifiRequested ?? true }
            },
            step: { [weak self] step in
                await MainActor.run {
                    switch step {
                    case .openingHotspot: self?.syncBanner = .syncingWifi("正在开启录音豆 Wi-Fi 热点…")
                    case .joining:
                        let msg = self?.hotspotMode == .automaticJoin
                            ? "正在自动加入热点 \(ssid)…"
                            : "请在系统设置中连接热点 \(ssid)…"
                        self?.syncBanner = .syncingWifi(msg)
                    case .connecting: self?.syncBanner = .syncingWifi("正在连接录音豆 WSS…")
                    case let .downloading(idx, count, pct):
                        self?.syncBanner = .syncingWifi("Wi-Fi 拉取 \(idx + 1)/\(count)… \(pct)%")
                    case .leaving: self?.syncBanner = .syncingWifi("正在收尾并关闭热点…")
                    case .waitingForBluetooth: self?.syncBanner = .syncingWifi("等待蓝牙自动恢复…")
                    }
                }
            },
            fileDone: { [weak self] fileId, result, sp in
                defer { sp.close() }
                guard let self else { return }
                await MainActor.run {
                    guard let item = self.store.item(for: fileId) else { return }
                    do {
                        try self.finalizeSpoolIfComplete(item: item, spool: sp, result: result)
                    } catch {
                        self.log("Wi-Fi 落盘校验失败 \(fileId)：\(error)")
                    }
                }
            }
        )

        if let err = report.failure {
            log("Wi-Fi 快传未完成（\(report.stage)）：\(err) — 已收分片保留，蓝牙可无缝续传")
            syncBanner = .error("Wi-Fi 中断：\(err.localizedDescription)（已收分片已保留）")
        } else {
            log("Wi-Fi 快传完成（\(report.files.count) 个文件）")
            if pendingDownloadCount == 0 {
                dismissedLargePromptId = nil
            }
            syncBanner = .idle
        }

        if settings.autoUploadAfterPull && pendingUploadCount > 0 {
            await uploadAllPendingInternal()
        }
    }

    // MARK: - HTTP Upload to heard

    func uploadAllPending() async {
        guard !isBusy else { return }
        beginBackgroundHold()
        isBusy = true
        defer {
            isBusy = false
            endBackgroundHold()
        }
        await uploadAllPendingInternal()
    }

    func uploadSingle(id: UInt32) async {
        guard !isBusy, let item = store.item(for: id) else { return }
        beginBackgroundHold()
        isBusy = true
        defer {
            isBusy = false
            endBackgroundHold()
        }
        await uploadOne(item: item, done: 0, total: 1)
        syncBanner = .idle
    }

    private func uploadAllPendingInternal() async {
        let queue = store.pendingUploads()
        guard !queue.isEmpty else { return }
        let token = loadToken()
        guard HeardEndpoint.uploadURL(base: settings.serverBaseURL) != nil, !token.isEmpty else {
            log("待上传 \(queue.count) 条，但尚未配置 heard 服务器地址或 Bearer Token")
            syncBanner = .error("请先在「设置」中配置 heard 地址与 Token")
            return
        }

        for (idx, item) in queue.enumerated() {
            await uploadOne(item: item, done: idx, total: queue.count)
        }
        syncBanner = .idle
    }

    private func uploadOne(item: RecordingItem, done: Int, total: Int) async {
        let token = loadToken()
        let audioURL = store.audioURL(for: item.id)
        store.markUploading(fileId: item.id)
        recordings = store.items
        syncBanner = .uploading(fileId: item.id, done: done + 1, total: total)

        do {
            let ack = try await uploader.upload(
                item: item,
                audioURL: audioURL,
                baseURL: settings.serverBaseURL,
                token: token
            )
            store.markUploaded(fileId: item.id, ack: ack)
            recordings = store.items
            log("上传 heard 成功 \(item.id)：asset=\(ack.assetId)\(ack.deduplicated ? " (幂等去重)" : "")")

            if settings.autoDeleteAfterUpload, isReady {
                await deleteFromRecorderInternal(id: item.id)
            }
        } catch {
            store.markUploadFailed(fileId: item.id, message: error.localizedDescription)
            recordings = store.items
            log("上传 heard 失败 \(item.id)：\(error.localizedDescription)")
        }
    }

    // MARK: - Two-Phase Safe Delete from Recorder

    func deleteFromRecorder(id: UInt32) async -> String? {
        guard !isBusy else { return "当前正在同步或上传，请稍后再删" }
        isBusy = true
        defer { isBusy = false }
        return await deleteFromRecorderInternal(id: id)
    }

    @discardableResult
    private func deleteFromRecorderInternal(id: UInt32) async -> String? {
        guard let s = session, let item = store.item(for: id) else {
            return "未连接录音豆或记录不存在"
        }

        let audioPath = store.audioURL(for: id)
        do {
            let after = try await s.deleteFile(id: id) { latestFile in
                let decodedSeconds = LocalAudio.decodedSeconds(audioPath)
                var freshItem = item
                freshItem.durationMs = latestFile.durationMs
                freshItem.onRecorder = true
                if let refusal = TwoPhaseDeletePolicy.check(
                    item: freshItem,
                    localDecodedSeconds: decodedSeconds,
                    recorderRecording: false,
                    busy: false
                ) {
                    throw refusal
                }
            }
            store.markDeletedFromRecorder(fileId: id)
            store.mergeDeviceFiles(after, deviceSerial: deviceInfo?.serial, deviceName: deviceName)
            recordings = store.items
            log("两段式安全删机完成 \(id)（本地全解码校验 + heard ACK + 删后回读核验均通过）")
            return nil
        } catch let refusal as TwoPhaseDeletePolicy.Refusal {
            log("拒绝删机 \(id)：\(refusal)")
            return refusal.description
        } catch let err as DeleteError {
            log("删机安全门拦截 \(id)：\(err)")
            return err.description
        } catch {
            log("删机指令失败 \(id)：\(error)")
            return "删机失败：\(error.localizedDescription)"
        }
    }

    // MARK: - Overseas 03.56+ / 03.68 Binding Credentials

    func refreshBindingCredentialsStatus() {
        if let creds = BindingCredentials.load() {
            hasBindingCredentials = true
            bindingAccountPreview = String(creds.accountId.prefix(12)) + "…"
        } else {
            hasBindingCredentials = false
            bindingAccountPreview = nil
        }
    }

    func importBindingCredentials(accountId: String, bindingKeyHex: String) throws {
        let acc = accountId.trimmingCharacters(in: .whitespacesAndNewlines)
        let hex = bindingKeyHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !acc.isEmpty, acc.utf8.count <= 250 else {
            throw LinkError.missing("accountId 不能为空且不超过 250 字节")
        }
        guard hex.utf8.count == 64 else {
            throw LinkError.missing("bindingKeyHex 必须是 64 位十六进制（32 字节）")
        }
        var bytes: [UInt8] = []
        var idx = hex.startIndex
        while idx < hex.endIndex {
            let next = hex.index(idx, offsetBy: 2)
            guard let b = UInt8(hex[idx..<next], radix: 16) else {
                throw LinkError.missing("bindingKeyHex 包含非法十六进制字符")
            }
            bytes.append(b)
            idx = next
        }
        try? FileManager.default.removeItem(at: BindingCredentials.defaultURL)
        try BindingCredentials(accountId: acc, key: bytes).save()
        refreshBindingCredentialsStatus()
        log("已导入海外 03.56+ 绑定凭证（\(bindingAccountPreview ?? "")），重连后生效")
    }

    func bindConnectedOverseasDevice() async throws {
        guard let s = session else {
            throw LinkError.missing("请先连接未绑定的海外版录音豆")
        }
        isBindingInProgress = true
        defer { isBindingInProgress = false }
        log("发送 0B/87 绑定请求：请按一下录音豆充电盒按键确认（最多等待 60 秒）")
        let creds = try await s.bind(timeout: 60)
        try? FileManager.default.removeItem(at: BindingCredentials.defaultURL)
        try creds.save()
        let auth = await s.authenticateIfConfigured(credentials: creds)
        authResult = auth
        refreshBindingCredentialsStatus()
        log("海外 03.56+ 绑定完成并保存密钥，0B/8B 认证结果：\(String(describing: auth))")
        await refreshDeviceList()
    }

    func clearBindingCredentials() {
        try? FileManager.default.removeItem(at: BindingCredentials.defaultURL)
        refreshBindingCredentialsStatus()
        log("已清除海外 03.56+ 绑定凭证（国行 4.92 免认证不受影响）")
    }

    // MARK: - Background Time & Logs

    private func beginBackgroundHold() {
        guard bgTaskId == .invalid else { return }
        bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "HeardAnkerSync") { [weak self] in
            Task { @MainActor in
                self?.log("系统后台时间到期，保存当前断点缓存")
                self?.endBackgroundHold()
            }
        }
    }

    private func endBackgroundHold() {
        guard bgTaskId != .invalid else { return }
        UIApplication.shared.endBackgroundTask(bgTaskId)
        bgTaskId = .invalid
    }

    func refreshLogs() {
        logLines = RollingLog.shared.snapshot()
    }

    func clearLogs() {
        RollingLog.shared.clear()
        logLines = []
    }

    private func log(_ msg: String) {
        RollingLog.shared.write(msg)
        logLines = RollingLog.shared.snapshot()
    }
}
