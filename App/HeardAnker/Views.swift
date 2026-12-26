// SPDX-License-Identifier: Apache-2.0

import HeardSyncKit
import OpenBeanKit
import SwiftUI
import UIKit

// MARK: - iOS 27 Adaptive Semantic Theme & Reusable Components

enum Theme {
    private static func adaptive(
        light: (CGFloat, CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(uiColor: UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: c.3)
        })
    }

    private static func hex(_ rgb: UInt32, alpha: CGFloat = 1.0) -> (CGFloat, CGFloat, CGFloat, CGFloat) {
        (
            CGFloat((rgb >> 16) & 0xFF) / 255.0,
            CGFloat((rgb >> 8) & 0xFF) / 255.0,
            CGFloat(rgb & 0xFF) / 255.0,
            alpha
        )
    }

    static let bg = adaptive(light: hex(0xF3F5F8), dark: hex(0x0C0E12))
    static let surface = adaptive(light: hex(0xFFFFFF), dark: hex(0x171A21))
    static let surfaceSubtle = adaptive(light: hex(0xF6F8FB), dark: hex(0x1E222B))
    static let fill = adaptive(light: hex(0x0F172A, alpha: 0.06), dark: hex(0xFFFFFF, alpha: 0.08))
    static let fillStrong = adaptive(light: hex(0x0F172A, alpha: 0.10), dark: hex(0xFFFFFF, alpha: 0.14))
    static let separator = adaptive(light: hex(0x0F172A, alpha: 0.08), dark: hex(0xFFFFFF, alpha: 0.09))

    static let textPrimary = adaptive(light: hex(0x111827), dark: hex(0xF3F5F8))
    static let textSecondary = adaptive(light: hex(0x4B5563), dark: hex(0xA1A9B8))
    static let textMuted = adaptive(light: hex(0x6B7280), dark: hex(0x8B94A5))

    static let accent = adaptive(light: hex(0x1D6FE8), dark: hex(0x529DFF))
    static let accentSoft = adaptive(light: hex(0x1D6FE8, alpha: 0.11), dark: hex(0x529DFF, alpha: 0.16))
    static let accentBorder = adaptive(light: hex(0x1D6FE8, alpha: 0.34), dark: hex(0x529DFF, alpha: 0.42))

    static let wifi = adaptive(light: hex(0x0F766E), dark: hex(0x2DD4BF))
    static let wifiSoft = adaptive(light: hex(0x0F766E, alpha: 0.11), dark: hex(0x2DD4BF, alpha: 0.14))
    static let wifiBorder = adaptive(light: hex(0x0F766E, alpha: 0.30), dark: hex(0x2DD4BF, alpha: 0.38))

    static let success = adaptive(light: hex(0x15803D), dark: hex(0x4ADE80))
    static let successSoft = adaptive(light: hex(0x15803D, alpha: 0.11), dark: hex(0x4ADE80, alpha: 0.14))

    static let warning = adaptive(light: hex(0xB45309), dark: hex(0xFBBF24))
    static let warningSoft = adaptive(light: hex(0xB45309, alpha: 0.11), dark: hex(0xFBBF24, alpha: 0.14))

    static let danger = adaptive(light: hex(0xC81E1E), dark: hex(0xF87171))
    static let dangerSoft = adaptive(light: hex(0xC81E1E, alpha: 0.10), dark: hex(0xF87171, alpha: 0.15))
    static let dangerBorder = adaptive(light: hex(0xC81E1E, alpha: 0.30), dark: hex(0xF87171, alpha: 0.38))

    static let cardRadius: CGFloat = 20
    static let innerRadius: CGFloat = 12

    static func formatRemainingTime(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 {
            return "\(max(1, Int(clamped.rounded()))) 秒"
        }
        return LargeTransferAdvice.formatETA(clamped, includeApproxPrefix: false)
    }
}

enum StatusTone {
    case success
    case wifi
    case warning
    case danger
    case accent
    case muted

    var foreground: Color {
        switch self {
        case .success: return Theme.success
        case .wifi: return Theme.wifi
        case .warning: return Theme.warning
        case .danger: return Theme.danger
        case .accent: return Theme.accent
        case .muted: return Theme.textSecondary
        }
    }

    var background: Color {
        switch self {
        case .success: return Theme.successSoft
        case .wifi: return Theme.wifiSoft
        case .warning: return Theme.warningSoft
        case .danger: return Theme.dangerSoft
        case .accent: return Theme.accentSoft
        case .muted: return Theme.fill
        }
    }
}

struct StatusPill: View {
    let title: String
    var icon: String? = nil
    let tone: StatusTone
    var showSpinner: Bool = false
    var compact: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if showSpinner {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tone.foreground)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(title)
                .font((compact ? Font.caption2 : Font.caption).weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, compact ? 7 : 9)
        .padding(.vertical, compact ? 2 : 4)
        .background(tone.background, in: Capsule())
    }
}

struct DeviceCapsuleIcon: View {
    let symbolName: String
    let symbolColor: Color
    let ledColor: Color

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Theme.surfaceSubtle)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Theme.separator, lineWidth: 1)
                )
                .frame(width: 38, height: 38)
                .overlay {
                    Image(systemName: symbolName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(symbolColor)
                }

            Circle()
                .fill(ledColor)
                .frame(width: 8, height: 8)
                .overlay(
                    Circle()
                        .stroke(Theme.surfaceSubtle, lineWidth: 2)
                )
                .offset(x: -3, y: -3)
        }
        .accessibilityHidden(true)
    }
}

struct SlimProgressBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 6

    private var clamped: Double {
        min(1.0, max(0.0, fraction))
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Theme.fill)
                Capsule()
                    .fill(tint)
                    .frame(width: max(clamped > 0 ? height : 0, geo.size.width * clamped))
                    .animation(.easeOut(duration: 0.22), value: clamped)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct SurfaceCard<Content: View>: View {
    var borderColor: Color = Theme.separator
    var borderWidth: CGFloat = 0.5
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            )
            .shadow(color: Color.black.opacity(0.03), radius: 2, x: 0, y: 1)
    }
}

// MARK: - Root Tab View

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
        .tint(Theme.accent)
        .sheet(isPresented: SwiftUI.Binding(
            get: { engine.manualWifiPrompt != nil },
            set: { if !$0 { engine.dismissManualWifiPromptIfPresented() } }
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

    private var isVerifyingBanner: Bool {
        if case .verifying = engine.syncBanner { return true }
        return false
    }

    private var isWifiStageActive: Bool {
        if engine.isSyncingWifi || engine.isSwitchingToWifi { return true }
        switch engine.syncBanner {
        case .syncingWifi, .switchingToWifi: return true
        default: return false
        }
    }

    private var isActivelyTransferring: Bool {
        engine.isSyncingBLE || isWifiStageActive || engine.isUploading || isVerifyingBanner
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    deviceStatusCard

                    if case .idle = engine.syncBanner {} else {
                        bannerView
                    }

                    recordingSectionHeader
                        .padding(.top, 6)

                    if engine.recordings.isEmpty {
                        SurfaceCard {
                            ContentUnavailableView(
                                "暂无录音记录",
                                systemImage: "mic.slash",
                                description: Text("连接安克录音豆（D3200）后自动读取列表；国行 4.92 若无法直连，请在系统设置关闭飞书蓝牙权限。")
                            )
                            .padding(.vertical, 18)
                        }
                    } else {
                        SurfaceCard {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(engine.recordings.enumerated()), id: \.element.id) { index, item in
                                    RecordingRowView(
                                        item: item,
                                        liveDownload: engine.liveDownloadFraction(for: item),
                                        cachedFraction: engine.spoolProgressById[item.id],
                                        liveUploadFraction: engine.liveUploadFraction(for: item),
                                        isBatchDownloading: engine.isSyncingBLE || engine.isSyncingWifi,
                                        isBatchUploading: engine.isUploading,
                                        isReady: engine.isReady,
                                        isBusy: engine.isBusy || engine.isSwitchingToWifi,
                                        onUpload: { Task { await engine.uploadSingle(id: item.id) } },
                                        onDelete: { deleteCandidate = item }
                                    )
                                    if index + 1 < engine.recordings.count {
                                        Rectangle()
                                            .fill(Theme.separator)
                                            .frame(height: 1)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("Heard Anker")
            .refreshable {
                if engine.isReady, !engine.isBusy {
                    await engine.refreshDeviceList()
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if engine.isReady {
                        Button {
                            Task { await engine.refreshDeviceList() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(engine.isBusy || engine.isSwitchingToWifi)
                        .accessibilityLabel("刷新列表")
                    }
                }
            }
            .confirmationDialog(
                "确认从录音豆删除？",
                isPresented: SwiftUI.Binding(get: { deleteCandidate != nil }, set: { if !$0 { deleteCandidate = nil } }),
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
            .alert("提示", isPresented: SwiftUI.Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .sheet(
                isPresented: SwiftUI.Binding(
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
                    .presentationDetents([.fraction(0.76), .large])
                    .presentationDragIndicator(.visible)
                }
            }
        }
    }

    // MARK: Device Card

    private var deviceStatusCard: some View {
        SurfaceCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 10) {
                    DeviceCapsuleIcon(
                        symbolName: headerCapsuleSymbol,
                        symbolColor: headerCapsuleSymbolColor,
                        ledColor: headerLedColor
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.deviceName)
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .lineLimit(1)

                        deviceSpecsLine
                    }

                    Spacer(minLength: 4)

                    headerStatusPill
                }

                if !isWifiStageActive, case let .failed(reason) = engine.connectionState {
                    HStack(spacing: 5) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .accessibilityHidden(true)
                        Text(reason)
                    }
                    .font(.caption)
                    .foregroundStyle(Theme.danger)
                }

                if let auth = engine.authResult {
                    Text("海外 0B/8B 认证：\(String(describing: auth))")
                        .font(.caption2)
                        .foregroundStyle(auth == .ok ? Theme.success : Theme.warning)
                }

                if !isActivelyTransferring {
                    adaptiveActionArea
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder
    private var deviceSpecsLine: some View {
        if let info = engine.deviceInfo {
            HStack(spacing: 10) {
                if let bat = info.micBattery {
                    HStack(spacing: 4) {
                        Image(systemName: Self.batterySymbolName(for: bat))
                            .accessibilityHidden(true)
                        Text("\(String(bat))%\(info.micCharging ? " ⚡︎" : "")")
                    }
                    .foregroundStyle(bat <= 20 && !info.micCharging ? Theme.danger : Theme.textSecondary)
                }
                if !info.firmware.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                            .accessibilityHidden(true)
                        Text("FW \(info.firmware)")
                    }
                }
                if info.recording == true {
                    HStack(spacing: 4) {
                        Image(systemName: "record.circle")
                            .accessibilityHidden(true)
                        Text("录音中")
                    }
                    .foregroundStyle(Theme.danger)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(Theme.textSecondary)
        } else {
            Text(fallbackSubtitle)
                .font(.caption)
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
        }
    }

    private var fallbackSubtitle: String {
        if isWifiStageActive { return "WSS 局域网直连传输" }
        switch engine.connectionState {
        case .idle: return "安克录音豆离线同步"
        case .searching: return "正在扫描附近录音豆"
        case .connecting: return "正在协商 GATT 与加密会话"
        case .ready: return "蓝牙加密会话已就绪"
        case .failed: return "请确认蓝牙开启且未被其他应用占用"
        }
    }

    @ViewBuilder
    private var adaptiveActionArea: some View {
        if engine.isReady {
            let dlCount = engine.pendingDownloadCount
            let upCount = engine.pendingUploadCount
            if dlCount == 0 && upCount > 0 {
                VStack(alignment: .leading, spacing: 10) {
                    Button {
                        Task { await engine.uploadAllPending() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill")
                                .accessibilityHidden(true)
                            Text("上传全部 (\(String(upCount)) · \(RecordingItem.formatByteSize(engine.pendingUploadTotalBytes)))")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40)
                        .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.isBusy || engine.isSwitchingToWifi)

                    summaryStrip(
                        text: "设备录音已全部同步到手机本地",
                        trailing: "待拉取 0",
                        verified: false
                    )
                }
            } else if dlCount == 0 && upCount == 0 {
                summaryStrip(
                    text: "设备录音已全部同步且已入库",
                    trailing: "待拉取 0",
                    verified: true
                )
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            Task { await engine.requestBLESync(reason: "手动点击") }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .accessibilityHidden(true)
                                Text("蓝牙同步 (\(String(dlCount)))")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                (engine.deviceInfo?.recording == true ? Theme.accent.opacity(0.45) : Theme.accent),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.isBusy || engine.isSwitchingToWifi || engine.deviceInfo?.recording == true)

                        Button {
                            Task { await engine.startOrSwitchToWifiSync() }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "wifi")
                                    .accessibilityHidden(true)
                                Text("Wi-Fi 快传")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(engine.canStartOrSwitchToWifi ? Theme.wifi : Theme.textMuted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 40)
                            .background(
                                engine.canStartOrSwitchToWifi ? Theme.wifiSoft : Theme.fill,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!engine.canStartOrSwitchToWifi)
                    }

                    if let block = engine.wifiBlockReason, block.isHardwareBlock {
                        HStack(spacing: 5) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityHidden(true)
                            Text(block.shortMessage)
                        }
                        .font(.caption)
                        .foregroundStyle(block.isDanger ? Theme.danger : Theme.warning)
                    }

                    if upCount > 0 {
                        secondaryUploadCapsuleButton(count: upCount, fullWidth: true)
                    }
                }
            }
        } else {
            let upCount = engine.pendingUploadCount
            switch engine.connectionState {
            case .searching, .connecting:
                HStack(spacing: 8) {
                    Button {
                        engine.stopConnecting()
                    } label: {
                        Text("停止连接")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 16)
                            .frame(height: 40)
                            .background(Theme.fill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if upCount > 0 {
                        secondaryUploadCapsuleButton(count: upCount, fullWidth: true)
                    }
                }
            case .failed:
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button {
                            engine.connectUserInitiated()
                        } label: {
                            Text("连接录音豆")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(Theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            engine.stopConnecting()
                        } label: {
                            Text("停止重试")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .frame(height: 40)
                                .background(Theme.fill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    if upCount > 0 {
                        secondaryUploadCapsuleButton(count: upCount, fullWidth: true)
                    }
                }
            case .idle, .ready:
                HStack(spacing: 8) {
                    Button {
                        engine.connectUserInitiated()
                    } label: {
                        Text("连接录音豆")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .frame(maxWidth: upCount == 0 ? .infinity : nil)
                            .frame(height: 40)
                            .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    if upCount > 0 {
                        secondaryUploadCapsuleButton(count: upCount, fullWidth: true)
                    }
                }
            }
        }
    }

    private func secondaryUploadCapsuleButton(count: Int, fullWidth: Bool) -> some View {
        Button {
            Task { await engine.uploadAllPending() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.up.circle")
                    .accessibilityHidden(true)
                Text("上传 (\(String(count)) · \(RecordingItem.formatByteSize(engine.pendingUploadTotalBytes)))")
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.subheadline.weight(.semibold).monospacedDigit())
            .foregroundStyle(Theme.textPrimary)
            .padding(.horizontal, 14)
            .frame(maxWidth: fullWidth ? .infinity : nil)
            .frame(height: 40)
            .background(Theme.fill, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(engine.isBusy || engine.isSwitchingToWifi)
    }

    private func summaryStrip(text: String, trailing: String, verified: Bool) -> some View {
        HStack(spacing: 8) {
            if verified {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(Theme.success)
                    .accessibilityHidden(true)
            }
            Text(text)
                .foregroundStyle(Theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 6)
            Text(trailing)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Theme.textMuted)
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
    }

    private var headerCapsuleSymbol: String {
        if isWifiStageActive { return "wifi" }
        if case .failed = engine.connectionState { return "mic.slash.fill" }
        return "mic.fill"
    }

    private var headerCapsuleSymbolColor: Color {
        if isWifiStageActive { return Theme.wifi }
        if case .failed = engine.connectionState { return Theme.danger }
        return Theme.textPrimary
    }

    private var headerLedColor: Color {
        if isWifiStageActive { return Theme.wifi }
        switch engine.connectionState {
        case .ready: return Theme.success
        case .searching, .connecting: return Theme.warning
        case .failed: return Theme.danger
        case .idle: return Theme.textMuted.opacity(0.45)
        }
    }

    @ViewBuilder
    private var headerStatusPill: some View {
        if isWifiStageActive {
            StatusPill(title: "Wi-Fi 快传中", tone: .wifi)
        } else {
            switch engine.connectionState {
            case .ready:
                StatusPill(title: "已连接", tone: .success)
            case .searching:
                StatusPill(title: "搜索中…", tone: .warning, showSpinner: true)
            case .connecting:
                StatusPill(title: "握手中…", tone: .warning, showSpinner: true)
            case .failed:
                StatusPill(title: "连接失败", tone: .danger)
            case .idle:
                StatusPill(title: "未连接", tone: .muted)
            }
        }
    }

    static func batterySymbolName(for percent: Int) -> String {
        switch percent {
        case ...12: return "battery.0"
        case 13...37: return "battery.25"
        case 38...62: return "battery.50"
        case 63...87: return "battery.75"
        default: return "battery.100"
        }
    }

    // MARK: Telemetry Card

    @ViewBuilder
    private var bannerView: some View {
        switch engine.syncBanner {
        case .idle:
            EmptyView()

        case let .syncingBLE(fileId, idx, total, receivedBytes, expectedBytes, fraction, kbps, remainingSeconds):
            SurfaceCard(borderColor: Theme.accentBorder, borderWidth: 1) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                            Text("BLE 拉取 \(String(idx + 1))/\(String(total))（#\(String(fileId))）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 4)
                        Text(String(format: "%.1f KB/s", kbps))
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(Theme.accent)
                    }

                    SlimProgressBar(fraction: fraction, tint: Theme.accent, height: 6)

                    HStack {
                        if expectedBytes > 0 {
                            Text(String(format: "已收 %.1f / %.1f MB", Double(receivedBytes) / 1_000_000.0, Double(expectedBytes) / 1_000_000.0))
                        } else {
                            Text(String(format: "已收 %.1f MB", Double(receivedBytes) / 1_000_000.0))
                        }
                        Spacer()
                        if let rem = remainingSeconds {
                            Text("约剩 \(Theme.formatRemainingTime(rem))")
                        }
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)

                    Rectangle()
                        .fill(Theme.separator)
                        .frame(height: 1)

                    HStack(spacing: 8) {
                        Button {
                            Task { await engine.startOrSwitchToWifiSync() }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "wifi")
                                    .accessibilityHidden(true)
                                Text("改用 Wi-Fi 快传")
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(
                                (engine.wifiBlockReason == nil && !engine.isSwitchingToWifi) ? Theme.wifi : Theme.textMuted
                            )
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(
                                (engine.wifiBlockReason == nil && !engine.isSwitchingToWifi) ? Theme.wifiSoft : Theme.fill,
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.wifiBlockReason != nil || engine.isSwitchingToWifi)

                        Button {
                            engine.stopBLESync()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "stop.fill")
                                    .font(.system(size: 10))
                                    .accessibilityHidden(true)
                                Text("停止")
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .padding(.horizontal, 14)
                            .frame(height: 32)
                            .background(Theme.fill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(engine.isSwitchingToWifi)
                    }

                    if let block = engine.wifiBlockReason, block.isHardwareBlock {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityHidden(true)
                            Text(block.shortMessage)
                        }
                        .font(.caption2)
                        .foregroundStyle(block.isDanger ? Theme.danger : Theme.warning)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

        case let .switchingToWifi(msg):
            SurfaceCard(borderColor: Theme.wifiBorder, borderWidth: 1) {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Theme.wifi)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(Theme.textPrimary)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

        case let .syncingWifi(progress):
            SurfaceCard(borderColor: Theme.wifiBorder, borderWidth: 1) {
                switch progress {
                case let .stage(msg):
                    HStack(spacing: 10) {
                        ProgressView()
                            .tint(Theme.wifi)
                        Text(msg)
                            .font(.subheadline)
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if engine.canCancelWifiTransfer {
                            Button {
                                engine.cancelWifiTransfer()
                            } label: {
                                Text("取消")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(Theme.fill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)

                case let .downloading(fileId, idx, total, receivedBytes, expectedBytes, fraction, kbps, remainingSeconds):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 8) {
                            HStack(spacing: 6) {
                                Image(systemName: "wifi")
                                    .foregroundStyle(Theme.wifi)
                                    .accessibilityHidden(true)
                                Text("Wi-Fi 拉取 \(String(idx + 1))/\(String(total))（#\(String(fileId))）")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            Spacer(minLength: 4)
                            Text(kbps >= 1 ? String(format: "%.0f KB/s", kbps) : "WSS 传输中")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(Theme.wifi)
                        }

                        SlimProgressBar(fraction: fraction, tint: Theme.wifi, height: 6)

                        HStack {
                            if expectedBytes > 0 {
                                Text(String(format: "已收 %.1f / %.1f MB", Double(receivedBytes) / 1_000_000.0, Double(expectedBytes) / 1_000_000.0))
                            } else {
                                Text(String(format: "已收 %.1f MB", Double(receivedBytes) / 1_000_000.0))
                            }
                            Spacer()
                            if let rem = remainingSeconds {
                                Text("约剩 \(Theme.formatRemainingTime(rem))")
                            }
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)

                        Rectangle()
                            .fill(Theme.separator)
                            .frame(height: 1)

                        HStack(spacing: 8) {
                            HStack(spacing: 5) {
                                Image(systemName: "shield.checkered")
                                    .accessibilityHidden(true)
                                Text("落盘校验将在后台线程执行，不卡顿")
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)

                            Spacer(minLength: 4)

                            Button {
                                engine.cancelWifiTransfer()
                            } label: {
                                Text("取消")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Theme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .frame(height: 30)
                                    .background(Theme.fill, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                }
            }

        case let .verifying(fileId):
            SurfaceCard(borderColor: Theme.accentBorder, borderWidth: 1) {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在后台全解码校验（#\(String(fileId))）…")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("Ogg 封装、Opus 时长核对与 SHA-256 均在后台运行")
                            .font(.caption)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

        case let .uploading(fileId, done, total, fileSizeBytes, fraction, hostDisplay):
            SurfaceCard(borderColor: Theme.accentBorder, borderWidth: 1) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.up.circle.fill")
                                .foregroundStyle(Theme.accent)
                                .accessibilityHidden(true)
                            Text("上传 heard \(String(done))/\(String(total))（#\(String(fileId))）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Theme.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 4)
                        if let bytes = fileSizeBytes, bytes > 0 {
                            Text(RecordingItem.formatByteSize(bytes))
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(Theme.accent)
                        }
                    }

                    SlimProgressBar(fraction: fraction, tint: Theme.accent, height: 6)

                    HStack {
                        Text(hostDisplay.isEmpty ? "流式上传中" : "流式上传中 · \(hostDisplay)")
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 8)
                        Text("\(String(Int((min(1.0, max(0.0, fraction)) * 100).rounded())))%")
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.textSecondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }

        case let .error(msg):
            SurfaceCard(borderColor: Theme.dangerBorder, borderWidth: 1) {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.danger)
                        .accessibilityHidden(true)
                    Text(msg)
                        .font(.subheadline)
                        .foregroundStyle(Theme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        engine.clearSyncError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .tint(.secondary)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("关闭错误提示")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
        }
    }

    // MARK: Section Header

    private var recordingSectionHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("录音列表（\(String(engine.recordings.count))）")
                .font(.footnote.weight(.medium))
                .foregroundStyle(Theme.textSecondary)
            Spacer()
            if !engine.recordings.isEmpty {
                Text(sectionMetaText)
                    .font(.caption.monospaced())
                    .foregroundStyle(Theme.textMuted)
            }
        }
        .padding(.horizontal, 4)
    }

    private var sectionMetaText: String {
        if (engine.isSyncingBLE || engine.isSyncingWifi), engine.pendingDownloadCount > 0 {
            return "待拉取 \(String(engine.pendingDownloadCount)) · \(RecordingItem.formatByteSize(engine.pendingDownloadTotalBytes))"
        }
        if case let .uploading(_, done, total, _, _, _) = engine.syncBanner {
            return "已完成 \(String(max(0, done - 1)))/\(String(total))"
        }
        return "共 \(RecordingItem.formatByteSize(engine.totalRecordingsBytes))"
    }
}

// MARK: - Recording Row

struct RecordingRowView: View {
    let item: RecordingItem
    let liveDownload: (fraction: Double, isWifi: Bool)?
    let cachedFraction: Double?
    let liveUploadFraction: Double?
    let isBatchDownloading: Bool
    let isBatchUploading: Bool
    let isReady: Bool
    let isBusy: Bool
    let onUpload: () -> Void
    let onDelete: () -> Void

    private static let dateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "MM-dd HH:mm"
        return df
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(Self.dateFormatter.string(from: item.startDate))
                        .font(.system(size: 15, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Theme.textPrimary)
                    Text(formatDuration(item.durationSeconds))
                        .font(.system(size: 13, weight: .medium).monospacedDigit())
                        .foregroundStyle(Theme.textSecondary)
                }

                if !item.marks.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .accessibilityHidden(true)
                        Text(String(item.marks.count))
                            .font(.caption2.weight(.semibold).monospacedDigit())
                    }
                    .foregroundStyle(Theme.warning)
                }

                Spacer(minLength: 4)
                statusBadge
            }

            HStack(alignment: .center, spacing: 8) {
                HStack(spacing: 6) {
                    Text(item.formattedSize)
                        .foregroundStyle(Theme.textSecondary)
                    metaDot
                    Text("#\(String(item.id))")
                    metaDot
                    Text(item.onRecorder ? "设备上" : "已从设备清理")
                }
                .font(.caption.monospaced())
                .foregroundStyle(Theme.textMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

                Spacer(minLength: 4)

                if item.downloaded && !item.uploadState.isUploaded && !isBatchUploading {
                    Button(action: onUpload) {
                        Text("上传")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isBusy ? Theme.textMuted : Theme.textPrimary)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background(Theme.fill, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }

                if item.onRecorder && item.downloaded && item.uploadState.isUploaded {
                    Button(action: onDelete) {
                        Text("删机")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle((!isReady || isBusy) ? Theme.textMuted : Theme.danger)
                            .padding(.horizontal, 12)
                            .frame(height: 28)
                            .background((!isReady || isBusy) ? Theme.fill : Theme.dangerSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isReady || isBusy)
                }
            }

            if let bar = activeProgressBar {
                SlimProgressBar(fraction: bar.fraction, tint: bar.tint, height: 4)
                    .padding(.top, 2)
            }

            if case let .failed(msg) = item.uploadState {
                Text(msg)
                    .font(.caption2)
                    .foregroundStyle(Theme.danger)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var metaDot: some View {
        Circle()
            .fill(Theme.textMuted.opacity(0.6))
            .frame(width: 3, height: 3)
            .accessibilityHidden(true)
    }

    private var activeProgressBar: (fraction: Double, tint: Color)? {
        if !item.downloaded {
            if let dl = liveDownload {
                return (max(0.01, dl.fraction), dl.isWifi ? Theme.wifi : Theme.accent)
            }
            if let cached = cachedFraction, cached > 0 {
                return (min(0.99, max(0.01, cached)), Theme.accent.opacity(0.75))
            }
            return nil
        }
        if case .uploading = item.uploadState {
            return (max(0.02, liveUploadFraction ?? 0), Theme.accent)
        }
        return nil
    }

    @ViewBuilder
    private var statusBadge: some View {
        if !item.downloaded {
            if let dl = liveDownload {
                let pct = max(0, min(99, Int((dl.fraction * 100).rounded())))
                StatusPill(
                    title: "拉取中 \(String(pct))%",
                    tone: dl.isWifi ? .wifi : .accent
                )
            } else if let frac = cachedFraction, frac > 0 {
                let pct = max(1, min(99, Int((frac * 100).rounded())))
                StatusPill(
                    title: "已缓存 \(String(pct))%",
                    icon: "arrow.down.circle",
                    tone: .accent
                )
            } else if isBatchDownloading {
                StatusPill(title: "排队待拉取", tone: .muted)
            } else {
                StatusPill(title: "待拉取", tone: .muted)
            }
        } else {
            switch item.uploadState {
            case .notDownloaded:
                StatusPill(title: "待拉取", tone: .muted)
            case .pendingUpload:
                if isBatchUploading {
                    StatusPill(title: "排队上传", tone: .muted)
                } else {
                    StatusPill(title: "待上传", tone: .warning)
                }
            case .uploading:
                if let frac = liveUploadFraction {
                    let pct = max(0, min(100, Int((frac * 100).rounded())))
                    StatusPill(title: "上传中 \(String(pct))%", tone: .accent)
                } else {
                    StatusPill(title: "上传中…", tone: .accent)
                }
            case let .uploaded(ack):
                StatusPill(
                    title: ack.deduplicated ? "已入库(去重)" : "已入库",
                    icon: "checkmark.circle.fill",
                    tone: .success
                )
            case .failed:
                StatusPill(
                    title: "上传失败",
                    icon: "xmark.circle.fill",
                    tone: .danger
                )
            }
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
            return "免费 Apple ID 签名需手动在「设置 → 无线局域网」临时连录音豆热点，传完自动切回；若中途断开，已收分片自动保留。"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("检测到较大待拉取录音")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(Theme.textPrimary)
                        Text("建议使用 Wi-Fi 快传，可节省约 \(advice.formattedSavedETA)等待")
                            .font(.footnote)
                            .foregroundStyle(Theme.textSecondary)
                    }
                    Spacer()
                    Button(action: onCancel) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(Theme.textSecondary)
                            .frame(width: 30, height: 30)
                            .background(Theme.fill, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭")
                }

                // 3-column summary metrics
                HStack(spacing: 0) {
                    summaryMetric(value: "\(String(advice.fileCount)) 条", label: "待拉取录音")
                    Rectangle().fill(Theme.separator).frame(width: 1, height: 30)
                    summaryMetric(value: advice.formattedDuration, label: "总时长")
                    Rectangle().fill(Theme.separator).frame(width: 1, height: 30)
                    summaryMetric(value: advice.formattedSizeMB, label: "预计体积")
                }
                .padding(.vertical, 12)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.separator, lineWidth: 0.5)
                )

                // 2-column comparison cards
                HStack(spacing: 10) {
                    VStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .accessibilityHidden(true)
                            Text("蓝牙后台拉取")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.textSecondary)

                        Text(advice.formattedBluetoothETA)
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)

                        Text("~\(String(advice.bluetoothKBPerSecond)) KB/s · 无需切网")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 8)
                    .background(Theme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.separator, lineWidth: 1)
                    )

                    VStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Image(systemName: "wifi")
                                .accessibilityHidden(true)
                            Text("Wi-Fi 快传")
                            Text("推荐")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Theme.accent, in: Capsule())
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Theme.accent)

                        Text(advice.formattedWifiETA)
                            .font(.system(size: 20, weight: .bold).monospacedDigit())
                            .foregroundStyle(Theme.textPrimary)

                        Text("~930 KB/s · 快约 \(String(advice.speedupFactor))×")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .padding(.horizontal, 8)
                    .background(
                        LinearGradient(
                            colors: [Theme.accentSoft, Theme.surface],
                            startPoint: .top,
                            endPoint: .center
                        ),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(Theme.accent, lineWidth: 1.5)
                    )
                }

                // Hotspot mode note
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "wifi")
                        .font(.footnote)
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    Text(hotspotHintText)
                        .font(.caption)
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))

                if let block = wifiBlockReason, block.isHardwareBlock {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        Text(block.detailMessage)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(block.isDanger ? Theme.danger : Theme.warning)
                    .padding(11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (block.isDanger ? Theme.dangerSoft : Theme.warningSoft),
                        in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                    )
                }

                VStack(spacing: 8) {
                    Button(action: onUseWifi) {
                        HStack(spacing: 6) {
                            Image(systemName: "wifi")
                                .accessibilityHidden(true)
                            Text("使用 Wi-Fi 快传（\(advice.formattedWifiETA)）")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(
                            wifiBlockReason == nil ? Theme.accent : Theme.accent.opacity(0.4),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(wifiBlockReason != nil)

                    Button(action: onUseBLE) {
                        Text("继续蓝牙后台拉取（\(advice.formattedBluetoothETA)）")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.textPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .background(Theme.fill, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button("暂不拉取", action: onCancel)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Theme.textSecondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 16)
        }
        .background(Theme.bg.ignoresSafeArea())
    }

    private func summaryMetric(value: String, label: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .foregroundStyle(Theme.textPrimary)
            Text(label)
                .font(.caption2)
                .foregroundStyle(Theme.textMuted)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Manual Wi-Fi 1-2-3 Guided Sheet (Free Apple ID)

struct ManualWifiSheet: View {
    private enum CopiedField: Equatable {
        case ssid
        case password
    }

    let prompt: ManualWifiPrompt
    let onCancel: () -> Void

    @State private var appearedAt = Date()
    @State private var hasCopiedPassword = false
    @State private var copiedField: CopiedField?
    @State private var copyResetTask: Task<Void, Never>?

    private func copyValue(_ value: String, field: CopiedField) {
        UIPasteboard.general.string = value
        if field == .password {
            hasCopiedPassword = true
        }
        copyResetTask?.cancel()
        copiedField = field
        copyResetTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            copiedField = nil
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Teal hero banner
                    HStack(alignment: .center, spacing: 12) {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Theme.surface)
                            .frame(width: 44, height: 44)
                            .overlay {
                                Image(systemName: "wifi")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(Theme.wifi)
                            }
                            .accessibilityHidden(true)

                        VStack(alignment: .leading, spacing: 2) {
                            Text("3 步手动接入录音豆热点")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(Theme.textPrimary)
                            Text("免费 Apple ID 无法自动切网，连上切回后将自动开始高速传输")
                                .font(.caption)
                                .foregroundStyle(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.wifiSoft, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))

                    // 1-2-3 Guided Steps Card
                    SurfaceCard {
                        VStack(alignment: .leading, spacing: 0) {
                            // Step 1
                            HStack(alignment: .top, spacing: 12) {
                                stepBadge(number: "1", done: hasCopiedPassword)

                                VStack(alignment: .leading, spacing: 10) {
                                    Text("复制热点密码")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)

                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("热点密码")
                                                .font(.caption2)
                                                .foregroundStyle(Theme.textMuted)
                                            Text(prompt.password)
                                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(Theme.textPrimary)
                                                .textSelection(.enabled)
                                        }
                                        Spacer(minLength: 4)
                                        Button {
                                            copyValue(prompt.password, field: .password)
                                        } label: {
                                            HStack(spacing: 4) {
                                                if copiedField == .password {
                                                    Image(systemName: "checkmark")
                                                        .font(.system(size: 11, weight: .bold))
                                                    Text("已复制")
                                                } else {
                                                    Text("复制密码")
                                                }
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 12)
                                            .frame(height: 30)
                                            .background(
                                                copiedField == .password ? Theme.success : Theme.accent,
                                                in: Capsule()
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                                            .strokeBorder(Theme.separator, lineWidth: 1)
                                    )
                                }
                            }
                            .padding(.vertical, 14)

                            Rectangle().fill(Theme.separator).frame(height: 1)

                            // Step 2
                            HStack(alignment: .top, spacing: 12) {
                                stepBadge(number: "2", done: false)

                                VStack(alignment: .leading, spacing: 10) {
                                    Text("在系统「无线局域网」连接以下热点")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)

                                    HStack(spacing: 8) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("热点名称（SSID）")
                                                .font(.caption2)
                                                .foregroundStyle(Theme.textMuted)
                                            Text(prompt.ssid)
                                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                                .foregroundStyle(Theme.textPrimary)
                                                .textSelection(.enabled)
                                        }
                                        Spacer(minLength: 4)
                                        Button {
                                            copyValue(prompt.ssid, field: .ssid)
                                        } label: {
                                            Text(copiedField == .ssid ? "✓ 已复制" : "复制名称")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(copiedField == .ssid ? Theme.success : Theme.textPrimary)
                                                .padding(.horizontal, 12)
                                                .frame(height: 30)
                                                .background(
                                                    copiedField == .ssid ? Theme.successSoft : Theme.fill,
                                                    in: Capsule()
                                                )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 10)
                                    .background(Theme.surfaceSubtle, in: RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.innerRadius, style: .continuous)
                                            .strokeBorder(Theme.separator, lineWidth: 1)
                                    )
                                }
                            }
                            .padding(.vertical, 14)

                            Rectangle().fill(Theme.separator).frame(height: 1)

                            // Step 3
                            HStack(alignment: .top, spacing: 12) {
                                stepBadge(number: "3", done: false)

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("切回 Heard Anker 自动开始拉取")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text("传输完成后录音豆会自动关闭热点，手机恢复原网络后自动继续上传 heard。")
                                        .font(.footnote)
                                        .foregroundStyle(Theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.vertical, 14)
                        }
                        .padding(.horizontal, 16)
                    }

                    // Live waiting status card
                    SurfaceCard {
                        TimelineView(.periodic(from: .now, by: 1.0)) { context in
                            let elapsed = max(0, Int(context.date.timeIntervalSince(appearedAt)))
                            let remaining = max(0, Int(AdaptiveHotspotJoiner.manualJoinTimeout) - elapsed)
                            let remMin = remaining / 60
                            let remSec = remaining % 60
                            HStack(spacing: 12) {
                                Circle()
                                    .fill(Theme.wifi)
                                    .frame(width: 10, height: 10)
                                    .accessibilityHidden(true)

                                VStack(alignment: .leading, spacing: 2) {
                                    Text("正在等待接入录音豆网段…")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(Theme.textPrimary)
                                    Text(String(format: "目标 %@:443 · 剩余 %d:%02d", prompt.deviceIP, remMin, remSec))
                                        .font(.caption.monospaced())
                                        .foregroundStyle(Theme.textMuted)
                                }

                                Spacer(minLength: 4)

                                StatusPill(title: "已就绪", tone: .wifi)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 16)
            }
            .background(Theme.bg.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "gear")
                                .accessibilityHidden(true)
                            Text("前往「设置」切换无线局域网")
                        }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                        .background(Theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Text("进入设置后返回上一级，点「无线局域网」选择 \(prompt.ssid)")
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                        .multilineTextAlignment(.center)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
                .background(.ultraThinMaterial)
            }
            .navigationTitle("Wi-Fi 快传")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消", action: onCancel)
                }
            }
            .onAppear {
                appearedAt = Date()
            }
            .onDisappear {
                copyResetTask?.cancel()
                copiedField = nil
            }
        }
    }

    private func stepBadge(number: String, done: Bool) -> some View {
        ZStack {
            Circle()
                .fill(done ? Theme.successSoft : Theme.accentSoft)
                .frame(width: 24, height: 24)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Theme.success)
            } else {
                Text(number)
                    .font(.system(size: 12, weight: .bold, design: .monospaced))
                    .foregroundStyle(Theme.accent)
            }
        }
        .padding(.top, 1)
        .accessibilityHidden(true)
    }
}

// MARK: - Settings Tab

struct SettingsTabView: View {
    private enum FocusedField: Hashable {
        case serverBaseURL
        case token
    }

    private enum ImportFocusedField: Hashable {
        case accountId
        case bindingKeyHex
    }

    private enum HealthFeedbackTone {
        case success
        case neutral
        case failure
    }

    @Bindable var engine: BeanSyncEngine
    @State private var tokenInput: String = ""
    @State private var didLoadToken = false
    @State private var showPlainToken = false
    @State private var healthResult: String?
    @State private var healthTone: HealthFeedbackTone = .neutral
    @State private var showOverseasSection = false
    @State private var didSyncOverseasExpansion = false
    @State private var showImportBindingSheet = false
    @State private var showForgetDeviceConfirm = false
    @State private var showAutoDeleteConfirm = false
    @State private var importAccountId = ""
    @State private var importKeyHex = ""
    @State private var importBindingError: String?
    @State private var bindingAlert: String?
    @FocusState private var focusedField: FocusedField?
    @FocusState private var importFocusedField: ImportFocusedField?

    private func dismissKeyboard() {
        focusedField = nil
        importFocusedField = nil
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private var autoDeleteBinding: SwiftUI.Binding<Bool> {
        SwiftUI.Binding(
            get: { engine.settings.autoDeleteAfterUpload },
            set: { newValue in
                if newValue {
                    if !engine.settings.autoDeleteAfterUpload {
                        showAutoDeleteConfirm = true
                    }
                } else {
                    engine.settings.autoDeleteAfterUpload = false
                }
            }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Section 1: heard Server
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("heard 服务端")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(Theme.textSecondary)
                            Spacer()
                            Text("HTTP Ingest")
                                .font(.caption.monospaced())
                                .foregroundStyle(Theme.textMuted)
                        }
                        .padding(.horizontal, 4)

                        SurfaceCard {
                            VStack(alignment: .leading, spacing: 0) {
                                // Server URL field
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "server.rack")
                                            .font(.caption)
                                            .accessibilityHidden(true)
                                        Text("服务端地址")
                                            .font(.caption.weight(.medium))
                                    }
                                    .foregroundStyle(Theme.textSecondary)

                                    TextField("http://192.168.1.x:\(String(HeardEndpoint.defaultPort)) 或 https://...", text: $engine.settings.serverBaseURL)
                                        .font(.system(size: 15))
                                        .keyboardType(.URL)
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .submitLabel(.done)
                                        .focused($focusedField, equals: .serverBaseURL)
                                        .onSubmit { focusedField = nil }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                                Rectangle().fill(Theme.separator).frame(height: 1)

                                // Bearer Token field
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "key.fill")
                                            .font(.caption)
                                            .accessibilityHidden(true)
                                        Text("Bearer Token")
                                            .font(.caption.weight(.medium))
                                        Spacer()
                                        if engine.hasSavedToken {
                                            StatusPill(
                                                title: "已存 Keychain",
                                                icon: "checkmark.circle.fill",
                                                tone: .success,
                                                compact: true
                                            )
                                        } else {
                                            StatusPill(
                                                title: "未配置",
                                                tone: .muted,
                                                compact: true
                                            )
                                        }
                                    }
                                    .foregroundStyle(Theme.textSecondary)

                                    HStack(spacing: 8) {
                                        Group {
                                            if showPlainToken {
                                                TextField("输入 HEARD_AUTH_TOKEN", text: $tokenInput)
                                            } else {
                                                SecureField("输入 HEARD_AUTH_TOKEN", text: $tokenInput)
                                            }
                                        }
                                        .font(.system(size: 15))
                                        .textInputAutocapitalization(.never)
                                        .autocorrectionDisabled()
                                        .submitLabel(.done)
                                        .focused($focusedField, equals: .token)
                                        .onSubmit { focusedField = nil }

                                        Button {
                                            showPlainToken.toggle()
                                        } label: {
                                            Image(systemName: showPlainToken ? "eye.slash" : "eye")
                                                .foregroundStyle(Theme.textSecondary)
                                                .frame(width: 28, height: 28)
                                                .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel(showPlainToken ? "隐藏 Token" : "显示 Token")
                                    }
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 11)

                                Rectangle().fill(Theme.separator).frame(height: 1)

                                // Action pair
                                HStack {
                                    Button {
                                        dismissKeyboard()
                                        do {
                                            let outcome = try engine.saveToken(tokenInput)
                                            tokenInput = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
                                            healthResult = outcome.uiFeedbackMessage
                                            healthTone = outcome == .saved ? .success : .neutral
                                        } catch {
                                            healthResult = "保存失败：\(error.localizedDescription)"
                                            healthTone = .failure
                                        }
                                    } label: {
                                        Text("保存 Token")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.accent)
                                            .padding(.vertical, 4)
                                    }
                                    .buttonStyle(.borderless)

                                    Spacer()

                                    Button {
                                        dismissKeyboard()
                                        Task {
                                            switch await engine.testServerConnection() {
                                            case let .success(msg):
                                                healthResult = msg
                                                healthTone = .success
                                            case let .failure(err):
                                                healthResult = err.localizedDescription
                                                healthTone = .failure
                                            }
                                        }
                                    } label: {
                                        Text("测试连接")
                                            .font(.system(size: 15, weight: .medium))
                                            .foregroundStyle(Theme.accent)
                                            .padding(.vertical, 4)
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)

                                if let healthResult {
                                    Rectangle().fill(Theme.separator).frame(height: 1)
                                    HStack(spacing: 6) {
                                        Image(systemName: healthResultIcon)
                                            .accessibilityHidden(true)
                                        Text(healthResult)
                                            .fixedSize(horizontal: false, vertical: true)
                                        Spacer(minLength: 0)
                                    }
                                    .font(.caption)
                                    .foregroundStyle(healthResultColor)
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 9)
                                    .background(Theme.surfaceSubtle)
                                }
                            }
                        }
                    }

                    // Section 2: Sync & Safety Strategy
                    VStack(alignment: .leading, spacing: 6) {
                        Text("同步与安全策略")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 4)

                        SurfaceCard {
                            VStack(alignment: .leading, spacing: 0) {
                                settingToggleRow(
                                    title: "入盒自动蓝牙拉取",
                                    subtitle: nil,
                                    isOn: $engine.settings.autoSyncOnCharge
                                )
                                Rectangle().fill(Theme.separator).frame(height: 1)

                                settingToggleRow(
                                    title: "大文件提醒 Wi-Fi 快传",
                                    subtitle: "待拉取 ≥ 15 MB 时弹窗对比耗时",
                                    isOn: $engine.settings.promptWifiForLargeFiles
                                )
                                Rectangle().fill(Theme.separator).frame(height: 1)

                                settingToggleRow(
                                    title: "校验后自动上传 heard",
                                    subtitle: nil,
                                    isOn: $engine.settings.autoUploadAfterPull
                                )
                                Rectangle().fill(Theme.separator).frame(height: 1)

                                settingToggleRow(
                                    title: "入库确认后自动删机",
                                    subtitle: "高危 · 开启前需二次确认",
                                    isOn: autoDeleteBinding
                                )
                                Rectangle().fill(Theme.separator).frame(height: 1)

                                HStack(spacing: 12) {
                                    Text("Wi-Fi 快传模式")
                                        .font(.system(size: 15))
                                        .foregroundStyle(Theme.textPrimary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(engine.hotspotMode == .automaticJoin ? "自动切热点" : "手动切热点")
                                        .font(.system(size: 14))
                                        .foregroundStyle(Theme.textSecondary)
                                        .lineLimit(1)
                                }
                                .padding(.horizontal, 16)
                                .frame(minHeight: 46)
                            }
                        }

                        Text("保持 App 在后台勿上滑强杀，即可在放回充电盒时自动同步；国行 4.92 只需关闭飞书蓝牙权限即可直连。")
                            .font(.caption2)
                            .foregroundStyle(Theme.textMuted)
                            .padding(.horizontal, 6)
                    }

                    // Section 3: Advanced & Maintenance
                    VStack(alignment: .leading, spacing: 10) {
                        Text("高级与维护")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(Theme.textSecondary)
                            .padding(.horizontal, 4)

                        SurfaceCard {
                            VStack(alignment: .leading, spacing: 0) {
                                Button {
                                    dismissKeyboard()
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        showOverseasSection.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text("海外固件 03.56+ 绑定认证")
                                                .font(.system(size: 15))
                                                .foregroundStyle(Theme.textPrimary)
                                                .lineLimit(1)
                                            Text(engine.hasBindingCredentials
                                                 ? "已配置凭证（\(engine.bindingAccountPreview ?? "已保存")）"
                                                 : "国行 4.92 免认证 · 默认折叠")
                                                .font(.caption)
                                                .foregroundStyle(engine.hasBindingCredentials ? Theme.success : Theme.textMuted)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.down")
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundStyle(Theme.textMuted)
                                            .rotationEffect(.degrees(showOverseasSection ? 180 : 0))
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 11)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityValue(showOverseasSection ? "已展开" : "已折叠")

                                if showOverseasSection {
                                    Rectangle().fill(Theme.separator).frame(height: 1)

                                    VStack(alignment: .leading, spacing: 10) {
                                        Text("仅海外 03.56+/03.68 强制绑定固件需要；国行 4.92 绝不要升级固件，也无需执行绑定。")
                                            .font(.caption)
                                            .foregroundStyle(Theme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)

                                        if engine.hasBindingCredentials {
                                            HStack {
                                                Text("已保存密钥：\(engine.bindingAccountPreview ?? "已配置")")
                                                    .font(.caption.monospaced())
                                                    .foregroundStyle(Theme.textSecondary)
                                                Spacer()
                                                Button("清除凭证", role: .destructive) {
                                                    engine.clearBindingCredentials()
                                                }
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Theme.danger)
                                                .buttonStyle(.plain)
                                            }
                                        }

                                        Button {
                                            dismissKeyboard()
                                            importBindingError = nil
                                            showImportBindingSheet = true
                                        } label: {
                                            Text("导入 accountId + bindingKeyHex")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(Theme.textPrimary)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 34)
                                                .background(Theme.fill, in: Capsule())
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            dismissKeyboard()
                                            Task {
                                                do {
                                                    try await engine.bindConnectedOverseasDevice()
                                                    bindingAlert = "绑定并认证成功！"
                                                } catch {
                                                    bindingAlert = "绑定失败：\(error.localizedDescription)"
                                                }
                                            }
                                        } label: {
                                            Text(engine.isBindingInProgress ? "等待按充电盒按键确认…" : "绑定当前未绑定海外设备 (0B/87)")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle((!engine.isReady || engine.isBindingInProgress) ? Theme.textMuted : Theme.textPrimary)
                                                .frame(maxWidth: .infinity)
                                                .frame(height: 34)
                                                .background(Theme.fill, in: Capsule())
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(!engine.isReady || engine.isBindingInProgress)
                                    }
                                    .padding(.horizontal, 16)
                                    .padding(.top, 10)
                                    .padding(.bottom, 14)
                                }
                            }
                        }

                        SurfaceCard {
                            Button {
                                dismissKeyboard()
                                showForgetDeviceConfirm = true
                            } label: {
                                HStack {
                                    Text("忘记已配对的录音豆…")
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(Theme.danger)
                                    Spacer()
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(Theme.bg.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("设置")
            .toolbar {
                if !showImportBindingSheet {
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("完成") {
                            dismissKeyboard()
                        }
                    }
                }
            }
            .onAppear {
                if !didLoadToken {
                    tokenInput = engine.loadToken()
                    didLoadToken = true
                }
                engine.refreshSavedTokenStatus()
                engine.refreshBindingCredentialsStatus()
                if !didSyncOverseasExpansion {
                    showOverseasSection = engine.hasBindingCredentials
                    didSyncOverseasExpansion = true
                }
            }
            .confirmationDialog(
                "确认忘记已配对的录音豆？",
                isPresented: $showForgetDeviceConfirm,
                titleVisibility: .visible
            ) {
                Button("忘记已配对的录音豆", role: .destructive) {
                    engine.forgetDevice()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅断开当前连接并清除本机蓝牙配对记录，下次需重新扫描连接；已拉取到手机本地的录音不会被删除。")
            }
            .alert("确认开启自动删机？", isPresented: $showAutoDeleteConfirm) {
                Button("开启自动删机", role: .destructive) {
                    engine.settings.autoDeleteAfterUpload = true
                }
                Button("取消", role: .cancel) {
                    engine.settings.autoDeleteAfterUpload = false
                }
            } message: {
                Text("开启后，每条录音通过本地全解码校验并收到 heard 服务端入库确认（ACK）后，将自动发送 1A/10 删机指令，录音豆内原音删除后不可恢复。")
            }
            .sheet(isPresented: $showImportBindingSheet) {
                NavigationStack {
                    Form {
                        Section("从 openbean / btsnoop 导入凭证") {
                            TextField("accountId（40 字符）", text: $importAccountId)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.next)
                                .focused($importFocusedField, equals: .accountId)
                                .onSubmit { importFocusedField = .bindingKeyHex }
                                .onChange(of: importAccountId) { _, _ in
                                    importBindingError = nil
                                }
                            TextField("bindingKeyHex（64 位十六进制）", text: $importKeyHex)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .submitLabel(.done)
                                .focused($importFocusedField, equals: .bindingKeyHex)
                                .onSubmit { importFocusedField = nil }
                                .onChange(of: importKeyHex) { _, _ in
                                    importBindingError = nil
                                }
                        }

                        if let importBindingError {
                            Section {
                                HStack(spacing: 6) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .accessibilityHidden(true)
                                    Text(importBindingError)
                                }
                                .font(.footnote)
                                .foregroundStyle(Theme.danger)
                            }
                        }
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .navigationTitle("导入海外绑定密钥")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("取消") {
                                dismissKeyboard()
                                importBindingError = nil
                                showImportBindingSheet = false
                            }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("保存") {
                                dismissKeyboard()
                                do {
                                    try engine.importBindingCredentials(accountId: importAccountId, bindingKeyHex: importKeyHex)
                                    importBindingError = nil
                                    showImportBindingSheet = false
                                    showOverseasSection = true
                                    importAccountId = ""
                                    importKeyHex = ""
                                } catch {
                                    importBindingError = error.localizedDescription
                                }
                            }
                        }
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button("完成") {
                                dismissKeyboard()
                            }
                        }
                    }
                }
            }
            .alert("绑定认证", isPresented: SwiftUI.Binding(get: { bindingAlert != nil }, set: { if !$0 { bindingAlert = nil } })) {
                Button("好", role: .cancel) {}
            } message: {
                Text(bindingAlert ?? "")
            }
        }
    }

    private func settingToggleRow(title: String, subtitle: String?, isOn: SwiftUI.Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 15))
                    .foregroundStyle(Theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(Theme.textMuted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(Theme.accent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, subtitle == nil ? 9 : 8)
        .frame(minHeight: 46)
    }

    private var healthResultIcon: String {
        switch healthTone {
        case .success: return "checkmark.circle.fill"
        case .neutral: return "info.circle.fill"
        case .failure: return "exclamationmark.triangle.fill"
        }
    }

    private var healthResultColor: Color {
        switch healthTone {
        case .success: return Theme.success
        case .neutral: return Theme.textSecondary
        case .failure: return Theme.danger
        }
    }
}

// MARK: - Log Tab

struct LogTabView: View {
    @Bindable var engine: BeanSyncEngine
    @State private var selectedFilter: LogFilter = .all
    @State private var newestFirst = true
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>?
    @State private var showClearLogsConfirm = false

    private var filteredEntries: [(offset: Int, entry: LogEntry)] {
        let ordered = Array(engine.logLines.enumerated())
        let sorted = newestFirst ? ordered.reversed() : ordered
        return sorted.compactMap { pair in
            let parsed = LogEntry.parse(pair.element)
            return selectedFilter.matches(parsed) ? (pair.offset, parsed) : nil
        }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("筛选日志", selection: $selectedFilter) {
                    ForEach(LogFilter.allCases) { filter in
                        Text(filter.title).tag(filter)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 10)

                if engine.logLines.isEmpty {
                    Spacer()
                    ContentUnavailableView(
                        "暂无运行日志",
                        systemImage: "doc.text",
                        description: Text("连接录音豆或同步上传过程中的事件会实时记录在此。")
                    )
                    Spacer()
                } else if filteredEntries.isEmpty {
                    Spacer()
                    ContentUnavailableView(
                        "当前筛选无日志",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text("「\(selectedFilter.title)」分类下暂无记录。")
                    )
                    Spacer()
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(filteredEntries, id: \.offset) { _, entry in
                                LogEntryCard(entry: entry)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                        .padding(.bottom, 28)
                    }
                }
            }
            .background(Theme.bg.ignoresSafeArea())
            .navigationTitle("运行日志")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        newestFirst.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.arrow.down")
                            Text(newestFirst ? "最新在前" : "最早在前")
                        }
                        .font(.footnote)
                    }
                    .disabled(filteredEntries.count < 2)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        UIPasteboard.general.string = filteredEntries.map(\.entry.rawLine).joined(separator: "\n")
                        copyResetTask?.cancel()
                        didCopy = true
                        copyResetTask = Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            guard !Task.isCancelled else { return }
                            didCopy = false
                        }
                    } label: {
                        if didCopy {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                Text("已复制")
                            }
                            .fontWeight(.semibold)
                            .foregroundStyle(Theme.success)
                        } else {
                            Text("复制")
                        }
                    }
                    .tint(didCopy ? Theme.success : nil)
                    .disabled(filteredEntries.isEmpty)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", role: .destructive) {
                        showClearLogsConfirm = true
                    }
                    .tint(Theme.danger)
                    .disabled(engine.logLines.isEmpty)
                }
            }
            .confirmationDialog(
                "确认清空全部运行日志？",
                isPresented: $showClearLogsConfirm,
                titleVisibility: .visible
            ) {
                Button("清空日志（\(String(engine.logLines.count)) 条）", role: .destructive) {
                    copyResetTask?.cancel()
                    didCopy = false
                    engine.clearLogs()
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清空当前列表并删除本地 app.log 排查文件，清空后不可恢复。")
            }
            .onAppear { engine.refreshLogs() }
            .onDisappear {
                copyResetTask?.cancel()
                didCopy = false
            }
        }
    }
}

private struct LogEntryCard: View {
    let entry: LogEntry

    private var tone: StatusTone {
        switch entry.category {
        case .error: return .danger
        case .wifi: return .wifi
        case .ble: return .accent
        case .verify, .upload: return .success
        case .general: return .muted
        }
    }

    private var barColor: Color {
        switch entry.category {
        case .error: return Theme.danger
        case .wifi: return Theme.wifi
        case .ble: return Theme.accent
        case .verify, .upload: return Theme.success
        case .general: return Theme.separator
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Rectangle()
                .fill(barColor)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if !entry.timestamp.isEmpty {
                        Text(entry.timestamp)
                            .font(.system(size: 11, weight: .medium, design: .monospaced).monospacedDigit())
                            .foregroundStyle(Theme.textMuted)
                    }
                    Spacer(minLength: 4)
                    StatusPill(title: entry.category.badgeTitle, tone: tone, compact: true)
                }

                Text(entry.message)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.textPrimary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Theme.separator, lineWidth: 0.5)
        )
    }
}
