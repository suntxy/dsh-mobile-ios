import Foundation
import Security

/// Minimal Keychain wrapper for the device token; host & device name live in UserDefaults.
final class KeychainStore {
    static let shared = KeychainStore()

    private let service = "com.adriansunny.dshmobile.gateway"
    private let tokenAccount = "device-token"
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let host = "dshm.host"
        static let endpoints = "dshm.endpoints"
        static let deviceName = "dshm.deviceName"
        static let lastWorkspace = "dshm.lastWorkspaceId"
        static let lastModel = "dshm.lastModel"
    }

    var host: String {
        get { defaults.string(forKey: Keys.host) ?? "" }
        set { defaults.set(newValue, forKey: Keys.host) }
    }

    /// Ordered connection candidates saved at pairing time (LAN -> Tailscale -> loopback).
    var endpoints: [String] {
        get { defaults.stringArray(forKey: Keys.endpoints) ?? [] }
        set { defaults.set(newValue, forKey: Keys.endpoints) }
    }

    var deviceName: String {
        get { defaults.string(forKey: Keys.deviceName) ?? "" }
        set { defaults.set(newValue, forKey: Keys.deviceName) }
    }

    var lastWorkspaceId: String {
        get { defaults.string(forKey: Keys.lastWorkspace) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastWorkspace) }
    }

    var lastModelKey: String {
        get { defaults.string(forKey: Keys.lastModel) ?? "" }
        set { defaults.set(newValue, forKey: Keys.lastModel) }
    }

    var token: String? {
        get { read(account: tokenAccount) }
        set {
            if let newValue, !newValue.isEmpty { write(newValue, account: tokenAccount) }
            else { delete(account: tokenAccount) }
        }
    }

    var hasCredentials: Bool { !host.isEmpty && !(token ?? "").isEmpty }

    func savePairing(host: String, token: String, endpoints: [String] = []) {
        self.host = host
        self.token = token
        var list = endpoints
        if !host.isEmpty && !list.contains(host) { list.insert(host, at: 0) }
        self.endpoints = list
    }

    func clear() {
        token = nil
        host = ""
        endpoints = []
        deviceName = ""
        lastWorkspaceId = ""
        lastModelKey = ""
    }

    // MARK: - raw keychain

    private func read(account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func write(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attrs: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
