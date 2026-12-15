// SPDX-License-Identifier: Apache-2.0

import Foundation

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
