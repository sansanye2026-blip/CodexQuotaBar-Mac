import Foundation
import Darwin
import SystemConfiguration

/// Only Codex reads its credentials. The widget compares filesystem metadata
/// before/after an RPC so a different login cannot inherit the previous helper.
private struct LoginStamp: Equatable {
    let inode: UInt64
    let seconds: Int
    let nanos: Int
    private static let path: String = {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap {
            $0.isEmpty ? nil : URL(fileURLWithPath: $0)
        } ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        return home.appendingPathComponent("auth.json").path
    }()
    static func current() -> LoginStamp? {
        // stat follows symlink changes on every poll. Only the path is cached.
        var metadata = stat()
        guard stat(path, &metadata) == 0 else { return nil }
        return LoginStamp(inode: metadata.st_ino, seconds: metadata.st_mtimespec.tv_sec,
                          nanos: metadata.st_mtimespec.tv_nsec)
    }
}

final class AppServer {
    private let queue = DispatchQueue(label: "local.codexQuota.rpc", qos: .utility, autoreleaseFrequency: .workItem)
    private var process: Process?
    private var input: FileHandle?
    private var reader: DispatchSourceRead?
    private var watchdog: DispatchSourceTimer?
    private var buffer = Data()
    private var initialized = false
    private var nextID = 10
    private var activeRequest: Int?
    private var omitCreditDetails = true
    private var generation = UUID()
    private var pendingDelivery: DispatchWorkItem?
    private var launchedAt: TimeInterval = 0
    private let proxyRoute: () -> String?
    private var route: String?
    private var login: LoginStamp?
    private enum Attempt { case fresh, reused, recovery }
    private var attempt: Attempt = .fresh
    private var clearOnFailure = false
    private var lastSuccess: Date?
    private var lastReset: Date?
    var binaryPath: () -> String? = { nil }
    var onResult: (Result<QuotaSnapshot, Error>) -> Void = { _ in }

    init(proxyRoute: (() -> String?)? = nil) {
        self.proxyRoute = proxyRoute ?? Self.systemProxy
    }

    struct Failure: LocalizedError {
        let text: String
        var clearSnapshot = false
        var errorDescription: String? { text }
    }

    func refresh(manual: Bool = false) {
        queue.async { self.request(manual: manual) }
    }
    func stop() { queue.sync { cleanup() } }
    func restart() {
        queue.async {
            self.clearOnFailure = true
            self.start()
        }
    }

    private func request(manual: Bool) {
        let age = ProcessInfo.processInfo.systemUptime - launchedAt
        let changed = login != LoginStamp.current()
        if changed { clearOnFailure = true }
        if process?.isRunning != true || changed || route != proxyRoute() {
            start()
            return
        }
        // Coalesce simultaneous timer, wake and user events. A manual retry
        // always replaces a previously used session, including its auth state.
        if activeRequest != nil || !initialized {
            if manual && age >= 4 { start() }
            return
        }
        // Bound reuse even where Codex keeps credentials only in the keychain.
        if manual || age >= (login == nil ? 900 : 7200) {
            start()
        } else {
            attempt = .reused
            readQuota()
        }
    }

    private static func systemProxy() -> String? {
        guard let settings = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return nil }
        for kind in ["HTTPS", "HTTP"] where (settings[kind + "Enable"] as? NSNumber)?.boolValue == true {
            guard let host = settings[kind + "Proxy"] as? String,
                  ["127.0.0.1", "localhost", "::1"].contains(host),
                  let port = settings[kind + "Port"] as? Int, (1...65535).contains(port) else { continue }
            return "http://\(host == "::1" ? "[::1]" : host):\(port)"
        }
        return nil
    }

    private func start(retrying: Bool = false) {
        cleanup()
        attempt = retrying ? .recovery : .fresh
        omitCreditDetails = true
        guard let path = binaryPath(), FileManager.default.isExecutableFile(atPath: path) else {
            fail("未找到 Codex，请先安装并登录 Codex", clear: true)
            return
        }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        let session = generation
        p.executableURL = URL(fileURLWithPath: path)
        p.qualityOfService = .utility
        p.arguments = ["app-server", "--listen", "stdio://"]
        p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        var environment = ProcessInfo.processInfo.environment
        // Only one RPC is in flight. Avoid a separate async worker stack for
        // every CPU core in the dedicated helper. The user's Codex is unaffected.
        if environment["TOKIO_WORKER_THREADS"] == nil { environment["TOKIO_WORKER_THREADS"] = "2" }
        login = LoginStamp.current()
        route = proxyRoute()
        if let route = route {
            environment["HTTPS_PROXY"] = route
            environment["https_proxy"] = route
        }
        let paths = [URL(fileURLWithPath: path).deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin", environment["PATH"] ?? ""]
        environment["PATH"] = paths.joined(separator: ":")
        p.environment = environment
        p.standardInput = stdin
        p.standardOutput = stdout
        p.standardError = FileHandle.nullDevice
        defer {
            try? stdin.fileHandleForReading.close()
            try? stdout.fileHandleForWriting.close()
        }
        input = stdin.fileHandleForWriting
        if let fd = input?.fileDescriptor { _ = fcntl(fd, F_SETNOSIGPIPE, 1) }
        process = p
        launchedAt = ProcessInfo.processInfo.systemUptime

        // Serialize reads and cancellation. Closing only in the cancel handler
        // avoids racing a pending read when rapidly replacing the helper.
        let output = stdout.fileHandleForReading, fd = output.fileDescriptor
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setCancelHandler { try? output.close() }
        source.setEventHandler { [weak self] in
            guard let self = self, self.generation == session else { return }
            var bytes = [UInt8](repeating: 0, count: 16_384)
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count > 0 {
                self.receive(Data(bytes.prefix(count)))
            } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                if self.activeRequest != nil || !self.initialized {
                    self.recover("Codex 额度连接已断开，将自动重试")
                } else {
                    self.cleanup(cancelDelivery: false)
                }
            }
        }
        reader = source
        source.resume()
        do {
            try p.run()
            try send(["id": 1, "method": "initialize", "params": [
                "clientInfo": ["name": "codex_quota_bar", "title": "Codex Quota Bar",
                               "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"]
            ]])
            armTimeout(seconds: 8, requestID: nil)
        } catch {
            fail("无法启动 Codex，请在菜单里重新选择 Codex 程序")
        }
    }
    // Disarming on a reply prevents a second wake 8/12 seconds after every
    // successful read. A late callback still cannot affect a new session.
    private func armTimeout(seconds: Int, requestID: Int?) {
        watchdog?.cancel()
        let session = generation
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in
            guard let self, self.generation == session else { return }
            if let requestID, self.activeRequest == requestID {
                self.recover("额度读取超时，将自动重试")
            } else if requestID == nil && !self.initialized {
                self.fail("连接超时，将自动重试")
            }
        }
        timer.schedule(deadline: .now() + .seconds(seconds))
        watchdog = timer
        timer.resume()
    }

    private func send(_ object: [String: Any]) throws {
        guard let input = input else { throw Failure(text: "连接已关闭") }
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(10)
        try input.write(contentsOf: data)
    }
    private func readQuota() {
        let id = nextID; nextID += 1
        activeRequest = id
        var rpc: [String: Any] = ["id": id, "method": "account/rateLimits/read"]
        // The widget only needs usage windows. Current Codex supports skipping
        // its separate lookup for reset-credit details during background polls.
        if omitCreditDetails { rpc["params"] = ["excludeResetCreditDetails": true] }
        do { try send(rpc) }
        catch { recover("额度连接失败，将自动重试"); return }
        armTimeout(seconds: 12, requestID: id)
    }
    private func receive(_ data: Data) {
        buffer.append(data)
        guard buffer.count < 2_000_000 else { fail("额度响应异常，将自动重试"); return }
        while let newline = buffer.firstIndex(of: 10) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            if json["id"] != nil && json["method"] != nil {
                // This read-only client cannot handle server-initiated auth or tool requests.
                try? send(["id": json["id"]!, "error": ["code": -32601, "message": "Read-only quota client"]])
            } else if let id = json["id"] as? Int, id == 1, !initialized {
                guard json["error"] == nil else { fail("Codex 初始化失败，请更新 Codex"); return }
                do { try send(["method": "initialized", "params": [:] as [String: Any]]) }
                catch { fail("Codex 初始化失败"); return }
                initialized = true
                readQuota()
            } else if let id = json["id"] as? Int, id == activeRequest {
                watchdog?.cancel(); watchdog = nil
                activeRequest = nil
                handleReply(json)
            } else if json["method"] as? String == "account/updated", initialized {
                let reason = (json["params"] as? [String: Any])?["reason"] as? String
                // Routing discovery explicitly refers to the same owner.
                guard reason != "workspaceRoutingReady" else { continue }
                clearOnFailure = true
                if activeRequest != nil {
                    // An account change may be keychain-only. Discard any
                    // pending reply even when no auth file metadata changed.
                    recover("登录状态发生变化，将自动重试", clear: true, contextChanged: true)
                    return
                }
                request(manual: false)
            }
            // A rateLimits/updated push can contain a partial bucket or a
            // previous account. Only a matching read reply advances fetchedAt.
        }
    }

    private func handleReply(_ json: [String: Any]) {
        guard login == LoginStamp.current() else {
            recover("登录状态发生变化，将自动重试", clear: true, contextChanged: true)
            return
        }
        guard route == proxyRoute() else {
            recover("代理已切换，将自动重试", contextChanged: true)
            return
        }
        if let error = json["error"] as? [String: Any] {
            if omitCreditDetails && (error["code"] as? Int) == -32602 {
                // Older servers reject params altogether. Retry once and keep
                // their legacy request shape for the remainder of the session.
                omitCreditDetails = false
                readQuota()
                return
            }
            let text = (error["message"] as? String ?? "").lowercased()
            if ["unauthorized", "not signed in", "not logged in", "authentication required", "401", "token expired", "token has expired"].contains(where: text.contains) {
                recover("请先在 Codex 登录 ChatGPT 账号，再刷新", clear: true)
            } else if text.contains("timeout") || text.contains("timed out") || text.contains("connection") || text.contains("sending request") {
                recover("额度请求未连通，请检查代理后重试")
            } else {
                fail("暂时无法读取额度，将自动重试")
            }
            return
        }
        guard let result = json["result"] as? [String: Any], let snapshot = QuotaSnapshot.parse(result) else {
            fail("当前账号未返回 Codex 额度数据", clear: true)
            return
        }
        guard let fresh = snapshot.validated() else {
            recover("服务尚未返回本周期额度，将自动重试", clear: true)
            return
        }
        clearOnFailure = false
        lastSuccess = fresh.fetchedAt
        lastReset = fresh.preferred?.resetsAt
        publish(.success(fresh))
    }

    private func recover(_ message: String, clear: Bool = false, contextChanged: Bool = false) {
        clearOnFailure = clearOnFailure || clear
        // Reconnect once for stale sessions. When offline, do not repeatedly
        // spawn a second helper if a brand-new process already failed.
        if attempt == .reused || (attempt == .fresh && contextChanged) {
            start(retrying: true)
        } else {
            fail(message)
        }
    }
    private func publish(_ result: Result<QuotaSnapshot, Error>) {
        pendingDelivery?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.onResult(result) }
        pendingDelivery = item
        DispatchQueue.main.async(execute: item)
    }
    private func fail(_ message: String, clear: Bool = false) {
        let tooOld = lastSuccess.map { Date().timeIntervalSince($0) >= 300 } ?? true
        let expired = lastReset.map { $0 <= Date() } ?? false
        cleanup()
        publish(.failure(Failure(text: message, clearSnapshot: clear || clearOnFailure || tooOld || expired)))
    }
    private func cleanup(cancelDelivery: Bool = true) {
        generation = UUID()
        watchdog?.cancel(); watchdog = nil
        if cancelDelivery { pendingDelivery?.cancel(); pendingDelivery = nil }
        reader?.cancel()
        reader = nil
        try? input?.close()
        if let p = process, p.isRunning {
            p.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                if p.isRunning { kill(p.processIdentifier, SIGKILL) }
            }
        }
        process = nil; input = nil
        buffer.removeAll(); initialized = false; activeRequest = nil
    }
}
