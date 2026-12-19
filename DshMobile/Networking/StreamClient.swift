import Foundation

/// WebSocket client for `/mobile-api/v1/stream`.
/// - Runs all state mutations on the main thread.
/// - Reconnects with exponential backoff + jitter; hands out lifecycle callbacks.
final class StreamClient: NSObject, URLSessionWebSocketDelegate {
    enum State: Equatable {
        case idle
        case connecting
        case open
        case reconnecting(Int)
        case stopped
    }

    var onFrame: ((JSONValue) -> Void)?
    var onOpen: (() -> Void)?
    var onState: ((State) -> Void)?
    var onLatency: ((Int) -> Void)?
    var onClosed: ((Int, String) -> Void)?

    private(set) var state: State = .idle
    private var host = ""
    private var token = ""
    private var since: Int?
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var attempt = 0
    private var active = false
    private var reconnectScheduled = false
    private var hbTimer: Timer?
    private var lastActivity = Date()
    private var lastPingAt: Date?
    private var hbInterval: TimeInterval = 15
    private var deadAfter: TimeInterval = 45

    deinit {
        hbTimer?.invalidate()
        session?.invalidateAndCancel()
    }

    // MARK: - lifecycle

    func start(host: String, token: String, since: Int?) {
        stopInternal(notify: false)
        self.host = APIClient.normalizeHost(host)
        self.token = token
        self.since = since
        self.active = true
        self.attempt = 0
        self.reconnectScheduled = false
        openSocket()
    }

    func updateSince(_ value: Int) {
        if let since { self.since = max(since, value) } else { self.since = value }
    }

    func stop() {
        stopInternal(notify: true)
    }

    private func stopInternal(notify: Bool) {
        active = false
        reconnectScheduled = false
        hbTimer?.invalidate()
        hbTimer = nil
        task?.cancel(with: .normalClosure, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        if notify { setState(.stopped) } else { state = .idle }
    }

    private func setState(_ next: State) {
        state = next
        onState?(next)
    }

    private func wsURL() -> URL? {
        var base = host
        if base.hasPrefix("https://") {
            base = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            base = "ws://" + base.dropFirst("http://".count)
        }
        guard var comps = URLComponents(string: base + "/mobile-api/v1/stream") else { return nil }
        var items = [URLQueryItem(name: "token", value: token)]
        if let since { items.append(URLQueryItem(name: "since", value: String(since))) }
        comps.queryItems = items
        return comps.url
    }

    private func openSocket() {
        guard active else { return }
        guard let url = wsURL() else {
            active = false
            onClosed?(0, L10n.t("无效的主机地址"))
            setState(.stopped)
            return
        }
        let cfg = URLSessionConfiguration.default
        cfg.waitsForConnectivity = false
        cfg.timeoutIntervalForRequest = 20
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        session = s
        let t = s.webSocketTask(with: url)
        t.maximumMessageSize = 16 * 1024 * 1024
        task = t
        lastActivity = Date()
        lastPingAt = nil
        reconnectScheduled = false
        setState(attempt == 0 ? .connecting : .reconnecting(attempt))
        t.resume()
        receiveNext(t)
        scheduleHeartbeat()
    }

    private func scheduleHeartbeat() {
        hbTimer?.invalidate()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.heartbeatTick()
        }
        RunLoop.main.add(timer, forMode: .common)
        hbTimer = timer
    }

    private func heartbeatTick() {
        guard active, let t = task else { return }
        let now = Date()
        if now.timeIntervalSince(lastActivity) > deadAfter {
            // No traffic (not even server pings): assume a dead connection.
            hbTimer?.invalidate()
            hbTimer = nil
            t.cancel(with: .abnormalClosure, reason: nil)
            handleDisconnect(code: 0, reason: L10n.t("心跳超时"))
            return
        }
        if lastPingAt == nil || now.timeIntervalSince(lastPingAt!) >= hbInterval {
            lastPingAt = now
            let ms = Int(Date().timeIntervalSince1970 * 1000)
            send(.object(["type": .string("ping"), "ts": .number(Double(ms))]))
        }
    }

    // MARK: - send / receive

    func send(_ value: JSONValue) {
        guard let task, let data = try? JSONEncoder().encode(value), let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func receiveNext(_ t: URLSessionWebSocketTask) {
        t.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, self.task === t else { return }
                switch result {
                case .success(let message):
                    self.lastActivity = Date()
                    switch message {
                    case .string(let text):
                        if let v = JSONValue.from(text) { self.handleIncoming(v) }
                    case .data(let data):
                        if let v = try? JSONDecoder().decode(JSONValue.self, from: data) { self.handleIncoming(v) }
                    @unknown default:
                        break
                    }
                    self.receiveNext(t)
                case .failure(let error):
                    let status = (t.response as? HTTPURLResponse)?.statusCode
                    if status == 401 {
                        self.handleDisconnect(code: 401, reason: "unauthorized")
                    } else {
                        self.handleDisconnect(code: 0, reason: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func handleIncoming(_ v: JSONValue) {
        let type = v["type"]?.string ?? ""
        if type == "ping" {
            let ms = Int(Date().timeIntervalSince1970 * 1000)
            send(.object(["type": .string("pong"), "ts": .number(Double(ms))]))
            return
        }
        if type == "pong" {
            if let echo = v["echo"]?.double {
                let rtt = max(0, Int(Date().timeIntervalSince1970 * 1000 - echo))
                onLatency?(rtt)
            }
            return
        }
        if type == "hello" {
            if let ms = v["heartbeatMs"]?.double, ms >= 2000 {
                hbInterval = max(3, ms / 1000)
                deadAfter = max(12, hbInterval * 3)
            }
        }
        onFrame?(v)
    }

    // MARK: - disconnect handling

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard self.task === webSocketTask else { return }
        lastActivity = Date()
        lastPingAt = nil
        attempt = 0
        reconnectScheduled = false
        setState(.open)
        // Measure RTT immediately.
        let ms = Int(Date().timeIntervalSince1970 * 1000)
        send(.object(["type": .string("ping"), "ts": .number(Double(ms))]))
        onOpen?()
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        guard self.task === webSocketTask else { return }
        let text = reason.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        let code = closeCode.rawValue
        if code == 4001 || text.lowercased().contains("revoked") {
            active = false
            hbTimer?.invalidate()
            hbTimer = nil
            task = nil
            self.session?.invalidateAndCancel()
            self.session = nil
            setState(.stopped)
            onClosed?(4001, text.isEmpty ? "device revoked" : text)
            return
        }
        handleDisconnect(code: code, reason: text)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let wsTask = task as? URLSessionWebSocketTask, self.task === wsTask else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode
        if status == 401 {
            handleDisconnect(code: 401, reason: "unauthorized")
            return
        }
        // A normal close also lands here after didCloseWith; handleDisconnect is idempotent via `active`.
        handleDisconnect(code: 0, reason: error?.localizedDescription ?? "closed")
    }

    private func handleDisconnect(code: Int, reason: String) {
        guard active else { return }
        hbTimer?.invalidate()
        hbTimer = nil
        task = nil
        session?.invalidateAndCancel()
        session = nil
        if code == 401 {
            active = false
            setState(.stopped)
            onClosed?(401, "unauthorized")
            return
        }
        if code == 4001 {
            active = false
            setState(.stopped)
            onClosed?(4001, reason)
            return
        }
        guard !reconnectScheduled else { return }
        reconnectScheduled = true
        attempt += 1
        let current = attempt
        setState(.reconnecting(current))
        let base = min(5.0, 0.5 * pow(1.7, Double(current - 1)))
        let delay = base + Double.random(in: 0...0.25)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.active else { return }
            self.reconnectScheduled = false
            self.openSocket()
        }
    }
}
