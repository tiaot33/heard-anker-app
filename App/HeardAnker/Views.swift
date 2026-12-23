// SPDX-License-Identifier: Apache-2.0

import HeardSyncKit
import OpenBeanKit
import SwiftUI
import UIKit

struct RootView: View {
    @Bindable var engine: BeanSyncEngine

    var body: some View {
        TabView {
            SyncTabView(engine: engine)
                .tabItem { Label("同步", systemImage: "waveform.circle") }
            SettingsTabView(engine: engine)
                .tabItem { Label("设置", systemImage: "gearshape") }
            LogTabView(engine: engine)
                .tabItem { Label("日志", systemImage: "doc.text") }
        }
        .sheet(isPresented: Binding(
            get: { engine.manualWifiPrompt != nil },
            set: { if !$0 { engine.cancelWifiTransfer() } }
        )) {
            if let prompt = engine.manualWifiPrompt {
                ManualWifiSheet(prompt: prompt, onCancel: { engine.cancelWifiTransfer() })
            }
        }
    }
}

// MARK: - Sync Tab

struct SyncTabView: View {
    @Bindable var engine: BeanSyncEngine
    @State private var deleteCandidate: RecordingItem?
    @State private var alertMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    deviceStatusCard
                }

                if case .idle = engine.syncBanner {} else {
                    Section {
                        bannerView
                    }
                }

                Section("录音列表（\(engine.recordings.count)）") {
                    if engine.recordings.isEmpty {
                        ContentUnavailableView(
                            "暂无录音记录",
                            systemImage: "mic.slash",
                            description: Text("连接安克录音豆（D3200）后会自动读取文件列表。")
                        )
                    } else {
                        ForEach(engine.recordings) { item in
                            RecordingRowView(
                                item: item,
                                isReady: engine.isReady,
                                isBusy: engine.isBusy,
                                onUpload: { Task { await engine.uploadSingle(id: item.id) } },
                                onDelete: { deleteCandidate = item }
                            )
                        }
                    }
                }
            }
            .navigationTitle("Heard Anker")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if engine.isReady {
                        Button {
                            Task { await engine.refreshDeviceList() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(engine.isBusy)
                    }
                }
            }
            .confirmationDialog(
                "确认从录音豆删除？",
                isPresented: Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
                titleVisibility: .visible
            ) {
                if let candidate = deleteCandidate {
                    Button("确认删除录音豆原音", role: .destructive) {
                        Task {
                            if let err = await engine.deleteFromRecorder(id: candidate.id) {
                                alertMessage = err
                            }
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将再次执行两段式校验（本地全解码时长校验 + heard 上传确认）后才发送删机指令，删除后录音豆内不可恢复。")
            }
            .alert("提示", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .sheet(
                isPresented: Binding(
                    get: { engine.largeTransferPrompt != nil },
                    set: { if !$0 { engine.dismissLargeTransferPrompt() } }
                )
            ) {
                if let advice = engine.largeTransferPrompt {
                    LargeTransferSheet(
                        advice: advice,
                        hotspotMode: engine.hotspotMode,
                        wifiBlockReason: engine.wifiBlockReason,
                        onUseWifi: { Task { await engine.confirmLargeTransferWithWifi() } },
                        onUseBLE: { Task { await engine.confirmLargeTransferWithBLE() } },
                        onCancel: { engine.dismissLargeTransferPrompt() }
                    )
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                }
            }
        }
    }

    @ViewBuilder
    private var deviceStatusCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Circle()
                    .fill(statusColor)
                    .frame(width: 10, height: 10)
                Text(engine.deviceName)
                    .font(.headline)
                Spacer()
                Text(engine.connectionState.label)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if let info = engine.deviceInfo {
                HStack(spacing: 14) {
                    if let bat = info.micBattery {
                        Label("\(bat)%\(info.micCharging ? " ⚡︎" : "")", systemImage: "battery.100")
                    }
                    if !info.firmware.isEmpty {
                        Label("FW \(info.firmware)", systemImage: "cpu")
                    }
                    if info.recording == true {
                        Label("录音中", systemImage: "record.circle")
                            .foregroundStyle(.red)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if let auth = engine.authResult {
                Text("海外 0B/8B 认证：\(String(describing: auth))")
                    .font(.caption2)
                    .foregroundStyle(auth == .ok ? .green : .orange)
            }

            HStack(spacing: 10) {
                if !engine.isReady {
                    Button("连接录音豆") {
                        engine.connectUserInitiated()
                    }
                    .buttonStyle(.borderedProminent)
                } else {
                    Button("蓝牙同步 (\(engine.pendingDownloadCount))") {
                        Task { await engine.requestBLESync(reason: "手动点击") }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(engine.isBusy || engine.isSwitchingToWifi || engine.pendingDownloadCount == 0 || engine.deviceInfo?.recording == true)

                    Button {
                        Task { await engine.startOrSwitchToWifiSync() }
                    } label: {
                        Label(engine.isSyncingBLE ? "切换 Wi-Fi 快传" : "Wi-Fi 快传", systemImage: "wifi")
                    }
                    .buttonStyle(.bordered)
                    .disabled(!engine.canStartOrSwitchToWifi)
                }

                if engine.pendingUploadCount > 0 {
                    Button("上传 (\(engine.pendingUploadCount))") {
                        Task { await engine.uploadAllPending() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(engine.isBusy || engine.isSwitchingToWifi)
                }
            }

            if let block = engine.wifiBlockReason, block.isHardwareBlock {
                Label(block.shortMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(block.isDanger ? .red : .orange)
            }

            Text("提示：保持 App 在后台勿上滑强杀；国行 4.92 联调期只需在系统设置关闭飞书蓝牙权限即可直连。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var bannerView: some View {
        switch engine.syncBanner {
        case .idle:
            EmptyView()
        case let .syncingBLE(fileId, idx, total, receivedBytes, expectedBytes, fraction, kbps, remainingSeconds):
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("BLE 拉取 \(idx + 1)/\(total)（#\(fileId)）")
                        .font(.subheadline.bold())
                    Spacer()
                    Text(String(format: "%.1f KB/s", kbps))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: fraction)
                HStack {
                    if expectedBytes > 0 {
                        Text(String(format: "已收 %.1f / %.1f MB", Double(receivedBytes) / 1_000_000.0, Double(expectedBytes) / 1_000_000.0))
                    } else {
                        Text(String(format: "已收 %.1f MB", Double(receivedBytes) / 1_000_000.0))
                    }
                    Spacer()
                    if let rem = remainingSeconds {
                        Text("约剩 \(LargeTransferAdvice.formatETA(rem, includeApproxPrefix: false))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)

                HStack(spacing: 8) {
                    Button {
                        Task { await engine.startOrSwitchToWifiSync() }
                    } label: {
                        Label("改用 Wi-Fi 快传", systemImage: "wifi")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(engine.wifiBlockReason != nil || engine.isSwitchingToWifi)

                    Button {
                        engine.stopBLESync()
                    } label: {
                        Label("停止", systemImage: "stop.fill")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(engine.isSwitchingToWifi)
                }

                if let block = engine.wifiBlockReason, block.isHardwareBlock {
                    Label(block.shortMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(block.isDanger ? .red : .orange)
                }
            }
            .padding(.vertical, 2)
        case let .switchingToWifi(msg):
            HStack(spacing: 10) {
                ProgressView()
                Text(msg).font(.subheadline)
            }
        case let .syncingWifi(msg):
            HStack {
                ProgressView()
                Text(msg).font(.subheadline)
            }
        case let .uploading(fileId, done, total):
            HStack {
                ProgressView()
                Text("上传 heard \(done)/\(total)（#\(fileId)）…").font(.subheadline)
            }
        case let .error(msg):
            Label(msg, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(.red)
        }
    }

    private var statusColor: Color {
        switch engine.connectionState {
        case .ready: return .green
        case .searching, .connecting: return .orange
        case .failed: return .red
        case .idle: return .gray
        }
    }
}

struct RecordingRowView: View {
    let item: RecordingItem
    let isReady: Bool
    let isBusy: Bool
    let onUpload: () -> Void
    let onDelete: () -> Void

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(Self.dateFormatter.string(from: item.startDate))
                    .font(.headline.monospacedDigit())
                Text(formatDuration(item.durationSeconds))
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                if !item.marks.isEmpty {
                    Label("\(item.marks.count)", systemImage: "star.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Spacer()
                statusBadge
            }

            HStack(spacing: 12) {
                Text("#\(item.id)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                if item.onRecorder {
                    Text("设备上")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else {
                    Text("已从设备清理")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()

                if item.downloaded && !item.uploadState.isUploaded {
                    Button("上传", action: onUpload)
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .disabled(isBusy)
                }

                if item.onRecorder && item.downloaded && item.uploadState.isUploaded {
                    Button("删机", role: .destructive, action: onDelete)
                        .font(.caption)
                        .buttonStyle(.bordered)
                        .disabled(!isReady || isBusy)
                }
            }

            if case let .failed(msg) = item.uploadState {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch item.uploadState {
        case .notDownloaded:
            Text("待拉取").font(.caption).foregroundStyle(.secondary)
        case .pendingUpload:
            Text("待上传").font(.caption).foregroundStyle(.orange)
        case .uploading:
            Text("上传中…").font(.caption).foregroundStyle(.blue)
        case let .uploaded(ack):
            Label(ack.deduplicated ? "已入库(去重)" : "已入库", systemImage: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
        case .failed:
            Label("上传失败", systemImage: "xmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.red)
        }
    }

    private func formatDuration(_ sec: Double) -> String {
        let total = Int(sec.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }
}

// MARK: - Large File Transfer Confirmation Sheet

struct LargeTransferSheet: View {
    let advice: LargeTransferAdvice
    let hotspotMode: HotspotCapability.Mode
    let wifiBlockReason: WifiTransferGuard.BlockReason?
    let onUseWifi: () -> Void
    let onUseBLE: () -> Void
    let onCancel: () -> Void

    private var hotspotHintText: String {
        switch hotspotMode {
        case .automaticJoin:
            return "Wi-Fi 快传将由系统弹窗一键自动连接录音豆临时热点，传完自动恢复原网络；若中途断开，已收分片会自动保留。"
        case .manualJoin:
            return "当前为免费 Apple ID 签名，Wi-Fi 快传需在「设置 → 无线局域网」临时连录音豆热点，传完自动切回；若中途断开，已收分片自动保留。"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("检测到较大待拉取录音")
                            .font(.title3.bold())
                        Text("建议使用 Wi-Fi 快传，可节省约 \(advice.formattedSavedETA)等待")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: onCancel) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }

                // 3-column summary metrics
                HStack(spacing: 0) {
                    summaryMetric(value: "\(advice.fileCount) 条", label: "待拉取录音")
                    Divider().frame(height: 28)
                    summaryMetric(value: advice.formattedDuration, label: "总时长")
                    Divider().frame(height: 28)
                    summaryMetric(value: advice.formattedSizeMB, label: "预计体积")
                }
                .padding(.vertical, 10)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))

                // 2-column centered comparison cards
                HStack(spacing: 10) {
                    VStack(spacing: 5) {
                        Label("蓝牙后台拉取", systemImage: "dot.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text(advice.formattedBluetoothETA)
                            .font(.title3.bold().monospacedDigit())
                        Text("~\(advice.bluetoothKBPerSecond) KB/s · 无需切网")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color(.separator), lineWidth: 1)
                    )

                    VStack(spacing: 5) {
                        HStack(spacing: 5) {
                            Label("Wi-Fi 快传", systemImage: "wifi")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tint)
                            Text("推荐")
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor, in: Capsule())
                        }
                        Text(advice.formattedWifiETA)
                            .font(.title3.bold().monospacedDigit())
                        Text("~1.5 MB/s · 快约 \(advice.speedupFactor)×")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                    .background(
                        LinearGradient(
                            colors: [Color.accentColor.opacity(0.14), Color(.secondarySystemGroupedBackground)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        in: RoundedRectangle(cornerRadius: 12)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.accentColor, lineWidth: 1.5)
                    )
                }

                // Hotspot mode note
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                        .padding(.top, 1)
                    Text(hotspotHintText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))

                if let block = wifiBlockReason, block.isHardwareBlock {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .padding(.top, 1)
                        Text(block.detailMessage)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(block.isDanger ? .red : .orange)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (block.isDanger ? Color.red : Color.orange).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                }

                VStack(spacing: 8) {
                    Button(action: onUseWifi) {
                        Label("使用 Wi-Fi 快传（\(advice.formattedWifiETA)）", systemImage: "wifi")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(wifiBlockReason != nil)

                    Button(action: onUseBLE) {
                        Text("继续蓝牙后台拉取（\(advice.formattedBluetoothETA)）")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button("暂不拉取", action: onCancel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 2)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .background(Color(.systemGroupedBackground))
    }

    private func summaryMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.subheadline.bold().monospacedDigit())
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Manual Wi-Fi Sheet (Free Apple ID)

struct ManualWifiSheet: View {
    let prompt: ManualWifiPrompt
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                Image(systemName: "wifi")
                    .font(.system(size: 44))
                    .foregroundStyle(.blue)
                Text("请手动连接录音豆热点")
                    .font(.title3.bold())
                Text("因使用免费 Apple ID 签名无法自动切换系统 Wi-Fi，请前往「设置 → 无线局域网」连接以下热点，连上后切回本 App 会自动开始 WSS 高速拉取：")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("热点名称", value: prompt.ssid)
                    LabeledContent("热点密码", value: prompt.password)
                }
                .padding()
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 12) {
                    Button("复制密码") {
                        UIPasteboard.general.string = prompt.password
                    }
                    .buttonStyle(.borderedProminent)

                    Button("打开系统设置") {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)
                }

                ProgressView("正在等待接入 \(prompt.deviceIP) 网段…")
                    .font(.caption)
                    .padding(.top, 8)

                Spacer()
            }
            .padding()
            .navigationTitle("Wi-Fi 快传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
        }
    }
}

// MARK: - Settings Tab

struct SettingsTabView: View {
    @Bindable var engine: BeanSyncEngine
    @State private var tokenInput: String = ""
    @State private var healthResult: String?
    @State private var showImportBindingSheet = false
    @State private var importAccountId = ""
    @State private var importKeyHex = ""
    @State private var bindingAlert: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("heard 服务端（HTTP Ingest）") {
                    TextField("http://192.168.1.x:\(HeardEndpoint.defaultPort) 或 https://...", text: $engine.settings.serverBaseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    SecureField("HEARD_AUTH_TOKEN（存于 Keychain）", text: $tokenInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("保存 Token") {
                            do {
                                try engine.saveToken(tokenInput)
                                healthResult = "Token 已安全保存到 Keychain"
                            } catch {
                                healthResult = "保存失败：\(error.localizedDescription)"
                            }
                        }
                        Spacer()
                        Button("测试连接") {
                            Task {
                                switch await engine.testServerConnection() {
                                case let .success(msg): healthResult = msg
                                case let .failure(err): healthResult = err.localizedDescription
                                }
                            }
                        }
                    }

                    if let healthResult {
                        Text(healthResult)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("同步与安全策略") {
                    Toggle("放回充电盒时自动蓝牙拉取", isOn: $engine.settings.autoSyncOnCharge)
                    Toggle("大文件优先提醒 Wi-Fi 快传（≥15 MB）", isOn: $engine.settings.promptWifiForLargeFiles)
                    Toggle("本地全解码校验后自动上传 heard", isOn: $engine.settings.autoUploadAfterPull)
                    Toggle("收到 heard ACK 后自动删机（慎开）", isOn: $engine.settings.autoDeleteAfterUpload)
                    LabeledContent("Wi-Fi 快传模式") {
                        Text(engine.hotspotMode == .automaticJoin ? "自动切热点" : "手动切热点")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    if engine.hasBindingCredentials {
                        LabeledContent("已保存密钥", value: engine.bindingAccountPreview ?? "已配置")
                        Button("清除绑定凭证", role: .destructive) {
                            engine.clearBindingCredentials()
                        }
                    } else {
                        Text("未配置（国行 4.92 固件免认证，无需填写）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("导入 accountId + bindingKeyHex") {
                        showImportBindingSheet = true
                    }

                    Button(engine.isBindingInProgress ? "等待按充电盒按键确认…" : "绑定当前未绑定海外设备 (0B/87)") {
                        Task {
                            do {
                                try await engine.bindConnectedOverseasDevice()
                                bindingAlert = "绑定并认证成功！"
                            } catch {
                                bindingAlert = "绑定失败：\(error.localizedDescription)"
                            }
                        }
                    }
                    .disabled(!engine.isReady || engine.isBindingInProgress)
                } header: {
                    Text("海外固件 03.56+ / 03.68 绑定认证（预留）")
                } footer: {
                    Text("仅海外 03.56+/03.68 强制绑定固件需要；国行 4.92 绝不要升级固件，也无需执行绑定。")
                }

                Section("设备维护") {
                    Button("忘记已配对的录音豆", role: .destructive) {
                        engine.forgetDevice()
                    }
                }
            }
            .navigationTitle("设置")
            .onAppear {
                tokenInput = engine.loadToken()
                engine.refreshBindingCredentialsStatus()
            }
            .sheet(isPresented: $showImportBindingSheet) {
                NavigationStack {
                    Form {
                        Section("从 openbean / btsnoop 导入凭证") {
                            TextField("accountId（40 字符）", text: $importAccountId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            TextField("bindingKeyHex（64 位十六进制）", text: $importKeyHex)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    .navigationTitle("导入海外绑定密钥")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") { showImportBindingSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                do {
                                    try engine.importBindingCredentials(accountId: importAccountId, bindingKeyHex: importKeyHex)
                                    showImportBindingSheet = false
                                    importAccountId = ""
                                    importKeyHex = ""
                                } catch {
                                    bindingAlert = error.localizedDescription
                                }
                            }
                        }
                    }
                }
            }
            .alert("绑定认证", isPresented: Binding(get: { bindingAlert != nil }, set: { if !$0 { bindingAlert = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(bindingAlert ?? "")
            }
        }
    }
}

// MARK: - Log Tab

struct LogTabView: View {
    @Bindable var engine: BeanSyncEngine

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(engine.logLines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.caption2.monospaced())
                            .textSelection(.enabled)
                    }
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .navigationTitle("运行日志")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button("复制") {
                        UIPasteboard.general.string = engine.logLines.joined(separator: "\n")
                    }
                    Button("清空", role: .destructive) {
                        engine.clearLogs()
                    }
                }
            }
            .onAppear { engine.refreshLogs() }
        }
    }
}
