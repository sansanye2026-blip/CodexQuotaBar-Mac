import Foundation
import AppKit
import SystemConfiguration
import Network

// Connectivity is deliberately separate from traffic accounting. Probe traffic
// belongs to this helper and must never be added to Codex's byte totals.
enum ServiceState: String { case reachable, restricted, unavailable, unknown }
struct ServiceCheck {
    var name: String
    var state: ServiceState
    var detail: String
    var milliseconds: Int? = nil
    var text: String {
        let value: String
        switch state {
        case .reachable: value = "可达"
        case .restricted: value = "访问受限"
        case .unavailable: value = "未连接"
        case .unknown: value = "待检测"
        }
        return name + "：" + value + (milliseconds.map { " · \($0) ms" } ?? "") + "（" + detail + "）"
    }
}
struct ConnectivitySnapshot {
    var checks: [ServiceCheck] = []
    var checkedAt: Date?
    var checking = false
    var route = "跟随系统网络"
    var state: ServiceState {
        guard let checkedAt, (0..<240).contains(Date().timeIntervalSince(checkedAt)), !checks.isEmpty else { return .unknown }
        if checks.allSatisfy({ $0.state == .reachable }) { return .reachable }
        if checks.allSatisfy({ $0.state == .unavailable }) { return .unavailable }
        return .restricted
    }
    var label: String {
        if checking { return "OpenAI 检测中" }
        switch state {
        case .reachable: return "OpenAI 可达"
        case .restricted: return "OpenAI 受限"
        case .unavailable: return "OpenAI 未连接"
        case .unknown: return "OpenAI 待检测"
        }
    }
    private static let checkTime: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    var tooltip: String {
        var rows = [label + " · " + route] + checks.map { $0.text }
        if let date = checkedAt {
            rows.append("检测于 " + Self.checkTime.string(from: date))
        }
        rows.append("仅验证服务连通性，不代表账号额度或每条对话均能成功。点击底部状态立即重测。")
        return rows.joined(separator: "\n")
    }
}

enum ConnectivityPolicy {
    static func classify(name: String, response: HTTPURLResponse?, data: Data, error: Error?, elapsed: TimeInterval) -> ServiceCheck {
        let ms = Int(max(0, elapsed * 1000))
        if let error = error as NSError? {
            let text: String
            switch error.code {
            case NSURLErrorTimedOut: text = "连接超时，请检查代理"
            case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: text = "域名解析失败"
            case NSURLErrorNotConnectedToInternet: text = "网络已断开"
            case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid: text = "TLS 验证失败"
            default: text = elapsed >= 5.5 ? "连接超时，请检查代理" : "无法建立服务连接"
            }
            return ServiceCheck(name: name, state: .unavailable, detail: text)
        }
        guard let response = response, response.url?.scheme == "https" else {
            return ServiceCheck(name: name, state: .unavailable, detail: "无有效 HTTPS 响应")
        }
        let code = response.statusCode
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // Authentication errors from the service prove a round trip, not a valid login.
        // A proxy authentication page, Cloudflare challenge, captive portal or redirect
        // must not be presented as a successful OpenAI connection.
        let authError = ["error", "detail", "message"].contains { key in
            if let text = json?[key] as? String { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            return (json?[key] as? [String: Any])?.isEmpty == false
        }
        let validBody = json?["data"] is [Any] || json?["rate_limit"] is [String: Any] || json?["rate_limits"] is [String: Any]
        let valid = (code == 401 && authError) || ((200...299).contains(code) && validBody && !authError)
        if valid { return ServiceCheck(name: name, state: .reachable, detail: code == 401 ? "服务已响应，未发送登录凭据" : "服务已响应", milliseconds: ms) }
        let description: String
        if code == 403 { description = "HTTP 403 · 节点或访问校验受限" }
        else if code == 407 { description = "代理要求认证" }
        else if code == 429 { description = "HTTP 429 · 请求受限" }
        else if (500...599).contains(code) { description = "HTTP \(code) · 服务或代理异常" }
        else { description = "HTTP \(code) · 未确认服务可用" }
        return ServiceCheck(name: name, state: .restricted, detail: description, milliseconds: ms)
    }
}

// Use a single ephemeral session per probe pair. Never carry a working TLS
// connection into the next check: a disabled proxy must still be detected.
private final class ConnectivityRequest: NSObject, URLSessionDataDelegate {
    private static let targets = [
        ("Codex / ChatGPT", URL(string: "https://chatgpt.com/backend-api/wham/usage")!),
        ("OpenAI API", URL(string: "https://api.openai.com/v1/models")!)
    ]
    private final class Target {
        let name: String
        let host: String
        var response: HTTPURLResponse?
        var body = Data()
        var rejected = false
        var result: ServiceCheck?
        init(name: String, host: String) { self.name = name; self.host = host }
    }
    private var session: URLSession?
    private let began = ProcessInfo.processInfo.systemUptime
    private var probes: [Int: Target] = [:]
    private let completion: ([ServiceCheck]) -> Void

    init(proxies: [String: Any], completion: @escaping ([ServiceCheck]) -> Void) {
        self.completion = completion
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = proxies
        config.timeoutIntervalForRequest = 6; config.timeoutIntervalForResource = 8
        config.waitsForConnectivity = false
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        let client = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        session = client
        // Register both tasks before callbacks can reach the serial delegate.
        let tasks = Self.targets.map { name, url in
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("CodexQuotaBar connectivity", forHTTPHeaderField: "User-Agent")
            let task = client.dataTask(with: request)
            probes[task.taskIdentifier] = Target(name: name, host: url.host!)
            return task
        }
        tasks.forEach { $0.resume() }
    }
    func cancel() { session?.invalidateAndCancel(); session = nil }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        probes[task.taskIdentifier]?.rejected = true
        completionHandler(nil)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let probe = probes[dataTask.taskIdentifier] else { completionHandler(.cancel); return }
        probe.response = response as? HTTPURLResponse
        guard response.url?.host == probe.host, response.url?.scheme == "https", response.expectedContentLength <= 8192 else {
            probe.rejected = true; completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let probe = probes[dataTask.taskIdentifier] else { return }
        if probe.body.count + data.count > 8192 { probe.rejected = true; dataTask.cancel() }
        else { probe.body.append(data) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let probe = probes[task.taskIdentifier] else { return }
        probe.result = probe.rejected
            ? ServiceCheck(name: probe.name, state: .restricted, detail: "访问校验或异常响应，未确认连通")
            : ConnectivityPolicy.classify(name: probe.name, response: probe.response, data: probe.body,
                                          error: error, elapsed: ProcessInfo.processInfo.systemUptime - began)
        guard probes.values.allSatisfy({ $0.result != nil }) else { return }
        let checks = probes.keys.sorted().compactMap { probes[$0]?.result }
        session.finishTasksAndInvalidate()
        DispatchQueue.main.async { [self] in self.session = nil; completion(checks) }
    }
}

// All mutable state is confined to the main queue. No polling child processes,
// no credentials, no model requests and no continuous animation.
final class ConnectivityMonitor {
    private var snapshot = ConnectivitySnapshot()
    private var timer: Timer?
    private var debounce: DispatchWorkItem?
    private var request: ConnectivityRequest?
    private var pathMonitor: NWPathMonitor?
    private var store: SCDynamicStore?
    private var pathFingerprint: String?
    private var generation = UUID()
    private var active = true
    private var suspended = false
    private var stopped = false
    var onUpdate: (ConnectivitySnapshot) -> Void = { _ in }
    var onNetworkChange: () -> Void = {}
    // Isolated negative-path tests; never persisted or used by the GUI.
    var testProxies: [String: Any]?
    func start() {
        guard pathMonitor == nil else { return }
        stopped = false
        var context = SCDynamicStoreContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        store = SCDynamicStoreCreate(nil, "CodexQuotaConnectivity" as CFString, { _, _, info in
            guard let info = info else { return }
            Unmanaged<ConnectivityMonitor>.fromOpaque(info).takeUnretainedValue().networkChanged()
        }, &context)
        if let store = store {
            SCDynamicStoreSetNotificationKeys(store, ["State:/Network/Global/Proxies"] as CFArray, nil)
            SCDynamicStoreSetDispatchQueue(store, .main)
        }
        let monitor = NWPathMonitor(); pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let fingerprint = "\(path.status)-\(path.availableInterfaces.map { $0.name }.sorted().joined(separator: ","))"
            DispatchQueue.main.async {
                guard let self = self else { return }
                if let previous = self.pathFingerprint, previous != fingerprint { self.networkChanged() }
                self.pathFingerprint = fingerprint
            }
        }
        monitor.start(queue: DispatchQueue(label: "local.codexQuota.path", qos: .utility))
        check()
    }
    func stop() {
        stopped = true; timer?.invalidate(); timer = nil; debounce?.cancel(); debounce = nil
        generation = UUID(); request?.cancel(); request = nil
        pathMonitor?.cancel(); pathMonitor = nil
        if let store = store { SCDynamicStoreSetDispatchQueue(store, nil) }; store = nil
    }
    func setActive(_ value: Bool) {
        guard active != value else { return }; active = value
        if !snapshot.checking { schedule() }
    }
    func suspend(_ value: Bool) {
        suspended = value
        if value {
            timer?.invalidate(); timer = nil; debounce?.cancel(); generation = UUID()
            request?.cancel(); request = nil
            snapshot.checking = false; snapshot.checkedAt = nil
        } else { check() }
    }
    private func networkChanged() {
        guard !suspended, !stopped else { return }
        generation = UUID(); request?.cancel(); request = nil
        timer?.invalidate(); snapshot.checkedAt = nil; snapshot.checks = []; snapshot.checking = true
        onUpdate(snapshot)
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.suspended, !self.stopped else { return }
            self.debounce = nil
            self.onNetworkChange()
            self.check(force: true)
        }
        debounce = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }
    func check(force: Bool = false) {
        guard !suspended, !stopped, force || !snapshot.checking else { return }
        timer?.invalidate(); timer = nil
        generation = UUID(); let token = generation
        request?.cancel(); request = nil
        let proxies = testProxies ?? (SCDynamicStoreCopyProxies(nil) as? [String: Any] ?? [:])
        let enabled = (proxies["HTTPSEnable"] as? NSNumber)?.boolValue == true
        snapshot.route = enabled ? "系统代理 " + (proxies["HTTPSProxy"] as? String ?? "") + ":" + String(proxies["HTTPSPort"] as? Int ?? 0) : "系统网络 / TUN"
        snapshot.checking = true; snapshot.checkedAt = nil; snapshot.checks = []
        onUpdate(snapshot)
        request = ConnectivityRequest(proxies: proxies) { [weak self] results in
            guard let self = self, !self.stopped, !self.suspended, self.generation == token else { return }
            self.request = nil
            self.snapshot.checks = results
            self.snapshot.checkedAt = Date(); self.snapshot.checking = false
            self.onUpdate(self.snapshot); self.schedule()
        }
    }
    private func schedule() {
        timer?.invalidate()
        guard !suspended, !stopped else { return }
        // Switching apps used to restart the interval on each focus change.
        // The next deadline belongs to the last completed check.
        let interval: TimeInterval = active ? 30 : 180
        let age = snapshot.checkedAt.map { Date().timeIntervalSince($0) } ?? interval
        guard (0..<interval).contains(age) else { check(); return }
        let next = Timer(timeInterval: interval - age, repeats: false) { [weak self] _ in self?.check() }
        next.tolerance = active ? 3 : 20
        timer = next
        RunLoop.main.add(next, forMode: .common)
    }
}

func connectivitySelfTests() {
    func check(_ code: Int, _ body: String, error: Error? = nil) -> ServiceState {
        let response = HTTPURLResponse(url: URL(string: "https://api.openai.com/v1/models")!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!
        return ConnectivityPolicy.classify(name: "Test", response: response, data: Data(body.utf8), error: error, elapsed: 0.1).state
    }
    precondition(check(401, "{\"error\":{\"message\":\"Missing bearer authentication\"}}") == .reachable)
    precondition(check(200, "{\"data\":[]}") == .reachable)
    for code in [200, 401, 403, 407, 429, 500, 502, 302] { precondition(check(code, "<html>Login</html>") != .reachable) }
    precondition(check(403, "{\"error\":\"unsupported_country\"}") == .restricted)
    precondition(check(401, "{}") != .reachable)
    precondition(check(401, "{\"error\":null}") != .reachable)
    precondition(check(200, "{}") != .reachable)
    precondition(check(200, "{\"error\":\"proxy denied\"}") != .reachable)
    precondition(check(200, "{\"rate_limit\":{}}") == .reachable)
    precondition(check(200, "{}", error: URLError(.timedOut)) == .unavailable)
    let good = ServiceCheck(name: "a", state: .reachable, detail: "test")
    let bad = ServiceCheck(name: "b", state: .unavailable, detail: "test")
    precondition(ConnectivitySnapshot(checks: [good, good], checkedAt: Date()).state == .reachable)
    precondition(ConnectivitySnapshot(checks: [good, bad], checkedAt: Date()).state == .restricted)
    precondition(ConnectivitySnapshot(checks: [bad, bad], checkedAt: Date()).state == .unavailable)
    precondition(ConnectivitySnapshot(checks: [good, good], checkedAt: Date().addingTimeInterval(-241)).state == .unknown)
    precondition(ConnectivitySnapshot(checks: [good, good], checkedAt: Date().addingTimeInterval(241)).state == .unknown)
    print("PASS: connectivity authentication response, restrictions, timeout, partial and stale states")
}
