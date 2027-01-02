import Foundation
import Security

/// One remembered Mac pairing. The token is kept in the Keychain-backed history blob so a
/// transient connection failure (or an accidental return to the pairing screen) never forces
/// the user to scan a new code for the same Mac.
struct PairingRecord: Codable, Equatable, Identifiable {
    var id: String
    var host: String
    var hostId: String?
    var hostName: String?
    var endpoints: [String]
    var deviceId: String?
    var deviceName: String?
    var token: String
    var pairedAt: Double?
    var lastConnectedAt: Double?

    var displayName: String {
        if let name = hostName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { return name }
        if let id = hostId?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty { return id }
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return host.isEmpty ? "Mac" : host
    }
}

/// Minimal Keychain wrapper for the active device token and a small history of paired Macs;
/// host & device name live in UserDefaults. The history (including its tokens) lives in the
/// Keychain so reconnecting from a remembered Mac does not need a new pairing code.
final class KeychainStore {
    static let shared = KeychainStore()

    private let service: String
    private let tokenAccount = "device-token"
    private let historyAccount = "pairing-history"
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard,
         service: String = "com.adriansunny.dshmobile.gateway") {
        self.defaults = defaults
        self.service = service
    }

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

    /// Saved pairings, most-recent first. Kept in the Keychain (tokens included) and separate
    /// from the active credential so automatic sign-out never forgets a paired Mac.
    var pairingHistory: [PairingRecord] {
        get {
            guard let raw = read(account: historyAccount),
                  let data = raw.data(using: .utf8),
                  let records = try? JSONDecoder().decode([PairingRecord].self, from: data)
            else { return [] }
            return records
        }
        set {
            if newValue.isEmpty {
                delete(account: historyAccount)
                return
            }
            guard let data = try? JSONEncoder().encode(newValue),
                  let raw = String(data: data, encoding: .utf8)
            else { return }
            write(raw, account: historyAccount)
        }
    }

    func savePairing(host: String, token: String, endpoints: [String] = [],
                     hostId: String? = nil, hostName: String? = nil,
                     deviceId: String? = nil, deviceName: String? = nil,
                     pairedAt: Double? = nil) {
        let now = Date().timeIntervalSince1970 * 1000
        self.host = host
        self.token = token
        var list = endpoints
        if !host.isEmpty && !list.contains(host) { list.insert(host, at: 0) }
        self.endpoints = list
        if let deviceName, !deviceName.isEmpty { self.deviceName = deviceName }
        upsertPairingRecord(host: host, token: token, endpoints: list, hostId: hostId,
                            hostName: hostName, deviceId: deviceId, deviceName: deviceName,
                            pairedAt: pairedAt ?? now, lastConnectedAt: now)
    }

    /// Record/refresh the current active credential in history. This also migrates an older
    /// install that had a token but no history entry yet, and updates the last-connected time.
    func rememberActivePairing(hostId: String? = nil, hostName: String? = nil,
                               deviceId: String? = nil, deviceName: String? = nil) {
        guard let token, !token.isEmpty, !host.isEmpty else { return }
        upsertPairingRecord(host: host, token: token, endpoints: endpoints,
                            hostId: hostId, hostName: hostName, deviceId: deviceId,
                            deviceName: deviceName, pairedAt: nil,
                            lastConnectedAt: Date().timeIntervalSince1970 * 1000)
    }

    /// Re-activate a saved Mac without needing a new pairing code.
    func activatePairingRecord(_ record: PairingRecord) {
        host = record.host
        token = record.token
        endpoints = record.endpoints.isEmpty ? [record.host] : record.endpoints
        if let name = record.deviceName, !name.isEmpty { deviceName = name }
    }

    /// Forget only the active credential; history survives so the same Mac can reconnect later.
    func clearActivePairing() {
        token = nil
        host = ""
        endpoints = []
    }

    /// Explicit "Unpair" action: remove the active Mac from history too (other Macs remain).
    func removeActivePairingRecord() {
        let activeToken = token
        let activeHost = host
        let kept = pairingHistory.filter { record in
            if let activeToken, !activeToken.isEmpty, record.token == activeToken { return false }
            if !activeHost.isEmpty, record.host == activeHost { return false }
            return true
        }
        pairingHistory = kept
        clearActivePairing()
    }

    func clear() {
        clearActivePairing()
        pairingHistory = []
        deviceName = ""
        lastWorkspaceId = ""
        lastModelKey = ""
    }

    // MARK: - raw keychain

    private func upsertPairingRecord(host: String, token: String, endpoints: [String],
                                     hostId: String?, hostName: String?, deviceId: String?,
                                     deviceName: String?, pairedAt: Double?, lastConnectedAt: Double?) {
        let fallbackId = host.isEmpty ? "unknown" : host
        let recordId = (hostId?.isEmpty == false) ? hostId! : fallbackId
        var records = pairingHistory
        let existingIndex = records.firstIndex { record in
            record.id == recordId || record.host == host || record.token == token
        }
        let existing = existingIndex.map { records[$0] }
        let record = PairingRecord(
            id: existing?.id ?? recordId,
            host: host,
            hostId: hostId ?? existing?.hostId,
            hostName: hostName ?? existing?.hostName,
            endpoints: endpoints,
            deviceId: deviceId ?? existing?.deviceId,
            deviceName: deviceName ?? existing?.deviceName,
            token: token,
            pairedAt: pairedAt ?? existing?.pairedAt,
            lastConnectedAt: lastConnectedAt ?? existing?.lastConnectedAt
        )
        if let existingIndex { records.remove(at: existingIndex) }
        records.insert(record, at: 0)
        pairingHistory = Array(records.prefix(20))
    }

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
