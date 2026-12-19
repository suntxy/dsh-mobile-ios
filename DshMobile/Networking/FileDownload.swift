import Foundation

// MARK: - Download progress

/// Byte-level progress for a raw file download (`GET /files/raw`).
struct DownloadProgress: Equatable {
    var received: Int
    var total: Int?

    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(received) / Double(total)))
    }
}

// MARK: - In-app preview limits

enum LimitKind: String, Equatable {
    case image
    case pdf
    case html
    case text
    case media

    struct Info: Equatable {
        var kind: LimitKind
        var size: Int
        var mime: String
    }

    var label: String {
        switch self {
        case .image: return L10n.t("图片")
        case .pdf: return "PDF"
        case .html: return "HTML"
        case .text: return L10n.t("文本")
        case .media: return L10n.t("媒体")
        }
    }

    var icon: String {
        switch self {
        case .image: return "photo"
        case .pdf: return "doc.richtext"
        case .html: return "globe"
        case .text: return "doc.text"
        case .media: return "film"
        }
    }
}

/// Client-side caps for in-app previews. Images/PDF/HTML load fully into memory before rendering,
/// so they are capped and streamed with progress; anything above the cap falls back to sharing the
/// file (streamed to disk) or opening it on the computer.
enum PreviewLimits {
    static let defaultImage = 25 * 1024 * 1024
    static let defaultPDF = 32 * 1024 * 1024
    static let defaultHTML = 8 * 1024 * 1024
    /// Mirrors the gateway's `MAX_TEXT_BYTES`.
    static let textBytes = 4 * 1024 * 1024
    /// Streaming playback does not buffer the whole file; only guard against absurd sizes.
    static let mediaBytes = 2 * 1024 * 1024 * 1024

    /// UI tests pass `-uitest-preview-limit-kb <N>` to exercise the limit state with small fixtures.
    private static let overrideKB: Int? = {
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-uitest-preview-limit-kb"), i + 1 < args.count {
            return Int(args[i + 1])
        }
        return nil
    }()

    static var imageBytes: Int { overrideKB.map { max(1, $0) * 1024 } ?? defaultImage }
    static var pdfBytes: Int { overrideKB.map { max(1, $0) * 1024 } ?? defaultPDF }
    static var htmlBytes: Int { overrideKB.map { max(1, $0) * 1024 } ?? defaultHTML }

    static func bytes(for kind: LimitKind) -> Int {
        switch kind {
        case .image: return imageBytes
        case .pdf: return pdfBytes
        case .html: return htmlBytes
        case .text: return textBytes
        case .media: return mediaBytes
        }
    }

    static func sizeText(for kind: LimitKind) -> String {
        Fmt.bytes(bytes(for: kind))
    }
}

// MARK: - Streaming downloader (progress + cancellation + byte cap)

/// Thrown by `FileStreamDownloader` when the response exceeds `maxBytes`. The UI maps this to the
/// "file too large to preview in-app" state instead of buffering an unbounded payload in memory.
struct FileLimitExceeded: Error, Equatable {
    let maxBytes: Int
    let size: Int
}

/// Loads a raw file into memory while reporting byte progress. Used for images, PDFs and HTML
/// previews (all capped by `PreviewLimits`), so holding the result in memory is safe.
/// All mutable state is guarded by `lock`: URLSession delegate callbacks arrive on the session's
/// serial delegate queue while cancellation handlers run on arbitrary threads.
final class FileStreamDownloader: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private let maxBytes: Int?
    private var continuation: CheckedContinuation<Data, Error>?
    private var buffer = Data()
    private var expectedLength: Int?
    private var httpStatus: Int = 0
    private var onProgress: ((DownloadProgress) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var finished = false
    private var cancelled = false

    private static let maxErrorBodyBytes = 64 * 1024

    init(maxBytes: Int? = nil) {
        self.maxBytes = maxBytes
        super.init()
    }

    func download(_ request: URLRequest, onProgress: @escaping (DownloadProgress) -> Void) async throws -> Data {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 600
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .never
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.adriansunny.dshmobile.file-download"
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
        lock.lock()
        self.session = s
        self.onProgress = onProgress
        self.buffer = Data()
        self.expectedLength = nil
        self.httpStatus = 0
        self.finished = false
        self.cancelled = false
        lock.unlock()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
                lock.lock()
                self.continuation = cont
                if self.cancelled {
                    // Task was cancelled before the data task even started: never resume the task.
                    lock.unlock()
                    finish(.failure(APIError.transport(L10n.t("已取消"))))
                    return
                }
                let t = s.dataTask(with: request)
                self.task = t
                lock.unlock()
                t.resume()
            }
        } onCancel: {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            cancelled = true
            let t = task
            lock.unlock()
            t?.cancel()
        }
    }

    private func finish(_ result: Result<Data, Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let s = session
        session = nil
        onProgress = nil
        task = nil
        lock.unlock()
        s?.invalidateAndCancel()
        switch result {
        case .success(let data): cont?.resume(returning: data)
        case .failure(let error): cont?.resume(throwing: error)
        }
    }

    private func httpError(status: Int, body: Data) -> APIError {
        let parsed = try? JSONDecoder().decode(ErrorEnvelope.self, from: body)
        if status == 401 {
            return APIError.unauthorized(parsed?.error?.message ?? L10n.t("设备未配对或令牌已失效"))
        }
        let code = parsed?.error?.code ?? "HTTP_\(status)"
        let message = parsed?.error?.message ?? L10n.f("请求失败（HTTP %@）", "\(status)")
        return APIError.http(status: status, code: code, message: message)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        var limitError: FileLimitExceeded?
        var progress: DownloadProgress?
        var progressFn: ((DownloadProgress) -> Void)?
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            completionHandler(.cancel)
            return
        }
        if let http = response as? HTTPURLResponse {
            httpStatus = http.statusCode
            if http.statusCode < 400, let len = http.value(forHTTPHeaderField: "Content-Length").flatMap({ Int($0) }), len > 0 {
                expectedLength = len
            }
        }
        if httpStatus < 400, response.expectedContentLength > 0 {
            expectedLength = Int(response.expectedContentLength)
        }
        if httpStatus < 400 {
            if let maxBytes, let total = expectedLength, total > maxBytes {
                limitError = FileLimitExceeded(maxBytes: maxBytes, size: total)
            } else {
                progress = DownloadProgress(received: 0, total: expectedLength)
                progressFn = onProgress
            }
        }
        lock.unlock()
        if let limitError {
            // Content-Length already tells us the body is over the cap: abort before buffering.
            completionHandler(.cancel)
            finish(.failure(limitError))
            return
        }
        completionHandler(.allow)
        if let progress, let progressFn { progressFn(progress) }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var limitError: FileLimitExceeded?
        var progress: DownloadProgress?
        var progressFn: ((DownloadProgress) -> Void)?
        var taskToCancel: URLSessionDataTask?
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        guard httpStatus < 400 else {
            // Error body (small JSON envelope); cap it so a misbehaving proxy cannot blow memory.
            if buffer.count < Self.maxErrorBodyBytes { buffer.append(data.prefix(Self.maxErrorBodyBytes - buffer.count)) }
            lock.unlock()
            return
        }
        buffer.append(data)
        if let maxBytes, buffer.count > maxBytes {
            limitError = FileLimitExceeded(maxBytes: maxBytes, size: max(expectedLength ?? 0, buffer.count))
            taskToCancel = task
        } else {
            progress = DownloadProgress(received: buffer.count, total: expectedLength)
            progressFn = onProgress
        }
        lock.unlock()
        if let limitError {
            taskToCancel?.cancel()
            finish(.failure(limitError))
            return
        }
        if let progress, let progressFn { progressFn(progress) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        let status = httpStatus
        let expected = expectedLength
        let body = buffer
        let bodyCount = buffer.count
        let wasCancelled = cancelled
        lock.unlock()
        if let e = error as? URLError {
            if e.code == .cancelled {
                finish(.failure(APIError.transport(L10n.t("已取消"))))
            } else {
                finish(.failure(APIError.transport(APIClient.describe(e))))
            }
            return
        }
        if let error {
            finish(.failure(APIError.transport(error.localizedDescription)))
            return
        }
        if wasCancelled {
            finish(.failure(APIError.transport(L10n.t("已取消"))))
            return
        }
        if status >= 400 {
            finish(.failure(httpError(status: status, body: body)))
            return
        }
        if status == 0 {
            finish(.failure(APIError.transport(L10n.t("无效的响应"))))
            return
        }
        if let expected, bodyCount < expected {
            finish(.failure(APIError.transport(L10n.t("下载中断，请重试"))))
            return
        }
        finish(.success(body))
    }
}

// MARK: - Disk downloader (share preparation, progress + cancellation)

/// Streams a raw file straight to a staged temporary file while reporting byte progress. Used when
/// preparing the system share sheet for large media/archives (no full in-memory copy).
final class FileDiskDownloader: NSObject, URLSessionDownloadDelegate {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?
    private var onProgress: ((DownloadProgress) -> Void)?
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var stagedURL: URL?
    private var stageError: Error?
    private var finished = false
    private var cancelled = false

    func download(_ request: URLRequest, onProgress: @escaping (DownloadProgress) -> Void) async throws -> (URL, URLResponse) {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        cfg.timeoutIntervalForResource = 1800
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpCookieAcceptPolicy = .never
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.name = "com.adriansunny.dshmobile.file-share"
        let s = URLSession(configuration: cfg, delegate: self, delegateQueue: queue)
        lock.lock()
        self.session = s
        self.onProgress = onProgress
        self.stagedURL = nil
        self.stageError = nil
        self.finished = false
        self.cancelled = false
        lock.unlock()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(URL, URLResponse), Error>) in
                lock.lock()
                self.continuation = cont
                if self.cancelled {
                    lock.unlock()
                    finish(.failure(URLError(.cancelled)))
                    return
                }
                let t = s.downloadTask(with: request)
                self.task = t
                lock.unlock()
                t.resume()
            }
        } onCancel: {
            lock.lock()
            if finished {
                lock.unlock()
                return
            }
            cancelled = true
            let t = task
            lock.unlock()
            t?.cancel()
        }
    }

    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        lock.lock()
        guard !finished else {
            lock.unlock()
            return
        }
        finished = true
        let cont = continuation
        continuation = nil
        let s = session
        session = nil
        onProgress = nil
        task = nil
        var leftover: URL?
        switch result {
        case .success:
            stagedURL = nil
        case .failure:
            leftover = stagedURL
            stagedURL = nil
        }
        lock.unlock()
        s?.finishTasksAndInvalidate()
        if let leftover { try? FileManager.default.removeItem(at: leftover) }
        cont?.resume(with: result)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        let total: Int? = totalBytesExpectedToWrite > 0 ? Int(totalBytesExpectedToWrite) : nil
        let fn = onProgress
        lock.unlock()
        fn?(DownloadProgress(received: Int(totalBytesWritten), total: total))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // `location` is deleted as soon as this method returns — move it synchronously.
        let staged = FileManager.default.temporaryDirectory.appendingPathComponent("dsh-dl-\(UUID().uuidString)")
        lock.lock()
        if finished || cancelled {
            lock.unlock()
            return
        }
        lock.unlock()
        do {
            try FileManager.default.moveItem(at: location, to: staged)
            lock.lock()
            stagedURL = staged
            lock.unlock()
        } catch {
            lock.lock()
            stageError = error
            lock.unlock()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        if finished {
            lock.unlock()
            return
        }
        let staged = stagedURL
        let stageErr = stageError
        let wasCancelled = cancelled
        lock.unlock()
        if wasCancelled {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            finish(.failure(URLError(.cancelled)))
            return
        }
        if let error {
            if let staged { try? FileManager.default.removeItem(at: staged) }
            finish(.failure(error))
            return
        }
        if let stageErr {
            finish(.failure(stageErr))
            return
        }
        guard let staged, let response = task.response else {
            finish(.failure(APIError.transport(L10n.t("无效的响应"))))
            return
        }
        finish(.success((staged, response)))
    }
}
