// SPDX-License-Identifier: Apache-2.0

import Foundation
import OpenBeanKit

/// Pure-Swift decision helpers for:
/// 1) Whether pending recordings are large enough to recommend Wi-Fi fast transfer via a confirmation sheet.
/// 2) Whether hardware conditions currently permit opening the recorder's SoftAP hotspot.
public struct LargeTransferAdvice: Equatable, Identifiable, Sendable {
    /// Minimum pending payload size (15 MB ≈ 31 min of 64 kbps Opus) that triggers the Wi-Fi prompt
    /// as long as Wi-Fi is at least 2× faster than BLE.
    public static let minBytesThreshold: Double = 15_000_000

    /// Default iOS BLE speed estimate before any real measurement is learned (~35 KB/s observed on iPhone).
    public static let defaultIOSBluetoothBytesPerSecond: Double = 35_000

    public let id: String
    public let fileCount: Int
    public let totalDurationSeconds: Double
    public let estimatedBytes: Double
    public let bluetoothSeconds: Double
    public let wifiSeconds: Double
    public let bluetoothBytesPerSecond: Double

    public init(
        fileIds: [UInt32],
        totalDurationSeconds: Double,
        estimatedBytes: Double,
        bluetoothSeconds: Double,
        wifiSeconds: Double,
        bluetoothBytesPerSecond: Double
    ) {
        self.id = fileIds.sorted().map(String.init).joined(separator: "-")
        self.fileCount = fileIds.count
        self.totalDurationSeconds = totalDurationSeconds
        self.estimatedBytes = estimatedBytes
        self.bluetoothSeconds = bluetoothSeconds
        self.wifiSeconds = wifiSeconds
        self.bluetoothBytesPerSecond = bluetoothBytesPerSecond
    }

    public var savedSeconds: Double {
        max(0, bluetoothSeconds - wifiSeconds)
    }

    public var speedupFactor: Int {
        max(2, Int((bluetoothSeconds / max(wifiSeconds, 1)).rounded()))
    }

    public var estimatedMB: Double {
        estimatedBytes / 1_000_000.0
    }

    public var bluetoothKBPerSecond: Int {
        max(1, Int((bluetoothBytesPerSecond / 1024.0).rounded()))
    }

    public var formattedDuration: String {
        Self.formatDuration(totalDurationSeconds)
    }

    public var formattedSizeMB: String {
        String(format: "%.1f MB", estimatedMB)
    }

    public var formattedBluetoothETA: String {
        Self.formatETA(bluetoothSeconds)
    }

    public var formattedWifiETA: String {
        Self.formatETA(wifiSeconds)
    }

    public var formattedSavedETA: String {
        Self.formatETA(savedSeconds, includeApproxPrefix: false)
    }

    /// Evaluates whether a batch of pending recordings warrants showing the large-file Wi-Fi prompt.
    /// Returns `nil` when the batch is small enough that BLE finishes quickly or Wi-Fi is not at least 2× faster.
    public static func evaluate(
        pending: [RecordingItem],
        bluetoothBytesPerSecond: Double = defaultIOSBluetoothBytesPerSecond,
        minBytes: Double = minBytesThreshold,
        bleThresholdSeconds: TimeInterval = WifiAdvice.suggestAfterIOS
    ) -> LargeTransferAdvice? {
        guard !pending.isEmpty else { return nil }
        let speed = bluetoothBytesPerSecond > 0 ? bluetoothBytesPerSecond : defaultIOSBluetoothBytesPerSecond
        let durationsMs = pending.map { Double($0.durationMs) }
        let totalDurationSec = durationsMs.reduce(0, +) / 1000.0
        let totalBytes = durationsMs.reduce(0.0) { $0 + SyncEstimate.audioBytes(durationMs: $1) }
        let estimate = WifiAdvice.estimate(durationsMs: durationsMs, bluetoothBytesPerSecond: speed)

        let meetsTimeThreshold = WifiAdvice.suggest(
            bluetoothSeconds: estimate.bluetooth,
            wifiSeconds: estimate.wifi,
            threshold: bleThresholdSeconds
        )
        let meetsSizeThreshold = totalBytes >= minBytes && estimate.wifi <= estimate.bluetooth / 2.0

        guard meetsTimeThreshold || meetsSizeThreshold else { return nil }

        return LargeTransferAdvice(
            fileIds: pending.map(\.id),
            totalDurationSeconds: totalDurationSec,
            estimatedBytes: totalBytes,
            bluetoothSeconds: estimate.bluetooth,
            wifiSeconds: estimate.wifi,
            bluetoothBytesPerSecond: speed
        )
    }

    public static func formatDuration(_ sec: Double) -> String {
        let total = max(0, Int(sec.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%02d:%02d", m, s)
    }

    public static func formatETA(_ seconds: Double, includeApproxPrefix: Bool = true) -> String {
        let prefix = includeApproxPrefix ? "约 " : ""
        switch SyncEstimate.display(max(0, seconds)) {
        case .underMinute:
            return includeApproxPrefix ? "不到 1 分钟" : "1 分钟"
        case let .minutes(m):
            return "\(prefix)\(m) 分钟"
        case let .hours(h, minutes: m):
            if m == 0 { return "\(prefix)\(h) 小时" }
            return "\(prefix)\(h) 小时 \(m) 分"
        }
    }
}

public enum WifiTransferGuard {
    public static let minBatteryPercent = 31

    public enum BlockReason: Equatable, Sendable {
        case notReady
        case noPendingDownloads
        case recording
        case lowBattery(Int)

        public var shortMessage: String {
            switch self {
            case .notReady:
                return "未连接录音豆"
            case .noPendingDownloads:
                return "没有待拉取的录音"
            case .recording:
                return "录音中，暂不可开热点"
            case let .lowBattery(bat):
                return "电量 ≤30%（\(bat)%），暂不可开热点"
            }
        }

        public var detailMessage: String {
            switch self {
            case .notReady:
                return "请先连接安克录音豆后再开启 Wi-Fi 快传。"
            case .noPendingDownloads:
                return "当前没有待拉取的新录音。"
            case .recording:
                return "录音豆正在录音中，为避免中断录音，暂不可开启 Wi-Fi 热点。"
            case let .lowBattery(bat):
                return "录音豆电量 ≤30%（当前 \(bat)%），硬件暂不可开启 Wi-Fi 热点，请放回充电盒充电或继续蓝牙拉取。"
            }
        }

        public var isHardwareBlock: Bool {
            switch self {
            case .recording, .lowBattery: return true
            case .notReady, .noPendingDownloads: return false
            }
        }

        public var isDanger: Bool {
            self == .recording
        }
    }

    public static func check(
        isReady: Bool,
        pendingDownloadCount: Int,
        micBattery: Int?,
        recording: Bool?
    ) -> BlockReason? {
        guard isReady else { return .notReady }
        guard pendingDownloadCount > 0 else { return .noPendingDownloads }
        if recording == true { return .recording }
        if let bat = micBattery, bat < minBatteryPercent { return .lowBattery(bat) }
        return nil
    }
}
