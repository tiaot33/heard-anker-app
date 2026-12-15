// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import HeardSyncKit
import Network
import OpenBeanKit
import UIKit

public struct ManualWifiPrompt: Equatable, Sendable {
    public let ssid: String
    public let password: String
    public let deviceIP: String
}

/// Free Apple ID compatible `HotspotJoining` implementation.
/// Because personal Apple IDs cannot sign `com.apple.developer.networking.HotspotConfiguration`,
/// we display the SoftAP SSID/password for the user to join in iOS Settings / Control Center,
/// then automatically detect when `en0` lands on the recorder's subnet and probe TCP reachability.
final class ManualHotspotJoiner: HotspotJoining, @unchecked Sendable {
    static let joinTimeout: Double = 180
    static let probeTimeout: Double = 45

    private let onPrompt: @MainActor @Sendable (ManualWifiPrompt?) -> Void
    private let shouldCancel: @Sendable () -> Bool

    init(
        onPrompt: @escaping @MainActor @Sendable (ManualWifiPrompt?) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool
    ) {
        self.onPrompt = onPrompt
        self.shouldCancel = shouldCancel
    }

    func join(ssid: String, password: String, device: SoftAPEndpoint) async throws {
        await onPrompt(ManualWifiPrompt(ssid: ssid, password: password, deviceIP: device.ip))
        RollingLog.shared.write("Wi-Fi 快传：等待用户手动连接热点 \(ssid)（目标网段 \(device.ip)）")

        let deadline = Date().addingTimeInterval(Self.joinTimeout)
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

    func leave(ssid: String, device: SoftAPEndpoint) async {
        await onPrompt(nil)
        RollingLog.shared.write("Wi-Fi 快传：已结束会话（录音豆关闭热点 \(ssid) 后手机会自动切回原网络）")
    }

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

        func update(_ st: NWConnection.State, path: NWPath?) {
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
