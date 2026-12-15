// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import HeardSyncKit
import Network
import NetworkExtension
import OpenBeanKit
import UIKit

public struct ManualWifiPrompt: Equatable, Sendable {
    public let ssid: String
    public let password: String
    public let deviceIP: String
}

/// Adaptive `HotspotJoining` that inspects the signed provisioning profile at runtime:
/// - Paid Apple Developer signing with `HotspotConfiguration` -> automatic `NEHotspotConfigurationManager` join
///   (adapted from OpenBean's iOS `IOSHotspotJoiner`), with automatic fallback to manual join if capability is rejected.
/// - Free Apple ID / Simulator (no `HotspotConfiguration`) -> skips `NEHotspotConfigurationManager` and shows the
///   manual SSID/password prompt while polling `en0` subnet + TCP reachability.
final class AdaptiveHotspotJoiner: HotspotJoining, @unchecked Sendable {
    static let applyTimeout: Double = 90
    static let addressTimeout: Double = 12
    static let autoJoinAttempts = 3
    static let manualJoinTimeout: Double = 180
    static let probeTimeout: Double = 45

    private let mode: HotspotCapability.Mode
    private let onPrompt: @MainActor @Sendable (ManualWifiPrompt?) -> Void
    private let shouldCancel: @Sendable () -> Bool
    private var usedAutoJoin = false

    init(
        mode: HotspotCapability.Mode = HotspotCapability.detectMode(),
        onPrompt: @escaping @MainActor @Sendable (ManualWifiPrompt?) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) {
        self.mode = mode
        self.onPrompt = onPrompt
        self.shouldCancel = shouldCancel
    }

    /// Cleans up leftover `WiFi-heard-*` hotspot configs from an interrupted auto-join session.
    /// Safe no-op on Free Apple ID (never calls `NEHotspotConfigurationManager` unless entitled).
    static func cleanUpLeftoversIfEntitled() {
        guard HotspotCapability.hasAutoJoinEntitlement() else { return }
        NEHotspotConfigurationManager.shared.getConfiguredSSIDs { ssids in
            for ssid in ssids where ssid.hasPrefix("WiFi-heard-") || ssid.hasPrefix("WiFi-openbean") {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
                RollingLog.shared.write("Wi-Fi 快传：清理上次遗留的系统热点配置 \(ssid)")
            }
        }
    }

    func join(ssid: String, password: String, device: SoftAPEndpoint) async throws {
        if mode == .automaticJoin {
            do {
                try await joinAutomatically(ssid: ssid, password: password, device: device)
                usedAutoJoin = true
                return
            } catch WifiSyncError.userDenied, WifiSyncError.cancelled {
                throw WifiSyncError.cancelled
            } catch {
                RollingLog.shared.write("Wi-Fi 快传：自动切热点失败（\(error)），自动回退为手动连接模式")
            }
        }
        usedAutoJoin = false
        try await joinManually(ssid: ssid, password: password, device: device)
    }

    func leave(ssid: String, device: SoftAPEndpoint) async {
        await onPrompt(nil)
        if usedAutoJoin {
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            let deadline = Date().addingTimeInterval(15)
            while Date() < deadline, let addr = Self.wifiAddress(), Self.sameSubnet(addr, device.ip) {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            RollingLog.shared.write("Wi-Fi 快传：已移除系统热点配置 \(ssid)")
        } else {
            RollingLog.shared.write("Wi-Fi 快传：已结束会话（录音豆关闭热点 \(ssid) 后手机会自动切回原网络）")
        }
    }

    // MARK: - Automatic Join (Paid Apple Developer Profile)

    private func joinAutomatically(ssid: String, password: String, device: SoftAPEndpoint) async throws {
        RollingLog.shared.write("Wi-Fi 快传：检测到 HotspotConfiguration 权限，尝试自动加入热点 \(ssid)")
        var joined: String?
        for attempt in 1...Self.autoJoinAttempts {
            if shouldCancel() || Task.isCancelled { throw WifiSyncError.cancelled }
            let config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
            config.joinOnce = false
            do {
                try await Self.withTimeout(Self.applyTimeout) {
                    try await NEHotspotConfigurationManager.shared.apply(config)
                }
            } catch let e as NSError where e.domain == NEHotspotConfigurationErrorDomain {
                let code = NEHotspotConfigurationError(rawValue: e.code)
                switch code {
                case .alreadyAssociated:
                    break
                case .userDenied:
                    throw WifiSyncError.userDenied
                case .applicationIsNotInForeground:
                    throw WifiSyncError.cancelled
                default:
                    if attempt == Self.autoJoinAttempts {
                        throw WifiSyncError.joinFailed(e.localizedDescription)
                    }
                    try await Task.sleep(nanoseconds: 4_000_000_000)
                    continue
                }
            }

            let deadline = Date().addingTimeInterval(Self.addressTimeout)
            while Date() < deadline {
                if let addr = Self.wifiAddress(), Self.sameSubnet(addr, device.ip) {
                    joined = addr
                    break
                }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            if joined != nil { break }
            NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
            if attempt < Self.autoJoinAttempts {
                try await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
        guard let addr = joined else { throw WifiSyncError.notOnHotspot }
        RollingLog.shared.write("Wi-Fi 快传：自动加入成功（\(addr)），开始探测 \(device)")
        try await probe(device)
    }

    // MARK: - Manual Join (Free Apple ID / Fallback)

    private func joinManually(ssid: String, password: String, device: SoftAPEndpoint) async throws {
        await onPrompt(ManualWifiPrompt(ssid: ssid, password: password, deviceIP: device.ip))
        RollingLog.shared.write("Wi-Fi 快传：等待用户手动连接热点 \(ssid)（目标网段 \(device.ip)）")

        let deadline = Date().addingTimeInterval(Self.manualJoinTimeout)
        var joinedAddress: String?
        while Date() < deadline {
            if shouldCancel() || Task.isCancelled {
                await onPrompt(nil)
                throw WifiSyncError.cancelled
            }
            if let addr = Self.wifiAddress(), Self.sameSubnet(addr, device.ip) {
                joinedAddress = addr
                break
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }

        guard let addr = joinedAddress else {
            await onPrompt(nil)
            throw WifiSyncError.notOnHotspot
        }
        RollingLog.shared.write("Wi-Fi 快传：检测到本机 Wi-Fi 已接入 \(addr)，开始探测 \(device)")
        try await probe(device)
        await onPrompt(nil)
    }

    // MARK: - Subnet & Reachability Helpers

    private func probe(_ device: SoftAPEndpoint) async throws {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: device.port)) else {
            throw WifiSyncError.unreachable
        }
        let conn = NWConnection(host: NWEndpoint.Host(device.ip), port: port, using: params)
        let state = ProbeBox()
        conn.stateUpdateHandler = { st in state.update(st, path: conn.currentPath) }
        conn.start(queue: .global())
        defer {
            conn.stateUpdateHandler = nil
            conn.cancel()
        }

        let deadline = Date().addingTimeInterval(Self.probeTimeout)
        while Date() < deadline {
            if shouldCancel() || Task.isCancelled { throw WifiSyncError.cancelled }
            let snap = state.snapshot()
            if snap.ready { return }
            if snap.failed {
                throw snap.denied ? WifiSyncError.localNetworkDenied : WifiSyncError.unreachable
            }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
        throw state.snapshot().denied ? WifiSyncError.localNetworkDenied : WifiSyncError.unreachable
    }

    private struct TimeoutError: Error {}

    private static func withTimeout<T: Sendable>(
        _ seconds: Double,
        _ body: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await body() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                throw TimeoutError()
            }
            defer { group.cancelAll() }
            return try await group.next()!
        }
    }

    nonisolated static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let start = list else { return nil }
        defer { freeifaddrs(start) }
        for ptr in sequence(first: start, next: { $0.pointee.ifa_next }) {
            guard String(cString: ptr.pointee.ifa_name) == "en0",
                  let sa = ptr.pointee.ifa_addr,
                  sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }

    nonisolated static func sameSubnet(_ a: String, _ b: String) -> Bool {
        Array(a.split(separator: ".").prefix(3)) == Array(b.split(separator: ".").prefix(3))
    }

    private final class ProbeBox: @unchecked Sendable {
        private let lock = NSLock()
        private var ready = false
        private var failed = false
        private var denied = false

        func update(_ st: NWConnection.State, path: Network.NWPath?) {
            lock.lock()
            defer { lock.unlock() }
            switch st {
            case .ready:
                ready = true
            case .waiting:
                if path?.unsatisfiedReason == .localNetworkDenied { denied = true }
            case .failed:
                failed = true
                if path?.unsatisfiedReason == .localNetworkDenied { denied = true }
            default:
                break
            }
        }

        func snapshot() -> (ready: Bool, failed: Bool, denied: Bool) {
            lock.lock()
            defer { lock.unlock() }
            return (ready, failed, denied)
        }
    }
}
