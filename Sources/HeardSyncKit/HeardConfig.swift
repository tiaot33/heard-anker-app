// SPDX-License-Identifier: Apache-2.0

import Foundation
import Security

public struct HeardSettings: Codable, Equatable, Sendable {
    public var serverBaseURL: String
    public var autoSyncOnCharge: Bool
    public var promptWifiForLargeFiles: Bool
    public var autoUploadAfterPull: Bool
    /// Defaults to false: pull & upload only; user deletes from recorder manually after verifying.
    public var autoDeleteAfterUpload: Bool

    public init(
        serverBaseURL: String = "",
        autoSyncOnCharge: Bool = true,
        promptWifiForLargeFiles: Bool = true,
        autoUploadAfterPull: Bool = true,
        autoDeleteAfterUpload: Bool = false
    ) {
        self.serverBaseURL = serverBaseURL
        self.autoSyncOnCharge = autoSyncOnCharge
        self.promptWifiForLargeFiles = promptWifiForLargeFiles
        self.autoUploadAfterPull = autoUploadAfterPull
        self.autoDeleteAfterUpload = autoDeleteAfterUpload
    }

    private enum CodingKeys: String, CodingKey {
        case serverBaseURL
        case autoSyncOnCharge
        case promptWifiForLargeFiles
        case autoUploadAfterPull
        case autoDeleteAfterUpload
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.serverBaseURL = try c.decodeIfPresent(String.self, forKey: .serverBaseURL) ?? ""
        self.autoSyncOnCharge = try c.decodeIfPresent(Bool.self, forKey: .autoSyncOnCharge) ?? true
        self.promptWifiForLargeFiles = try c.decodeIfPresent(Bool.self, forKey: .promptWifiForLargeFiles) ?? true
        self.autoUploadAfterPull = try c.decodeIfPresent(Bool.self, forKey: .autoUploadAfterPull) ?? true
        self.autoDeleteAfterUpload = try c.decodeIfPresent(Bool.self, forKey: .autoDeleteAfterUpload) ?? false
    }

    public static let defaultsKey = "heard.anker.settings.v1"

    public static func load(from defaults: UserDefaults = .standard) -> HeardSettings {
        guard let data = defaults.data(forKey: defaultsKey),
              let decoded = try? JSONDecoder().decode(HeardSettings.self, from: data) else {
            return HeardSettings()
        }
        return decoded
    }

    public func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

public enum HeardEndpoint {
    /// Default HTTP port of `heard` server (`127.0.0.1:4327` / `0.0.0.0:4327`).
    public static let defaultPort = 4327

    public static func normalizedBaseURL(from raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let stripped = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        guard let url = URL(string: stripped),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func uploadURL(base: String) -> URL? {
        normalizedBaseURL(from: base)?.appendingPathComponent("api/v1/ingest/upload")
    }

    public static func healthURL(base: String) -> URL? {
        normalizedBaseURL(from: base)?.appendingPathComponent("healthz")
    }
}

public enum TokenSaveOutcome: Equatable, Sendable {
    case saved
    case cleared

    public var uiFeedbackMessage: String {
        switch self {
        case .saved: return "Token 已安全保存到 Keychain"
        case .cleared: return "已清除 Keychain 中的 Token"
        }
    }

    public var logMessage: String {
        switch self {
        case .saved: return "已更新 heard Bearer Token（存入 Keychain）"
        case .cleared: return "已清除 heard Bearer Token"
        }
    }
}

public protocol TokenStoring: Sendable {
    func loadToken() -> String?
    func saveToken(_ token: String) throws
    func deleteToken() throws
}

extension TokenStoring {
    public var hasSavedToken: Bool {
        guard let token = loadToken()?.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !token.isEmpty
    }

    @discardableResult
    public func applyTokenInput(_ token: String) throws -> TokenSaveOutcome {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteToken()
            return .cleared
        }
        try saveToken(trimmed)
        return .saved
    }
}

public final class KeychainTokenStore: TokenStoring, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(service: String = "app.heard.anker", account: String = "heard_auth_token") {
        self.service = service
        self.account = account
    }

    public func loadToken() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public func saveToken(_ token: String) throws {
        let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try deleteToken()
            return
        }
        let data = Data(trimmed.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.osStatus(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.osStatus(updateStatus)
        }
    }

    public func deleteToken() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    public enum KeychainError: Error, LocalizedError {
        case osStatus(OSStatus)
        public var errorDescription: String? {
            switch self {
            case let .osStatus(code): return "Keychain error (\(code))"
            }
        }
    }
}
