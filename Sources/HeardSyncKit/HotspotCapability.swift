// SPDX-License-Identifier: Apache-2.0

import Darwin
import Foundation
import Network

/// Runtime inspection of the app's embedded provisioning profile (`embedded.mobileprovision`)
/// to detect whether the current signing account granted Apple's paid Hotspot Configuration capability.
public enum HotspotCapability {
    public static let autoJoinEntitlementKey = "com.apple.developer.networking.HotspotConfiguration"
    public static let wifiInfoEntitlementKey = "com.apple.developer.networking.wifi-info"

    public enum Mode: Equatable, Sendable {
        /// Signed with a Paid Apple Developer provisioning profile granting `HotspotConfiguration`.
        case automaticJoin
        /// Signed with a Free Apple ID (or running in Simulator) without `HotspotConfiguration`.
        case manualJoin

        public var label: String {
            switch self {
            case .automaticJoin: return "自动切热点（已检测到 HotspotConfiguration 权限）"
            case .manualJoin: return "手动切热点（未检测到 HotspotConfiguration 权限，兼容免费 Apple ID）"
            }
        }
    }

    public static func detectMode(in bundle: Bundle = .main) -> Mode {
        hasAutoJoinEntitlement(in: bundle) ? .automaticJoin : .manualJoin
    }

    public static func hasAutoJoinEntitlement(in bundle: Bundle = .main) -> Bool {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return false
        }
        return hasAutoJoinEntitlement(provisioningData: data)
    }

    public static func hasAutoJoinEntitlement(provisioningData: Data) -> Bool {
        guard let entitlements = extractEntitlements(from: provisioningData) else { return false }
        return (entitlements[autoJoinEntitlementKey] as? Bool) == true
    }

    /// Extracts the `Entitlements` dictionary from a CMS/PKCS#7-wrapped `embedded.mobileprovision` blob.
    public static func extractEntitlements(from provisioningData: Data) -> [String: Any]? {
        let startTag = Data("<plist".utf8)
        let endTag = Data("</plist>".utf8)
        guard let startRange = provisioningData.range(of: startTag),
              let endRange = provisioningData.range(of: endTag, in: startRange.lowerBound..<provisioningData.endIndex) else {
            return nil
        }
        let slice = Data(provisioningData[startRange.lowerBound..<endRange.upperBound])
        guard let obj = try? PropertyListSerialization.propertyList(from: slice, options: [], format: nil),
              let root = obj as? [String: Any],
              let entitlements = root["Entitlements"] as? [String: Any] else {
            return nil
        }
        return entitlements
    }
}

public struct ManualWifiPrompt: Equatable, Sendable {
    public let ssid: String
    public let password: String
    public let deviceIP: String

    public init(ssid: String, password: String, deviceIP: String) {
        self.ssid = ssid
        self.password = password
        self.deviceIP = deviceIP
    }
}

/// Coordinates `ManualWifiSheet` presentation and cancellation so programmatic `setPrompt(nil)`
/// after joining the recorder hotspot never triggers `cancelTransfer()` when SwiftUI's `.sheet` `set(false)` fires.
public struct ManualWifiPromptState: Sendable {
    public private(set) var prompt: ManualWifiPrompt?
    public let cancelFlag: CancelFlag

    public init(cancelFlag: CancelFlag = CancelFlag()) {
        self.cancelFlag = cancelFlag
    }

    public mutating func beginTransfer() {
        prompt = nil
        cancelFlag.reset()
    }

    public mutating func setPrompt(_ newPrompt: ManualWifiPrompt?) {
        prompt = newPrompt
    }

    public mutating func cancelTransfer() {
        cancelFlag.cancel()
        prompt = nil
    }

    /// Invoked by SwiftUI `.sheet` `Binding.set(false)`.
    /// Cancels only when the prompt is still non-nil (interactive swipe-down dismissal).
    public mutating func dismissIfPresented() {
        guard prompt != nil else { return }
        cancelTransfer()
    }
}

/// Waits for the device to leave the recorder's offline SoftAP subnet and regain a satisfied network path
/// before triggering automatic HTTP uploads to `heard`.
public enum NetworkRecoveryWaiter {
    public static func currentWifiIPv4Address() -> String? {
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

    public static func sameSubnet(_ a: String, _ b: String) -> Bool {
        let partsA = a.split(separator: ".")
        let partsB = b.split(separator: ".")
        guard partsA.count == 4, partsB.count == 4 else { return false }
        return partsA.prefix(3) == partsB.prefix(3)
    }

    public static func isNetworkReadyForUpload(
        pathSatisfied: Bool,
        currentWifiAddress: String?,
        hotspotDeviceIP: String?
    ) -> Bool {
        guard pathSatisfied else { return false }
        if let wifi = currentWifiAddress, !wifi.isEmpty,
           let hotspot = hotspotDeviceIP, !hotspot.isEmpty,
           sameSubnet(wifi, hotspot) {
            return false
        }
        return true
    }

    public static func waitUntilReady(
        hotspotDeviceIP: String?,
        timeout: TimeInterval = 20,
        pollInterval: TimeInterval = 0.35,
        dnsSettleDelay: TimeInterval = 1.0,
        isCancelled: @Sendable () -> Bool = { Task.isCancelled },
        sleep: @Sendable (TimeInterval) async -> Void = { sec in
            try? await Task.sleep(nanoseconds: UInt64(max(0, sec) * 1_000_000_000))
        },
        isPathSatisfied: @Sendable () -> Bool,
        currentWifiAddress: @Sendable () -> String?
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if isCancelled() || Task.isCancelled { return false }
            if isNetworkReadyForUpload(
                pathSatisfied: isPathSatisfied(),
                currentWifiAddress: currentWifiAddress(),
                hotspotDeviceIP: hotspotDeviceIP
            ) {
                if dnsSettleDelay > 0 {
                    await sleep(dnsSettleDelay)
                }
                if isCancelled() || Task.isCancelled { return false }
                if isNetworkReadyForUpload(
                    pathSatisfied: isPathSatisfied(),
                    currentWifiAddress: currentWifiAddress(),
                    hotspotDeviceIP: hotspotDeviceIP
                ) {
                    return true
                }
            }
            await sleep(pollInterval)
        }
        return false
    }

    public static func waitForLiveNetwork(
        hotspotDeviceIP: String?,
        timeout: TimeInterval = 20,
        dnsSettleDelay: TimeInterval = 1.0,
        isCancelled: @escaping @Sendable () -> Bool = { Task.isCancelled }
    ) async -> Bool {
        let monitor = NWPathMonitor()
        let queue = DispatchQueue(label: "heard.anker.netrecovery")
        let box = PathSatisfactionBox()
        monitor.pathUpdateHandler = { path in
            box.update(path.status == .satisfied)
        }
        monitor.start(queue: queue)
        defer {
            monitor.pathUpdateHandler = nil
            monitor.cancel()
        }

        return await waitUntilReady(
            hotspotDeviceIP: hotspotDeviceIP,
            timeout: timeout,
            pollInterval: 0.35,
            dnsSettleDelay: dnsSettleDelay,
            isCancelled: isCancelled,
            isPathSatisfied: { box.isSatisfied },
            currentWifiAddress: { currentWifiIPv4Address() }
        )
    }

    private final class PathSatisfactionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var satisfied = false

        var isSatisfied: Bool {
            lock.lock()
            defer { lock.unlock() }
            return satisfied
        }

        func update(_ value: Bool) {
            lock.lock()
            satisfied = value
            lock.unlock()
        }
    }
}
