import Foundation
import Network
import Combine

/// A Mac discovered on the current Wi-Fi / LAN via Bonjour (`_dsh-mobile._tcp`).
struct DiscoveredMac: Identifiable, Equatable {
    let id: String              // Bonjour service instance name
    var serviceName: String
    var deviceName: String
    var origin: String          // e.g. http://192.168.31.110:30800
    var version: String?
    var apiVersion: String?
    var lastSeen: Date

    var versionLabel: String {
        guard let version, !version.isEmpty else { return L10n.t("网关") }
        return "v\(version)"
    }
}

/// Browses Bonjour for nearby dsh hosts so the pairing screen can list "附近 Mac" without
/// scanning subnets. Endpoint + TXT record come straight from the advertisement; when the TXT
/// record has no `ip` we resolve the service endpoint with a short-lived NWConnection.
@MainActor
final class LanDiscovery: ObservableObject {
    static let serviceType = "_dsh-mobile._tcp"
    static let serviceDomain = "local"

    /// idle | scanning | ready | permission | failed | disabled
    @Published private(set) var state: String = "idle"
    @Published private(set) var hosts: [DiscoveredMac] = []
    @Published private(set) var note: String?

    private var browser: NWBrowser?
    private var resolving: [String: NWConnection] = [:]
    private var entries: [String: DiscoveredMac] = [:]
    private var wantBrowsing = false
    private var retryTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "com.adriansunny.dshmobile.lan-discovery")

    func start() {
        // UI tests use loopback mocks; never trigger the local-network prompt during them.
        if ProcessInfo.processInfo.arguments.contains("-uitest-static") {
            state = "disabled"
            return
        }
        wantBrowsing = true
        restartBrowser()
    }

    func stop() {
        wantBrowsing = false
        retryTask?.cancel()
        retryTask = nil
        browser?.cancel()
        browser = nil
        for (_, conn) in resolving { conn.cancel() }
        resolving.removeAll()
        state = "idle"
    }

    func refresh() {
        guard wantBrowsing else {
            start()
            return
        }
        retryTask?.cancel()
        retryTask = nil
        entries.removeAll()
        hosts = []
        restartBrowser()
    }

    private func restartBrowser() {
        browser?.cancel()
        browser = nil
        for (_, conn) in resolving { conn.cancel() }
        resolving.removeAll()
        state = "scanning"
        note = nil
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: Self.serviceDomain), using: params)
        b.stateUpdateHandler = { [weak self] newState in
            Task { @MainActor [weak self] in self?.handleBrowserState(newState) }
        }
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor [weak self] in self?.handleResults(results) }
        }
        b.start(queue: queue)
        browser = b
    }

    private func handleBrowserState(_ newState: NWBrowser.State) {
        guard wantBrowsing else { return }
        switch newState {
        case .ready:
            state = "ready"
            note = nil
        case .waiting(let error):
            state = "permission"
            note = L10n.f("无法浏览局域网（%@）。请在系统设置中允许 dsh mobile 访问「本地网络」，或改用 Tailscale / 手动输入地址。", "\(Self.describe(error))")
        case .failed(let error):
            state = "failed"
            note = L10n.f("局域网发现暂不可用：%@。仍可手动输入地址或使用配对链接。", "\(Self.describe(error))")
            scheduleRetry()
        case .cancelled, .setup:
            break
        @unknown default:
            break
        }
    }

    private func scheduleRetry() {
        guard wantBrowsing else { return }
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled, let self, self.wantBrowsing else { return }
            self.restartBrowser()
        }
    }

    private func handleResults(_ results: Set<NWBrowser.Result>) {
        guard wantBrowsing else { return }
        var next: [String: DiscoveredMac] = [:]
        for result in results {
            guard case let .service(name, _, _, _) = result.endpoint else { continue }
            var txt: [String: String] = [:]
            if case let .bonjour(record) = result.metadata { txt = record.dictionary }
            let port = txt["port"].flatMap { $0.isEmpty ? nil : $0 } ?? "30800"
            let ip = txt["ip"] ?? ""
            let display = (txt["name"].flatMap { $0.isEmpty ? nil : $0 }) ?? Self.prettyName(name)
            var mac = entries[name] ?? DiscoveredMac(
                id: name, serviceName: name, deviceName: display, origin: "",
                version: txt["version"], apiVersion: txt["api"], lastSeen: Date())
            mac.deviceName = display
            mac.version = txt["version"] ?? mac.version
            mac.apiVersion = txt["api"] ?? mac.apiVersion
            mac.lastSeen = Date()
            if !ip.isEmpty {
                mac.origin = "http://\(ip):\(port)"
                resolving[name]?.cancel()
                resolving[name] = nil
            } else if mac.origin.isEmpty {
                resolve(result.endpoint, key: name, port: port)
            }
            next[name] = mac
        }
        for (key, conn) in resolving where next[key] == nil {
            conn.cancel()
            resolving[key] = nil
        }
        entries = next
        publish()
    }

    private func resolve(_ endpoint: NWEndpoint, key: String, port: String) {
        guard resolving[key] == nil else { return }
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        let conn = NWConnection(to: endpoint, using: params)
        resolving[key] = conn
        conn.stateUpdateHandler = { [weak self, weak conn] newState in
            switch newState {
            case .ready:
                let remote = conn?.currentPath?.remoteEndpoint
                var host: String?
                var resolvedPort = UInt16(port) ?? 30800
                if case let .hostPort(endpointHost, endpointPort)? = remote {
                    resolvedPort = endpointPort.rawValue
                    switch endpointHost {
                    case .ipv4(let addr):
                        let bytes = [UInt8](addr.rawValue)
                        if bytes.count == 4 { host = "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])" }
                    case .ipv6(let addr):
                        let bytes = [UInt8](addr.rawValue)
                        if bytes.count == 16 {
                            var groups: [String] = []
                            var i = 0
                            while i < 16 {
                                groups.append(String(format: "%x", (UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1])))
                                i += 2
                            }
                            host = "[\(groups.joined(separator: ":"))]"
                        }
                    case .name(let name, _):
                        host = name
                    @unknown default:
                        break
                    }
                }
                conn?.cancel()
                Task { @MainActor [weak self] in
                    self?.finishResolve(key: key, host: host, port: resolvedPort)
                }
            case .failed, .cancelled:
                conn?.cancel()
                Task { @MainActor [weak self] in
                    self?.finishResolve(key: key, host: nil, port: nil)
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 3) { [weak conn] in
            conn?.cancel()
        }
    }

    private func finishResolve(key: String, host: String?, port: UInt16?) {
        resolving[key] = nil
        guard wantBrowsing, var mac = entries[key] else { return }
        guard let host, let port, !host.isEmpty else { return }
        mac.origin = "http://\(host):\(port)"
        entries[key] = mac
        publish()
    }

    private func publish() {
        hosts = entries.values
            .filter { !$0.origin.isEmpty }
            .sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    private static func prettyName(_ serviceName: String) -> String {
        let prefix = "dsh-mobile-"
        if serviceName.hasPrefix(prefix) {
            return String(serviceName.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: " ")
        }
        return serviceName
    }

    private static func describe(_ error: NWError) -> String {
        if case let .dns(code) = error {
            switch Int(code) {
            case kDNSServiceErr_PolicyDenied: return L10n.t("本地网络权限被拒绝")
            case kDNSServiceErr_NoAuth: return L10n.t("没有本地网络访问权限")
            default: break
            }
        }
        return error.localizedDescription
    }
}
