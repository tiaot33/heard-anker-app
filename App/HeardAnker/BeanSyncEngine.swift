// SPDX-License-Identifier: Apache-2.0

import Foundation
import HeardSyncKit
import Observation
import OpenBeanKit
import UIKit

private enum SyncEngineError: Error, LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case let .message(msg): return msg
        }
    }
}

private final class WeakEngineBox: @unchecked Sendable {
    weak var value: BeanSyncEngine?
    init(_ value: BeanSyncEngine) { self.value = value }
}

private final class UploadProgressThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastEmit: TimeInterval = 0

    func shouldEmit(sent: Int64, total: Int64) -> Bool {
        if sent <= 0 || sent >= total { return true }
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        guard now - lastEmit >= 0.08 else { return false }
        lastEmit = now
        return true
    }
}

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

        var shortStatusLabel: String {
            switch self {
            case .idle: return "未连接"
            case .searching: return "正在寻找录音豆…"
            case .connecting: return "正在连接与握手…"
            case .ready: return "已连接"
            case .failed: return "连接失败"
            }
        }

        var isConnectingInFlight: Bool {
            switch self {
            case .searching, .connecting: return true
            case .idle, .ready, .failed: return false
            }
        }
    }

    enum WifiTransferProgress: Equatable {
        case stage(String)
        case downloading(
            fileId: UInt32,
            index: Int,
            total: Int,
            receivedBytes: Int,
            expectedBytes: Int,
            fraction: Double,
            kbps: Double,
            remainingSeconds: Double?
        )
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
        case syncingWifi(WifiTransferProgress)
        case verifying(fileId: UInt32)
        case uploading(
            fileId: UInt32,
            done: Int,
            total: Int,
            fileSizeBytes: Int64?,
            fraction: Double,
            hostDisplay: String
        )
        case error(String)
    }

    // MARK: - Observable State

    private(set) var connectionState: ConnectionState = .idle
    private(set) var deviceInfo: DeviceInfo?
    private(set) var deviceName: String = "Anker D3200"
    private(set) var authResult: Binding.AuthResult?
    private(set) var recordings: [RecordingItem] = []
    private(set) var syncBanner: SyncBanner = .idle
    private var wifiPromptState = ManualWifiPromptState()
    var manualWifiPrompt: ManualWifiPrompt? { wifiPromptState.prompt }
    private(set) var largeTransferPrompt: LargeTransferAdvice?
    private(set) var isBusy: Bool = false
    private(set) var isSyncingBLE: Bool = false
    private(set) var isSyncingWifi: Bool = false
    private(set) var isSwitchingToWifi: Bool = false
    private(set) var isUploading: Bool = false
    private(set) var isBindingInProgress: Bool = false
    private(set) var logLines: [String] = []
    private(set) var hasSavedToken: Bool = false
    private(set) var spoolProgressById: [UInt32: Double] = [:]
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
    @ObservationIgnored private var learnedBLEBytesPerSecond: Double?
    @ObservationIgnored private var learnedWifiBytesPerSecond: Double?
    @ObservationIgnored private var wifiCompletedThisRun = 0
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
        refreshSavedTokenStatus()
        refreshSpoolProgress()
        refreshBindingCredentialsStatus()
        refreshLogs()
    }

    var isReady: Bool { connectionState == .ready && session != nil }

    var pendingDownloadCount: Int { store.pendingDownloads().count }

    var pendingUploadCount: Int { store.pendingUploads().count }

    var uploadedCount: Int { recordings.filter { $0.uploadState.isUploaded }.count }

    var totalRecordingsBytes: Int64 {
        recordings.reduce(Int64(0)) { $0 + $1.displaySizeBytes }
    }

    var pendingDownloadTotalBytes: Int64 {
        store.pendingDownloads().reduce(Int64(0)) { $0 + $1.displaySizeBytes }
    }

    var pendingUploadTotalBytes: Int64 {
        store.pendingUploads().reduce(Int64(0)) { $0 + $1.displaySizeBytes }
    }

    var canCancelWifiTransfer: Bool {
        isSyncingWifi && !wifiPromptState.cancelFlag.isCancelled
    }

    func liveDownloadFraction(for item: RecordingItem) -> (fraction: Double, isWifi: Bool)? {
        guard !item.downloaded else { return nil }
        let disk = spoolProgressById[item.id] ?? 0
        switch syncBanner {
        case let .syncingWifi(.downloading(fileId, _, _, _, _, fraction, _, _)) where fileId == item.id:
            return (max(fraction, disk), true)
        case let .syncingBLE(fileId, _, _, _, _, fraction, _, _) where fileId == item.id:
            return (max(fraction, disk), false)
        default:
            return nil
        }
    }

    func liveUploadFraction(for item: RecordingItem) -> Double? {
        if case let .uploading(fileId, _, _, _, fraction, _) = syncBanner, fileId == item.id {
            return fraction
        }
        return nil
    }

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
        guard !isReady else { return }
        UserDefaults.standard.set(true, forKey: Self.connectAtLaunchKey)
        if connectTask != nil {
            connectTask?.cancel()
            connectTask = nil
            link.cancelConnect()
        }
        beginConnecting()
    }

    func stopConnecting() {
        UserDefaults.standard.set(false, forKey: Self.connectAtLaunchKey)
        connectTask?.cancel()
        connectTask = nil
        link.cancelConnect()
        link.dropConnection()
        if !isReady {
            connectionState = .idle
        }
        log("已停止连接录音豆")
    }

    func forgetDevice() {
        UserDefaults.standard.set(false, forKey: Self.connectAtLaunchKey)
        try? FileManager.default.removeItem(at: lastDeviceFile)
        autoSyncTask?.cancel()
        autoSyncTask = nil
        cancelBLERequested = true
        switchingBLERequested = false
        wifiPromptState.cancelTransfer()
        largeTransferPrompt = nil
        connectTask?.cancel()
        connectTask = nil
        link.cancelConnect()
        link.dropConnection()
        session = nil
        deviceInfo = nil
        authResult = nil
        connectionState = .idle
        log("已忘记已配对的录音豆")
    }

    func clearSyncError() {
        if case .error = syncBanner {
            syncBanner = .idle
        }
    }

    func refreshSavedTokenStatus() {
        hasSavedToken = tokenStore.hasSavedToken
    }

    func refreshSpoolProgress() {
        var next: [UInt32: Double] = [:]
        for item in store.items where !item.downloaded {
            if let frac = store.cachedSpoolFraction(for: item) {
                next[item.id] = frac
            }
        }
        if spoolProgressById != next {
            spoolProgressById = next
        }
    }

    func loadToken() -> String {
        tokenStore.loadToken() ?? ""
    }

    @discardableResult
    func saveToken(_ token: String) throws -> TokenSaveOutcome {
        let outcome = try tokenStore.applyTokenInput(token)
        hasSavedToken = tokenStore.hasSavedToken
        log(outcome.logMessage)
        return outcome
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
        connectionState = .searching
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
            guard !Task.isCancelled else { return }
            await self?.connectLoop()
        }
    }

    private func connectLoop() async {
        var delay: UInt64 = 2
        attempt = 0
        while !Task.isCancelled {
            connectionState = .searching
            do {
                try await link.waitPoweredOn()
                try Task.checkCancellation()
                try await connectOnce()
                connectTask = nil
                log("已连接录音豆（\(deviceName)）")
                return
            } catch {
                guard !Task.isCancelled else { return }
                connectionState = .failed(error.localizedDescription)
                log("连接失败（\(delay) 秒后重试）：\(error.localizedDescription)")
                attempt += 1
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled else { return }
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
            try Task.checkCancellation()
            guard let first = found.first else { throw LinkError.missing("安克录音豆") }
            connectionState = .connecting
            try await link.connect(first.peripheral)
            connectedId = first.peripheral.identifier
            if !first.name.isEmpty { deviceName = first.name }
        }

        try Task.checkCancellation()
        if let id = connectedId {
            try? FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
            try? id.uuidString.write(to: lastDeviceFile, atomically: true, encoding: .utf8)
        }

        let s = D3200Session(link: link)
        s.observeEvents { [weak self] event in
            Task { @MainActor in self?.handleDeviceEvent(event) }
        }

        // 等待 BLE ATT MTU > 20 字节协商完成，防止后台恢复刚连上时 75 字节 2E/01 ECDH 握手被按 20 字节拆包导致共享密钥错乱
        _ = await link.waitForWriteLimit(timeout: 3)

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

        try Task.checkCancellation()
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
            refreshSpoolProgress()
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
        guard isReady, !isBusy, !isSwitchingToWifi, largeTransferPrompt == nil else { return }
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
                    autoSyncTask?.cancel()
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
        guard let id = largeTransferPrompt?.id else { return }
        dismissedLargePromptId = id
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
            refreshSpoolProgress()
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
            refreshSpoolProgress()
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
            if settings.autoUploadAfterPull && !store.pendingUploads(includeFailed: false).isEmpty {
                await uploadAllPendingInternal(includeFailed: false)
            }
            return
        }

        log("开始 BLE 同步（\(reason)）：共 \(pending.count) 条")
        var completedNewDownloads = 0
        for (idx, item) in pending.enumerated() {
            guard !Task.isCancelled, !cancelBLERequested, let activeSession = session else { break }
            let subsequentBytes = pending.dropFirst(idx + 1).reduce(0.0) {
                $0 + SyncEstimate.audioBytes(durationMs: Double($1.durationMs))
            }
            let outcome = await downloadOneOverBLE(
                session: activeSession,
                item: item,
                index: idx,
                total: pending.count,
                subsequentBytes: subsequentBytes
            )
            if outcome.completed {
                completedNewDownloads += 1
            }
            if outcome.stopBatch || cancelBLERequested {
                if !cancelBLERequested, idx + 1 < pending.count {
                    log("录音豆当前正忙或连接中断，暂停本轮其余 \(pending.count - idx - 1) 条文件的连续请求")
                }
                break
            }
        }

        if pendingDownloadCount == 0 {
            dismissedLargePromptId = nil
        }

        if switchingBLERequested {
            syncBanner = .switchingToWifi("正在清理蓝牙残余流并开启录音豆热点…")
            return
        }

        if case .error = syncBanner {} else {
            syncBanner = .idle
        }
        let includeFailed = completedNewDownloads > 0
        if settings.autoUploadAfterPull && !store.pendingUploads(includeFailed: includeFailed).isEmpty {
            await uploadAllPendingInternal(includeFailed: includeFailed)
        }
    }

    private func downloadOneOverBLE(
        session s: D3200Session,
        item: RecordingItem,
        index: Int,
        total: Int,
        subsequentBytes: Double
    ) async -> (stopBatch: Bool, completed: Bool) {
        let spoolURL = store.spoolURL(for: item.id)
        defer { refreshSpoolProgress() }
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
            let disposition = try await finalizeSpoolIfComplete(item: item, spool: spool, result: result)
            switch disposition {
            case .completed:
                return (result.stop == .cancelled, true)
            case let .preservedPartial(stopBatch, notice):
                if let notice, !switchingBLERequested {
                    syncBanner = .error(notice)
                }
                return (stopBatch || result.stop == .cancelled, false)
            }
        } catch {
            log("BLE 下载 \(item.id) 出错：\(error)")
            if !switchingBLERequested {
                syncBanner = .error("下载 \(item.id) 失败：\(error.localizedDescription)")
            }
            return (cancelBLERequested, false)
        }
    }

    @discardableResult
    private func finalizeSpoolIfComplete(
        item: RecordingItem,
        spool: FrameSpool,
        result: DownloadResult
    ) async throws -> SpoolFinalizeDisposition {
        let fileId = item.id
        let disposition = try await store.finalizeSpoolDownload(
            item: item,
            spool: spool,
            result: result,
            deviceSerial: deviceInfo?.serial,
            deviceName: deviceName,
            onBeginVerifying: { [weak self] in
                guard let self, !self.switchingBLERequested else { return }
                self.syncBanner = .verifying(fileId: fileId)
            }
        )
        switch disposition {
        case let .completed(decodedSeconds, frames, filled, marksCount, sha256Prefix):
            recordings = store.items
            refreshSpoolProgress()
            log(String(format: "落盘校验通过 %u：%.1fs，%d 帧（补帧 %d），打点 %d 个，SHA256=%@…",
                       item.id, decodedSeconds, frames, filled, marksCount, sha256Prefix))
        case let .preservedPartial(_, notice):
            refreshSpoolProgress()
            if let notice {
                log("文件 \(item.id) 暂缓续传：\(notice)")
            } else {
                log("文件 \(item.id) 尚未收齐（\(result.received.count)/\(result.check.expectedFrames) 片），保留断点缓存待续传")
            }
        }
        return disposition
    }

    private func handleWifiFileDone(fileId: UInt32, result: DownloadResult, spool: FrameSpool) async {
        guard let item = store.item(for: fileId) else {
            await Task.detached(priority: .utility) { spool.close() }.value
            return
        }
        do {
            let disposition = try await finalizeSpoolIfComplete(item: item, spool: spool, result: result)
            if case .completed = disposition {
                wifiCompletedThisRun += 1
            }
        } catch {
            log("Wi-Fi 落盘校验失败 \(fileId)：\(error)")
        }
    }

    private func applyWifiStep(_ step: WifiSyncStep, ssid: String) {
        switch step {
        case .openingHotspot:
            syncBanner = .syncingWifi(.stage("正在开启录音豆 Wi-Fi 热点…"))
        case .joining:
            let msg = hotspotMode == .automaticJoin
                ? "正在自动加入热点 \(ssid)…"
                : "请在系统设置中连接热点 \(ssid)…"
            syncBanner = .syncingWifi(.stage(msg))
        case .connecting:
            syncBanner = .syncingWifi(.stage("正在连接录音豆 WSS…"))
        case let .downloading(idx, count, pct):
            if case let .syncingWifi(.downloading(fileId, curIdx, _, _, _, _, _, _)) = syncBanner,
               curIdx == idx, fileId > 0 {
                return
            }
            syncBanner = .syncingWifi(.stage("Wi-Fi 拉取 \(idx + 1)/\(count)… \(pct)%"))
        case .leaving:
            syncBanner = .syncingWifi(.stage("正在收尾并关闭热点…"))
        case .waitingForBluetooth:
            syncBanner = .syncingWifi(.stage("等待蓝牙自动恢复…"))
        }
    }

    private func applyWifiTelemetry(_ t: WifiDownloadTelemetry, files: [RecordingFile]) {
        if t.elapsed >= 1.0, t.bytesThisAttempt >= 256_000 {
            learnedWifiBytesPerSecond = SyncEstimate.blend(old: learnedWifiBytesPerSecond, measured: t.bytesPerSecond)
        }
        let subsequentBytes = files.dropFirst(t.index + 1).reduce(0.0) { $0 + Double($1.audioBytes) }
        let effectiveBps = t.bytesPerSecond > 50_000
            ? t.bytesPerSecond
            : (learnedWifiBytesPerSecond ?? 950_000)
        let currentRem = max(0.0, Double(t.expectedBytes - t.receivedBytes))
        let remSec = SyncEstimate.seconds(bytes: currentRem + subsequentBytes, bytesPerSecond: effectiveBps)
        syncBanner = .syncingWifi(.downloading(
            fileId: t.fileId,
            index: t.index,
            total: t.total,
            receivedBytes: t.receivedBytes,
            expectedBytes: t.expectedBytes,
            fraction: t.fraction,
            kbps: t.kbps,
            remainingSeconds: remSec > 0 ? remSec : nil
        ))
    }

    // MARK: - Manual Wi-Fi Fast Transfer (Free Apple ID + OpenBean 4 iOS Defenses)

    func cancelWifiTransfer() {
        wifiPromptState.cancelTransfer()
    }

    func dismissManualWifiPromptIfPresented() {
        wifiPromptState.dismissIfPresented()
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
        isSyncingWifi = true
        wifiCompletedThisRun = 0
        wifiPromptState.beginTransfer()
        let cancelFlag = wifiPromptState.cancelFlag
        let idleBefore = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = idleBefore
            wifiPromptState.setPrompt(nil)
            holdReconnect = false
            isSyncingWifi = false
            isBusy = false
            refreshSpoolProgress()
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
                self?.wifiPromptState.setPrompt(prompt)
            },
            shouldCancel: {
                cancelFlag.isCancelled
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
            shouldCancel: {
                cancelFlag.isCancelled
            },
            step: { [weak self] step in
                self?.applyWifiStep(step, ssid: ssid)
            },
            onProgress: { [weak self] telemetry in
                self?.applyWifiTelemetry(telemetry, files: files)
            },
            fileDone: { [weak self] fileId, result, sp in
                guard let self else {
                    await Task.detached(priority: .utility) { sp.close() }.value
                    return
                }
                await self.handleWifiFileDone(fileId: fileId, result: result, spool: sp)
            }
        )
        isSyncingWifi = false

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

        let includeFailed = wifiCompletedThisRun > 0
        if !cancelFlag.isCancelled,
           settings.autoUploadAfterPull,
           !store.pendingUploads(includeFailed: includeFailed).isEmpty {
            let token = loadToken()
            guard HeardEndpoint.uploadURL(base: settings.serverBaseURL) != nil, !token.isEmpty else {
                log("待上传 \(store.pendingUploads(includeFailed: includeFailed).count) 条，但尚未配置 heard 服务器地址或 Bearer Token")
                syncBanner = .error("请先在「设置」中配置 heard 地址与 Token")
                return
            }

            if report.joined || report.endpoint != nil {
                syncBanner = .syncingWifi(.stage("等待网络恢复以自动上传 heard…"))
                log("Wi-Fi 快传收尾：正在等待手机离开热点网段并恢复可用网络…")
                let hotspotIP = report.endpoint?.ip ?? "192.168.43.1"
                let networkReady = await NetworkRecoveryWaiter.waitForLiveNetwork(
                    hotspotDeviceIP: hotspotIP,
                    timeout: 20,
                    dnsSettleDelay: 1.0,
                    isCancelled: { cancelFlag.isCancelled || Task.isCancelled }
                )
                guard networkReady else {
                    if !cancelFlag.isCancelled {
                        log("等待网络恢复超时，暂缓自动上传（保留待上传状态，避免离线 DNS 报错）")
                        syncBanner = .error("热点已关闭，待网络恢复后可点击上传")
                    }
                    return
                }
                log("网络已恢复，开始自动上传至 heard")
            }

            await uploadAllPendingInternal(includeFailed: includeFailed)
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
        await uploadAllPendingInternal(includeFailed: true)
    }

    func uploadSingle(id: UInt32) async {
        guard !isBusy, let item = store.item(for: id) else { return }
        beginBackgroundHold()
        isBusy = true
        isUploading = true
        defer {
            isUploading = false
            isBusy = false
            endBackgroundHold()
        }
        await uploadOne(item: item, done: 0, total: 1)
        if case .error = syncBanner {} else {
            syncBanner = .idle
        }
    }

    private func uploadAllPendingInternal(includeFailed: Bool = true) async {
        let queue = store.pendingUploads(includeFailed: includeFailed)
        guard !queue.isEmpty else { return }
        let token = loadToken()
        guard HeardEndpoint.uploadURL(base: settings.serverBaseURL) != nil, !token.isEmpty else {
            log("待上传 \(queue.count) 条，但尚未配置 heard 服务器地址或 Bearer Token")
            syncBanner = .error("请先在「设置」中配置 heard 地址与 Token")
            return
        }

        isUploading = true
        defer { isUploading = false }
        for (idx, item) in queue.enumerated() {
            await uploadOne(item: item, done: idx, total: queue.count)
        }
        if case .error = syncBanner {} else {
            syncBanner = .idle
        }
    }

    private func applyUploadProgress(
        fileId: UInt32,
        done: Int,
        total: Int,
        fileSizeBytes: Int64?,
        fraction: Double,
        hostDisplay: String
    ) {
        guard case let .uploading(activeId, _, _, _, _, _) = syncBanner, activeId == fileId else {
            return
        }
        syncBanner = .uploading(
            fileId: fileId,
            done: done,
            total: total,
            fileSizeBytes: fileSizeBytes,
            fraction: fraction,
            hostDisplay: hostDisplay
        )
    }

    private func uploadOne(item: RecordingItem, done: Int, total: Int) async {
        let token = loadToken()
        let audioURL = store.audioURL(for: item.id)
        let fileId = item.id
        let doneIndex = done + 1
        let displayBytes = item.displaySizeBytes
        let hostDisplay = HeardEndpoint.uploadURL(base: settings.serverBaseURL)?.host ?? settings.serverBaseURL

        store.markUploading(fileId: fileId)
        recordings = store.items
        syncBanner = .uploading(
            fileId: fileId,
            done: doneIndex,
            total: total,
            fileSizeBytes: displayBytes,
            fraction: 0,
            hostDisplay: hostDisplay
        )

        let throttle = UploadProgressThrottle()
        let weakEngine = WeakEngineBox(self)

        do {
            let ack = try await uploader.upload(
                item: item,
                audioURL: audioURL,
                baseURL: settings.serverBaseURL,
                token: token,
                onProgress: { sent, expected in
                    guard throttle.shouldEmit(sent: sent, total: expected) else { return }
                    let frac = expected > 0 ? min(1.0, max(0.0, Double(sent) / Double(expected))) : 0
                    Task { @MainActor in
                        weakEngine.value?.applyUploadProgress(
                            fileId: fileId,
                            done: doneIndex,
                            total: total,
                            fileSizeBytes: displayBytes,
                            fraction: frac,
                            hostDisplay: hostDisplay
                        )
                    }
                }
            )
            store.markUploaded(fileId: item.id, ack: ack)
            recordings = store.items
            let ackLabel: String
            if !ack.assetId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ackLabel = "asset=\(ack.assetId)"
            } else if let rawId = ack.rawRecordingId?.trimmingCharacters(in: .whitespacesAndNewlines), !rawId.isEmpty {
                ackLabel = "raw=\(rawId)"
            } else {
                ackLabel = "id=\(ack.verifiedIdentifier ?? ack.jobId)"
            }
            log("上传 heard 成功 \(item.id)：\(ackLabel)\(ack.deduplicated ? " (幂等去重)" : "")")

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
                let decodedSeconds = await Task.detached(priority: .utility) {
                    dispatchPrecondition(condition: .notOnQueue(.main))
                    return LocalAudio.decodedSeconds(audioPath)
                }.value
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
        let creds = try Binding.parseCredentials(accountId: accountId, bindingKeyHex: bindingKeyHex)
        try? FileManager.default.removeItem(at: BindingCredentials.defaultURL)
        try creds.save()
        refreshBindingCredentialsStatus()
        log("已导入海外 03.56+ 绑定凭证（\(bindingAccountPreview ?? "")），重连后生效")
    }

    func bindConnectedOverseasDevice() async throws {
        guard let s = session else {
            throw SyncEngineError.message("请先连接未绑定的海外版录音豆")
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
