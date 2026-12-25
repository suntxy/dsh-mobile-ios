import Foundation

enum APIError: Error, LocalizedError, Equatable {
    case transport(String)
    case http(status: Int, code: String, message: String)
    case decoding(String)
    case unauthorized(String)

    var code: String {
        switch self {
        case .http(_, let code, _): return code
        case .transport: return "TRANSPORT"
        case .decoding: return "DECODING"
        case .unauthorized: return "UNAUTHORIZED"
        }
    }
    var status: Int {
        switch self {
        case .http(let status, _, _): return status
        case .unauthorized: return 401
        default: return 0
        }
    }
    var message: String {
        switch self {
        case .transport(let m): return m
        case .http(_, _, let message): return message
        case .decoding(let m): return m
        case .unauthorized(let m): return m
        }
    }
    var isUnauthorized: Bool { status == 401 }
    var isTransport: Bool { if case .transport = self { return true }; return false }
    var isNotFound: Bool { status == 404 }
    var isForbidden: Bool { status == 403 }
    var errorDescription: String? { message }
}

struct MeResponse: Codable { var me: Me }
struct SessionsListResponse: Codable {
    var sessions: [Session]
    var query: String?
    var count: Int?
    var host: HostInfo?
}
struct JobsRawResponse: Codable { var jobs: [JSONValue]? }
struct TerminalsRawResponse: Codable { var terminals: [JSONValue]? }

/// REST client for the dsh-mobile-gateway `/mobile-api/v1` API.
final class APIClient {
    private(set) var host: String
    private(set) var token: String?
    private let session: URLSession
    private let decoder = JSONDecoder()
    private let encoder = JSONEncoder()

    static let apiPrefix = "/mobile-api/v1"

    init(host: String = "", token: String? = nil) {
        self.host = APIClient.normalizeHost(host)
        self.token = token
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        // Plugin installs run the host's pnpm flow and can legitimately take minutes.
        cfg.timeoutIntervalForResource = 300
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .never
        self.session = URLSession(configuration: cfg)
    }

    /// Updates the active host and/or device token. When `host` is omitted the current host is
    /// kept. `token` is always applied: `nil` or an empty string clears the stored credential so
    /// a signed-out client can never reuse a stale token.
    func update(host: String? = nil, token: String? = nil) {
        if let host { self.host = APIClient.normalizeHost(host) }
        self.token = (token?.isEmpty == false) ? token : nil
    }

    /// Accepts "host:port", "https://host", "http://127.0.0.1:30800" and strips trailing slashes.
    static func normalizeHost(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if s.isEmpty { return s }
        if !s.contains("://") {
            let lower = s.lowercased()
            let isLocal = lower.hasPrefix("127.0.0.1") || lower.hasPrefix("localhost") || lower.hasPrefix("192.168.") || lower.hasPrefix("10.") || lower.hasPrefix("[::1]")
            s = (isLocal ? "http://" : "https://") + s
        }
        return s
    }

    private func buildURL(_ path: String, query: [String: String] = [:], overrideHost: String? = nil) -> URL? {
        let base = APIClient.normalizeHost(overrideHost ?? host)
        guard !base.isEmpty, var comps = URLComponents(string: base + APIClient.apiPrefix + path) else { return nil }
        if !query.isEmpty {
            comps.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return comps.url
    }

    private func makeRequest(_ method: String, url: URL, body: JSONValue? = nil, auth: Bool = true) throws -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("dsh-mobile-ios/0.4.22", forHTTPHeaderField: "User-Agent")
        if auth, let token, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            req.httpBody = try encoder.encode(body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return req
    }

    private func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let error as URLError {
            throw APIError.transport(APIClient.describe(error))
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw APIError.transport(L10n.t("无效的响应")) }
        if http.statusCode == 401 {
            let parsed = try? decoder.decode(ErrorEnvelope.self, from: data)
            throw APIError.unauthorized(parsed?.error?.message ?? L10n.t("设备未配对或令牌已失效"))
        }
        if http.statusCode >= 400 {
            let parsed = try? decoder.decode(ErrorEnvelope.self, from: data)
            let code = parsed?.error?.code ?? "HTTP_\(http.statusCode)"
            let message = parsed?.error?.message ?? L10n.f("请求失败（HTTP %@）", "\(http.statusCode)")
            throw APIError.http(status: http.statusCode, code: code, message: message)
        }
        return (data, http)
    }

    static func describe(_ error: URLError) -> String {
        switch error.code {
        case .cannotConnectToHost: return L10n.t("无法连接到主机（连接被拒绝，网关可能未启动）")
        case .cannotFindHost: return L10n.t("找不到主机（请检查地址或 Tailscale MagicDNS）")
        case .timedOut: return L10n.t("连接超时（主机可能已休眠或 Tailscale 未连接）")
        case .notConnectedToInternet: return L10n.t("设备没有网络连接")
        case .networkConnectionLost: return L10n.t("网络连接中断")
        case .dnsLookupFailed: return L10n.t("DNS 解析失败（Tailscale 是否已连接？）")
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
            return L10n.t("TLS 证书校验失败")
        case .appTransportSecurityRequiresSecureConnection: return L10n.t("系统阻止了明文连接（ATS）")
        default: return error.localizedDescription
        }
    }

    // MARK: - generic

    func request<T: Decodable>(_ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, as type: T.Type = T.self, auth: Bool = true, overrideHost: String? = nil, timeout: TimeInterval? = nil) async throws -> T {
        guard let url = buildURL(path, query: query, overrideHost: overrideHost.map { APIClient.normalizeHost($0) }) else {
            throw APIError.transport(L10n.t("无效的主机地址"))
        }
        var req = try makeRequest(method, url: url, body: body, auth: auth)
        if let timeout { req.timeoutInterval = timeout }
        let (data, _) = try await perform(req)
        if data.isEmpty, let empty = EmptyResponse() as? T { return empty }
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw APIError.decoding(L10n.f("响应解析失败：%@", "\(error.localizedDescription)"))
        }
    }

    func requestData(_ method: String, _ path: String, query: [String: String] = [:], body: JSONValue? = nil, accept: String = "*/*") async throws -> (Data, HTTPURLResponse) {
        guard let url = buildURL(path, query: query) else { throw APIError.transport(L10n.t("无效的主机地址")) }
        var req = try makeRequest(method, url: url, body: body)
        req.setValue(accept, forHTTPHeaderField: "Accept")
        return try await perform(req)
    }

    func requestText(_ path: String, query: [String: String] = [:]) async throws -> String {
        let (data, _) = try await requestData("GET", path, query: query, accept: "text/plain, text/markdown, */*")
        return String(data: data, encoding: .utf8) ?? ""
    }

    // MARK: - public (no auth)

    func health(host: String, timeout: TimeInterval? = 2.5) async throws -> HealthResponse {
        try await request("GET", "/health", as: HealthResponse.self, auth: false, overrideHost: host, timeout: timeout)
    }

    func pairComplete(host: String, code: String, deviceName: String, timeout: TimeInterval? = 4.0) async throws -> PairResult {
        let body: JSONValue = ["code": .string(code), "deviceName": .string(deviceName)]
        return try await request("POST", "/pair/complete", body: body, as: PairResult.self, auth: false, overrideHost: host, timeout: timeout)
    }

    // MARK: - me / devices

    func me(timeout: TimeInterval? = nil) async throws -> Me {
        // 网关 GET /me 直接返回未包装的 Me 对象（PATCH /me 才返回 { me: ... }）。
        // 用 MeResponse 解码会在冷启动 boot() 时失败，导致已配对设备重启后误报「无法连接主机」。
        try await request("GET", "/me", as: Me.self, timeout: timeout)
    }

    /// Probe an arbitrary candidate host without mutating the active `host`.
    func me(host: String, timeout: TimeInterval? = nil) async throws -> Me {
        try await request("GET", "/me", as: Me.self, overrideHost: host, timeout: timeout)
    }

    /// Upload this phone's LAN / Tailscale reachability probe results to the gateway.
    func reportChannels(body: JSONValue, timeout: TimeInterval? = 4.0) async throws -> ChannelReportResponse {
        try await request("POST", "/channel/report", body: body, as: ChannelReportResponse.self, timeout: timeout)
    }

    func renameMe(name: String) async throws -> Me {
        let res: MeResponse = try await request("PATCH", "/me", body: ["name": .string(name)])
        return res.me
    }

    func devices() async throws -> DevicesResponse {
        try await request("GET", "/devices")
    }

    func revokeDevice(deviceId: String) async throws -> SimpleOkResponse {
        try await request("POST", "/devices/revoke", body: ["deviceId": .string(deviceId)])
    }

    func overview() async throws -> Overview {
        try await request("GET", "/overview")
    }

    func models() async throws -> ModelCatalog {
        try await request("GET", "/models")
    }

    func workspaces() async throws -> WorkspacesResponse {
        try await request("GET", "/workspaces")
    }

    func commands(sessionId: String? = nil) async throws -> CommandsResponse {
        var q: [String: String] = [:]
        if let sessionId { q["session"] = sessionId }
        return try await request("GET", "/commands", query: q)
    }

    // MARK: - sessions

    func sessions(q: String = "", archived: Bool = false) async throws -> [Session] {
        var query: [String: String] = [:]
        if !q.isEmpty { query["q"] = q }
        if archived { query["archived"] = "1" }
        let res: SessionsListResponse = try await request("GET", "/sessions", query: query)
        return res.sessions
    }

    func createSession(text: String, workspaceId: String?, model: SessionModel?) async throws -> CreateSessionResponse {
        var body: [String: JSONValue] = ["text": .string(text)]
        if let workspaceId, !workspaceId.isEmpty { body["workspaceId"] = .string(workspaceId) }
        if let model {
            var m: [String: JSONValue] = ["provider": .string(model.provider), "model": .string(model.model)]
            if let effort = model.reasoningEffort { m["reasoningEffort"] = .string(effort) }
            body["model"] = .object(m)
        }
        return try await request("POST", "/sessions", body: .object(body), as: CreateSessionResponse.self)
    }

    func sessionDetail(_ sid: String) async throws -> SessionDetail {
        try await request("GET", "/sessions/\(escape(sid))")
    }

    func renameSession(_ sid: String, title: String) async throws -> Session {
        let res: RenameResponse = try await request("PATCH", "/sessions/\(escape(sid))", body: ["title": .string(title)])
        if let s = res.session { return s }
        throw APIError.decoding(L10n.t("重命名响应缺少 session"))
    }

    func archiveSession(_ sid: String, archived: Bool) async throws -> SimpleOkResponse {
        try await request("POST", "/sessions/\(escape(sid))/archive", body: ["archived": .bool(archived)])
    }

    func pinSession(_ sid: String, pinned: Bool) async throws -> SimpleOkResponse {
        try await request("POST", "/sessions/\(escape(sid))/pin", body: ["pinned": .bool(pinned)])
    }

    func input(_ sid: String, text: String, mode: String, attachments: [PendingAttachment] = []) async throws -> InputResponse {
        var body: [String: JSONValue] = ["text": .string(text), "mode": .string(mode)]
        if !attachments.isEmpty {
            body["attachments"] = .array(attachments.map { a in
                .object([
                    "kind": .string(a.isImage ? "image" : "file"),
                    "name": .string(a.name),
                    "mimeType": .string(a.mimeType),
                    "data": .string(a.data.base64EncodedString()),
                ])
            })
        }
        return try await request("POST", "/sessions/\(escape(sid))/input", body: .object(body))
    }

    func cancel(_ sid: String) async throws -> SimpleOkResponse {
        try await request("POST", "/sessions/\(escape(sid))/cancel", body: .object([:]))
    }

    func setMode(_ sid: String, policy: String) async throws -> ModeResponse {
        try await request("POST", "/sessions/\(escape(sid))/mode", body: ["policy": .string(policy)])
    }

    /// dsh's process-level permission preset catalog (same options as its composer selector).
    func permissionPresets() async throws -> PermissionCatalog {
        try await request("GET", "/permission-presets")
    }

    /// Switch this live session to another dsh permission preset (`/permission <preset>`).
    func setPermissionPreset(_ sid: String, preset: String) async throws -> PermissionPresetResponse {
        try await request("POST", "/sessions/\(escape(sid))/permission", body: ["preset": .string(preset)])
    }

    /// Host-wide default permission preset for future sessions (`permission.defaultPreset`).
    func setDefaultPermissionPreset(_ preset: String) async throws -> DefaultPermissionResponse {
        try await request("POST", "/settings/default-permission", body: ["preset": .string(preset)])
    }

    /// Host-wide default model for future sessions (`agent-default-model`).
    func setDefaultModel(provider: String, model: String, reasoningEffort: String? = nil) async throws -> DefaultModelResponse {
        var body: [String: JSONValue] = ["provider": .string(provider), "model": .string(model)]
        if let reasoningEffort, !reasoningEffort.isEmpty { body["reasoningEffort"] = .string(reasoningEffort) }
        return try await request("POST", "/settings/default-model", body: .object(body))
    }

    /// Change the model used by the next turn of a session (dsh model catalog selection).
    func setSessionModel(_ sid: String, provider: String, model: String, reasoningEffort: String? = nil) async throws -> SessionModelResponse {
        var body: [String: JSONValue] = ["provider": .string(provider), "model": .string(model)]
        if let reasoningEffort, !reasoningEffort.isEmpty { body["reasoningEffort"] = .string(reasoningEffort) }
        return try await request("POST", "/sessions/\(escape(sid))/model", body: .object(body), as: SessionModelResponse.self)
    }

    // MARK: - schedules

    func schedules() async throws -> ScheduleListResponse {
        try await request("GET", "/schedules", query: ["limit": "200"])
    }

    func scheduleResults(limit: Int = 100) async throws -> ScheduleResultsResponse {
        try await request("GET", "/schedules/results", query: ["limit": String(limit)])
    }

    func plugins() async throws -> PluginsResponse {
        try await request("GET", "/plugins", timeout: 20)
    }

    func setPluginEnabled(_ name: String, enabled: Bool) async throws -> PluginChangeEnvelope {
        try await request("POST", "/plugins/enabled", body: ["name": .string(name), "enabled": .bool(enabled)], timeout: 90)
    }

    func inspectPlugin(_ spec: String) async throws -> PluginInspectEnvelope {
        try await request("POST", "/plugins/inspect", body: ["spec": .string(spec)], timeout: 45)
    }

    func installPlugin(_ spec: String) async throws -> PluginChangeEnvelope {
        try await request("POST", "/plugins/install", body: ["spec": .string(spec)], timeout: 240)
    }

    func runSchedule(_ id: String) async throws -> ScheduleActionResponse {
        try await request("POST", "/schedules/\(escape(id))/run", body: .object([:]))
    }

    func setScheduleActive(_ id: String, active: Bool) async throws -> ScheduleActionResponse {
        try await request("POST", "/schedules/\(escape(id))/active", body: ["active": .bool(active)])
    }

    func createSchedule(_ payload: JSONValue) async throws -> ScheduleActionResponse {
        try await request("POST", "/schedules", body: payload)
    }

    func updateSchedule(_ id: String, payload: JSONValue) async throws -> ScheduleActionResponse {
        try await request("PATCH", "/schedules/\(escape(id))", body: payload)
    }

    func deleteSchedule(_ id: String) async throws -> SimpleOkResponse {
        try await request("DELETE", "/schedules/\(escape(id))")
    }

    /// Recently completed turns for notification catch-up / background refresh.
    func completionNotices(since: Double? = nil) async throws -> CompletionNoticesResponse {
        var q: [String: String] = [:]
        if let since { q["since"] = String(since) }
        return try await request("GET", "/notifications/completions", query: q)
    }

    func questions(_ sid: String) async throws -> QuestionsResponse {
        try await request("GET", "/sessions/\(escape(sid))/questions")
    }

    func answerQuestion(_ sid: String, qid: String, answers: [QuestionAnswer]) async throws -> SimpleOkResponse {
        let rows: [JSONValue] = answers.map { a in
            var obj: [String: JSONValue] = ["id": .string(a.id), "selected": .array(a.selected.map { .string($0) })]
            if let c = a.custom, !c.isEmpty { obj["custom"] = .string(c) }
            return .object(obj)
        }
        return try await request("POST", "/sessions/\(escape(sid))/questions/\(escape(qid))/answer", body: ["answers": .array(rows)])
    }

    func decide(_ sid: String, aid: String, decision: String) async throws -> DecideResponse {
        try await request("POST", "/sessions/\(escape(sid))/approvals/\(escape(aid))", body: ["decision": .string(decision)])
    }

    func events(_ sid: String, beforeSeq: Int? = nil, limit: Int = 200, turns: Int? = nil) async throws -> EventsPage {
        var q: [String: String] = ["limit": String(limit)]
        if let beforeSeq { q["beforeSeq"] = String(beforeSeq) }
        if let turns { q["turns"] = String(turns) }
        return try await request("GET", "/sessions/\(escape(sid))/events", query: q)
    }

    func results(_ sid: String) async throws -> [ResultSummary] {
        let res: ResultsResponse = try await request("GET", "/sessions/\(escape(sid))/results")
        return res.results
    }

    func resultContent(_ sid: String, rid: String, offset: Int = 0, limit: Int = 400) async throws -> ResultContent {
        try await request("GET", "/sessions/\(escape(sid))/results/\(escape(rid))", query: ["offset": String(offset), "limit": String(limit)])
    }

    func rawResultText(_ sid: String, rid: String) async throws -> String {
        try await requestText("/sessions/\(escape(sid))/results/\(escape(rid))", query: ["format": "raw"])
    }

    func artifacts(_ sid: String) async throws -> [ResultSummary] {
        let res: ArtifactsResponse = try await request("GET", "/sessions/\(escape(sid))/artifacts")
        return res.artifacts
    }

    func diffs(_ sid: String) async throws -> DiffsResponse {
        try await request("GET", "/sessions/\(escape(sid))/diffs")
    }

    func diffFile(_ sid: String, path: String) async throws -> FileDiff {
        try await request("GET", "/sessions/\(escape(sid))/diffs/file", query: ["path": path])
    }

    /// Per-turn changed-file summaries announced by dsh's `workspace/changes` events.
    func workspaceChanges(_ sid: String) async throws -> WorkspaceChangesResponse {
        try await request("GET", "/sessions/\(escape(sid))/changes")
    }

    /// Turn-start vs turn-end diff for one file listed in a `workspace/changes` summary.
    func workspaceChangeDiff(_ sid: String, seq: Int, index: Int) async throws -> WorkspaceFileDiff {
        try await request("GET", "/sessions/\(escape(sid))/changes/\(seq)/file/\(index)")
    }

    func exportMarkdown(_ sid: String) async throws -> String {
        try await requestText("/sessions/\(escape(sid))/export")
    }

    // MARK: - jobs / terminals

    func jobs(_ sid: String) async throws -> [JSONValue] {
        let res: JobsRawResponse = try await request("GET", "/sessions/\(escape(sid))/jobs")
        return res.jobs ?? []
    }

    func cancelJob(_ sid: String, jobId: String) async throws -> SimpleOkResponse {
        try await request("POST", "/sessions/\(escape(sid))/jobs/\(escape(jobId))/cancel", body: .object([:]))
    }

    func terminals(_ sid: String) async throws -> [JSONValue] {
        let res: TerminalsRawResponse = try await request("GET", "/sessions/\(escape(sid))/terminals")
        return res.terminals ?? []
    }

    func terminalOutput(_ sid: String, tid: String) async throws -> JSONValue {
        try await request("GET", "/sessions/\(escape(sid))/terminals/\(escape(tid))/output")
    }

    // MARK: - files

    private func fileQuery(_ sessionId: String?, _ path: String?, extra: [String: String] = [:]) -> [String: String] {
        var q: [String: String] = [:]
        if let sessionId, !sessionId.isEmpty { q["session"] = sessionId }
        if let path { q["path"] = path }
        for (k, v) in extra { q[k] = v }
        return q
    }

    func fileTree(sessionId: String?, path: String = "") async throws -> FileTree {
        try await request("GET", "/files/tree", query: fileQuery(sessionId, path))
    }

    func fileContent(sessionId: String?, path: String, offset: Int = 0, limit: Int = 400) async throws -> FileContent {
        try await request("GET", "/files/content", query: fileQuery(sessionId, path, extra: ["offset": String(offset), "limit": String(limit)]))
    }

    func fileStat(sessionId: String?, path: String) async throws -> RawFileInfo {
        let res: FileStatResponse = try await request("GET", "/files/stat", query: fileQuery(sessionId, path))
        return res.file
    }

    func fileRaw(sessionId: String?, path: String) async throws -> Data {
        let (data, _) = try await requestData("GET", "/files/raw", query: fileQuery(sessionId, path))
        return data
    }

    /// Raw file URL with the device token appended as `?token=` (the gateway accepts the token from
    /// the query string). Used by AVPlayer for Range-based streaming: AVFoundation issues its own
    /// `Range` / probe requests and cannot attach custom Authorization headers reliably.
    func fileRawURL(sessionId: String?, path: String) -> URL? {
        var q = fileQuery(sessionId, path)
        if let token, !token.isEmpty { q["token"] = token }
        return buildURL("/files/raw", query: q)
    }

    /// Downloads a raw file into memory while reporting byte progress (for capped image/PDF/HTML
    /// previews). When `maxBytes` is set and the payload exceeds it, throws `FileLimitExceeded`
    /// instead of buffering the whole file.
    func fileRawDownload(sessionId: String?, path: String, maxBytes: Int? = nil, onProgress: @escaping (DownloadProgress) -> Void) async throws -> Data {
        guard let url = buildURL("/files/raw", query: fileQuery(sessionId, path)) else {
            throw APIError.transport(L10n.t("无效的主机地址"))
        }
        var req = try makeRequest("GET", url: url)
        req.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return try await FileStreamDownloader(maxBytes: maxBytes).download(req, onProgress: onProgress)
    }

    /// Streams a raw file to a temporary file on disk (no full in-memory copy — safe for very large
    /// files when preparing the system share sheet) and returns the saved URL. Reports byte progress
    /// via `onProgress`. Temporary files are always cleaned up on failure.
    func fileDownloadToTemp(sessionId: String?, path: String, fileName: String, onProgress: ((DownloadProgress) -> Void)? = nil) async throws -> URL {
        guard let url = buildURL("/files/raw", query: fileQuery(sessionId, path)) else {
            throw APIError.transport(L10n.t("无效的主机地址"))
        }
        var req = try makeRequest("GET", url: url)
        req.timeoutInterval = 30
        let tmp: URL
        let response: URLResponse
        do {
            (tmp, response) = try await FileDiskDownloader().download(req) { p in onProgress?(p) }
        } catch let error as URLError {
            throw APIError.transport(APIClient.describe(error))
        } catch let error as APIError {
            throw error
        } catch {
            throw APIError.transport(error.localizedDescription)
        }
        var keep = false
        defer { if !keep { try? FileManager.default.removeItem(at: tmp) } }
        guard let http = response as? HTTPURLResponse else { throw APIError.transport(L10n.t("无效的响应")) }
        if http.statusCode >= 400 {
            let body = (try? Data(contentsOf: tmp)) ?? Data()
            let parsed = try? decoder.decode(ErrorEnvelope.self, from: body)
            if http.statusCode == 401 {
                throw APIError.unauthorized(parsed?.error?.message ?? L10n.t("设备未配对或令牌已失效"))
            }
            let code = parsed?.error?.code ?? "HTTP_\(http.statusCode)"
            let message = parsed?.error?.message ?? L10n.f("请求失败（HTTP %@）", "\(http.statusCode)")
            throw APIError.http(status: http.statusCode, code: code, message: message)
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-share", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(fileName.isEmpty ? "file.bin" : fileName)
        if FileManager.default.fileExists(atPath: dest.path) { try? FileManager.default.removeItem(at: dest) }
        try FileManager.default.moveItem(at: tmp, to: dest)
        keep = true
        return dest
    }

    private func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? s
    }
}
