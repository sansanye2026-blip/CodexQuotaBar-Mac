import Foundation
import AppKit
import SystemConfiguration
import Darwin

struct ByteTotals: Codable {
    var received: UInt64 = 0
    var sent: UInt64 = 0
    private static func sum(_ lhs: UInt64, _ rhs: UInt64) -> UInt64 {
        let (value, overflow) = lhs.addingReportingOverflow(rhs)
        return overflow ? .max : value
    }
    var total: UInt64 { Self.sum(received, sent) }
    mutating func add(_ other: ByteTotals) {
        received = Self.sum(received, other.received)
        sent = Self.sum(sent, other.sent)
    }
    static func format(_ value: UInt64) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var n = Double(value), i = 0
        while n >= 1000 && i < units.count - 1 { n /= 1000; i += 1 }
        return i == 0 ? "\(value) B" : String(format: n >= 100 ? "%.0f %@" : "%.1f %@", n, units[i])
    }
}

struct TrafficHistory: Codable {
    var beganAt = Date()
    var total = ByteTotals()
    var days: [String: ByteTotals] = [:]
    var groups: [String: ByteTotals] = [:]
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = .autoupdatingCurrent
        f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static func day(_ date: Date) -> String { dayFormatter.string(from: date) }
    mutating func add(_ bytes: ByteTotals, group: String, now: Date = Date()) {
        addSample([group: bytes], at: now)
    }
    // A sample belongs to the local day on which it was received. Parsing the
    // rows on the serial queue may finish after midnight or after a wake.
    mutating func addSample(_ deltas: [String: ByteTotals], at time: Date, prefix: String = "") {
        guard !deltas.isEmpty else { return }
        var combined = ByteTotals()
        for (group, bytes) in deltas {
            combined.add(bytes)
            groups[prefix + group, default: ByteTotals()].add(bytes)
        }
        total.add(combined)
        days[Self.day(time), default: ByteTotals()].add(combined)
    }
}

struct TrafficSnapshot {
    var history = TrafficHistory()
    var updatedAt: Date?
    var processCount = 0
    var systemSamples = 0
    var systemFailures = 0
    var proxyPorts: Set<Int> = []
    var error: String?
    var proxyStatus = "代理统计初始化中"
    var proxyAvailable = false
    var matchedProxyConnections = 0
    var today: ByteTotals { history.days[TrafficHistory.day(Date())] ?? ByteTotals() }
    var healthy: Bool { error == nil && updatedAt.map { (0..<20).contains(Date().timeIntervalSince($0)) } == true }
}

struct TrafficProcess {
    let pid: Int
    let parent: Int
    let identity: String
    let path: String
    var birthMicros: UInt64? = nil
    var group: String {
        let name = path.lastIndex(of: "/").map { path[path.index(after: $0)...] } ?? path[...]
        if name == "codex" { return "Codex 后端" }
        if name == "ChatGPT" || name == "Codex" { return "应用主程序" }
        if name.contains("Renderer") || name.contains("Service") || name.contains("Helper") { return "界面与网络服务" }
        return "工具 · \(String(name.prefix(40)))"
    }
}

struct FlowReading {
    let key: String
    let group: String
    let bytes: ByteTotals
    var eligible = true
    var proxySource: String? = nil
    var ownerIdentity: String? = nil
    var canAttributeProxy = true
}

struct FlowAccumulator {
    struct Previous { var bytes: ByteTotals; var seen: Date; var eligible: Bool }
    var previous: [String: Previous] = [:]
    var ambiguous: Set<String> = []
    var needsBaseline = true
    private(set) var directOwners: Set<String> = []

    // Only direct readings carry process identities. Ignore unrelated child
    // churn and never expire a live socket just because it has been idle.
    @discardableResult
    mutating func pruneExitedOwners(live: Set<String>) -> Int {
        guard !directOwners.isSubset(of: live) else { return 0 }
        let exited = directOwners.subtracting(live)
        directOwners.subtract(exited)
        func retired(_ key: String) -> Bool {
            guard let split = key.firstIndex(of: "|") else { return false }
            return exited.contains(String(key[..<split]))
        }
        let oldKeys = previous.keys.filter(retired)
        let collisions = ambiguous.filter(retired)
        for key in oldKeys { previous.removeValue(forKey: key) }
        ambiguous.subtract(collisions)
        return oldKeys.count + collisions.count
    }
    mutating func ingest(_ readings: [FlowReading], now: Date = Date()) -> [String: ByteTotals] {
        var deltas: [String: ByteTotals] = [:]
        // Index the original buffer instead of allocating an array per socket.
        // A negative index marks a collision, never a second sequential sample.
        var first = Dictionary<String, Int>(minimumCapacity: readings.count)
        for i in readings.indices {
            let row = readings[i]
            if let owner = row.ownerIdentity { directOwners.insert(owner) }
            guard let j = first[row.key] else { first[row.key] = i; continue }
            guard j >= 0 else { continue }
            let other = readings[j]
            if other.bytes.received != row.bytes.received || other.bytes.sent != row.bytes.sent || other.eligible != row.eligible {
                first[row.key] = -1
            }
        }
        for (key, index) in first {
            guard index >= 0 else {
                previous.removeValue(forKey: key); ambiguous.insert(key); continue
            }
            let reading = readings[index]
            let old = previous[key]
            let wasAmbiguous = ambiguous.remove(key) != nil
            var delta = ByteTotals()
            if !needsBaseline && !wasAmbiguous && reading.eligible {
                if let old = old {
                    // A reset, reclassification or counter regression is uncertain: rebaseline, never replay totals.
                    if old.eligible && reading.bytes.received >= old.bytes.received && reading.bytes.sent >= old.bytes.sent {
                        delta = ByteTotals(received: reading.bytes.received - old.bytes.received, sent: reading.bytes.sent - old.bytes.sent)
                    }
                } else { delta = reading.bytes }
            }
            if delta.total > 0 { deltas[reading.group, default: ByteTotals()].add(delta) }
            previous[key] = Previous(bytes: reading.bytes, seen: now, eligible: reading.eligible)
        }
        needsBaseline = false
        // Keep baselines for the sampler lifetime; an idle connection must not become 'new' after an hour.
        return deltas
    }
}

struct NettopParser {
    var columns: [String] = []
    var current: TrafficProcess?
    var processes: [Int: TrafficProcess] = [:]
    var allProcesses: [Int: TrafficProcess] = [:]
    var proxyPorts: Set<Int> = []
    var readings: [FlowReading] = []

    static func fields(_ line: String) -> [String] {
        // Normal nettop rows are plain CSV. Keep support for escaped quotes
        // and commas in process names without forming a Character array each time.
        if !line.utf8.contains(34) {
            return line.utf8.split(separator: 44, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        }
        var result: [String] = [], part = "", quoted = false
        let chars = Array(line); var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "\"" {
                if quoted && i + 1 < chars.count && chars[i + 1] == "\"" { part.append("\""); i += 1 }
                else { quoted.toggle() }
            } else if c == "," && !quoted { result.append(part); part = "" }
            else { part.append(c) }
            i += 1
        }
        result.append(part); return result
    }
    static func endpoint(_ value: String, ipv6: Bool) -> (host: String, port: Int)? {
        guard !value.contains("*") else { return nil }
        if value.hasPrefix("["), let close = value.firstIndex(of: "]"),
           let port = Int(value[value.index(after: close)...].dropFirst()) {
            return (String(value[value.index(after: value.startIndex)..<close]), port)
        }
        let separator: Character = ipv6 && value.contains(".") ? "." : ":"
        guard let split = value.lastIndex(of: separator), let port = Int(value[value.index(after: split)...]) else { return nil }
        return (String(value[..<split]), port)
    }
    static func addressKind(_ host: String) -> String {
        let host = host.firstIndex(of: "%").map { String(host[..<$0]) } ?? host
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 {
            let b = withUnsafeBytes(of: v4) { Array($0) }
            if b[0] == 127 { return "loopback" }
            if b[0] == 0 || b[0] == 10 || b[0] >= 224 || (b[0] == 169 && b[1] == 254)
                || (b[0] == 100 && (64...127).contains(b[1]))
                || (b[0] == 198 && (18...19).contains(b[1]))
                || (b[0] == 172 && (16...31).contains(b[1])) || (b[0] == 192 && b[1] == 168) { return "local" }
            return "external"
        }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            let b = withUnsafeBytes(of: v6) { Array($0) }
            if b.prefix(10).allSatisfy({ $0 == 0 }) && b[10] == 255 && b[11] == 255 {
                return addressKind(b.suffix(4).map(String.init).joined(separator: "."))
            }
            if b.prefix(15).allSatisfy({ $0 == 0 }) && b[15] == 1 { return "loopback" }
            if b.allSatisfy({ $0 == 0 }) || b[0] == 255 || b[0] & 254 == 252 || (b[0] == 254 && b[1] & 192 == 128) { return "local" }
            return "external"
        }
        return "unknown"
    }
    static func eligible(_ descriptor: String, interface: String, proxyPorts: Set<Int>) -> Bool {
        let parts = descriptor.components(separatedBy: "<->")
        guard parts.count == 2, let remote = endpoint(parts[1], ipv6: descriptor.hasPrefix("tcp6 ") || descriptor.hasPrefix("udp6 ")) else { return false }
        return physical(interface) && addressKind(remote.host) == "external"
    }
    private static func physical(_ interface: String) -> Bool {
        // Only direct physical-interface traffic. Local proxy and TUN entrance bytes are never added.
        interface.hasPrefix("en") && interface.dropFirst(2).allSatisfy({ $0.isNumber })
    }
    mutating func discoverChildren() {
        ProcessSockets.discoverChildren(all: &allProcesses, selected: &processes)
    }
    // nettop can emit rows for the whole system. Decode one line at a time
    // without retaining an 8 MB String plus an array of all its substrings.
    mutating func parse(_ data: Data) {
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var start = 0
            for i in raw.indices where raw[i] == 10 {
                if i > start { _ = line(String(decoding: raw[start..<i], as: UTF8.self)) }
                start = i + 1
            }
            if start < raw.count { _ = line(String(decoding: raw[start...], as: UTF8.self)) }
        }
    }
    mutating func beginSnapshot() { columns = []; current = nil; readings = [] }
    mutating func finishSnapshot() -> [FlowReading]? {
        guard columns.contains("bytes_in"), columns.contains("bytes_out"), columns.contains("interface") else { return nil }
        let result = readings
        beginSnapshot()
        return result
    }
    // A repeated CSV header is a sample boundary. Process-summary rows are never added.
    mutating func line(_ line: String) -> [FlowReading]? {
        let fields = Self.fields(line.utf8.last == 13 || line.utf8.last == 10 ? line.trimmingCharacters(in: .newlines) : line)
        guard let first = fields.first, !line.isEmpty else { return nil }
        if first.isEmpty && fields.contains("bytes_in") && fields.contains("bytes_out") {
            let finished = columns.isEmpty ? nil : readings
            columns = fields; current = nil; readings = []
            return finished
        }
        if ["tcp4 ", "tcp6 ", "udp4 ", "udp6 "].contains(where: { first.hasPrefix($0) }) {
            guard let process = current,
                  let input = columns.firstIndex(of: "bytes_in"), let output = columns.firstIndex(of: "bytes_out"),
                  let iface = columns.firstIndex(of: "interface"), fields.count > max(input, max(output, iface)),
                  let received = UInt64(fields[input]), let sent = UInt64(fields[output]) else { return nil }
            let endpoints = first.split(separator: "<->", omittingEmptySubsequences: false)
            let ipv6 = first.hasPrefix("tcp6 ") || first.hasPrefix("udp6 ")
            let remote = endpoints.count == 2 ? Self.endpoint(String(endpoints[1]), ipv6: ipv6) : nil
            let ifaceName = fields[iface]
            let proxyCandidate = ifaceName == "lo0" || ifaceName.hasPrefix("utun") || ifaceName.hasPrefix("tun")
                || remote.map { $0.host.hasPrefix("198.18.") || $0.host.hasPrefix("198.19.") } == true
            let selected = processes[process.pid] != nil
            if !selected && !proxyCandidate { return nil }
            let source = proxyCandidate ? Self.endpoint(String(endpoints[0].dropFirst(5)), ipv6: ipv6).map {
                ProxySocketKey.make(network: String(first.prefix(3)), host: $0.host, port: $0.port)
            } : nil
            let eligible = selected && Self.physical(ifaceName) && remote.map { Self.addressKind($0.host) == "external" } == true
            readings.append(FlowReading(key: "\(process.identity)|\(first)|\(ifaceName)", group: process.group,
                bytes: ByteTotals(received: received, sent: sent), eligible: eligible,
                proxySource: source, ownerIdentity: process.identity, canAttributeProxy: selected))
        } else {
            current = first.split(separator: ".").last.flatMap { Int($0) }.flatMap { processes[$0] ?? allProcesses[$0] }
        }
        return nil
    }
}

// The frequent traffic snapshots own their descriptors and reap their child
// directly. Foundation's Process/FileHandle teardown can outlive a snapshot.
private final class TrafficCapture {
    enum Result {
        case output(Data)
        case timeout
        case failed
    }

    private let output: Int32
    private let lock = NSLock()
    private var pid: pid_t
    private let deadline = DispatchTime.now() + .seconds(2)

    init?(path: String, arguments: [String]) {
        var descriptors: [Int32] = [-1, -1]
        guard pipe(&descriptors) == 0 else { return nil }
        let reader = descriptors[0], writer = descriptors[1]
        defer { Darwin.close(writer) }
        var launched = false
        defer { if !launched { Darwin.close(reader) } }
        guard fcntl(reader, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(writer, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(reader, F_SETFL, O_NONBLOCK) == 0 else { return nil }

        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
              posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_adddup2(&actions, writer, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_addclose(&actions, writer) == 0 else { return nil }

        let environment = ProcessInfo.processInfo.environment
        let argv = ([path] + arguments).map { strdup($0) }
        let envp = environment.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard argv.allSatisfy({ $0 != nil }), envp.allSatisfy({ $0 != nil }) else { return nil }
        var child: pid_t = 0
        guard posix_spawn(&child, path, &actions, &attributes, argv + [nil], envp + [nil]) == 0 else { return nil }
        pid = child
        output = reader
        launched = true
    }

    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        if pid != 0 { _ = kill(pid, SIGKILL) }
    }

    private func reap(options: Int32) -> Int32? {
        lock.lock()
        defer { lock.unlock() }
        guard pid != 0 else { return -1 }
        var status: Int32 = 0
        var result: pid_t
        repeat { result = waitpid(pid, &status, options) } while result < 0 && errno == EINTR
        guard result != 0 else { return nil }
        pid = 0
        return result > 0 ? status : -1
    }

    func collect() -> Result {
        defer {
            Darwin.close(output)
            cancel()
            _ = reap(options: 0)
        }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var descriptor = pollfd(fd: output, events: Int16(POLLIN), revents: 0)
        while DispatchTime.now() < deadline {
            let now = DispatchTime.now().uptimeNanoseconds
            let remaining = deadline.uptimeNanoseconds > now ? deadline.uptimeNanoseconds - now : 0
            let ready = poll(&descriptor, 1, Int32(max(1, remaining / 1_000_000)))
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            guard ready > 0 else { return .failed }
            let count = Darwin.read(output, &buffer, buffer.count)
            if count < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard count >= 0 else { return .failed }
            if count == 0 {
                repeat {
                    if let status = reap(options: WNOHANG) { return status == 0 ? .output(data) : .failed }
                    usleep(2_000)
                } while DispatchTime.now() < deadline
                return .timeout
            }
            data.append(&buffer, count: count)
            guard data.count <= 8_000_000 else { return .failed }
        }
        return .timeout
    }
}

enum TrafficIndex {
    // Traverse each root's descendants using one shared index. Do not depend
    // on PID ordering: CLI tools may be reparented, and helpers must stay out
    // even if they start another binary named codex deep in their tree.
    static func select(_ all: [Int: TrafficProcess], roots: [String], known: Set<String>, rootPIDs: Set<Int>) -> [Int: TrafficProcess] {
        let ownPID = Int(getpid())
        var children: [Int: [Int]] = [:]
        var excluded: Set<Int> = [], selected: Set<Int> = []
        for row in all.values {
            children[row.parent, default: []].append(row.pid)
            if row.pid == ownPID || row.path.contains("/Codex额度条.app/") { excluded.insert(row.pid) }
            let include = rootPIDs.isEmpty
                ? known.contains(row.identity) || row.path.hasSuffix("/codex") || roots.contains(where: { row.path.hasPrefix($0) })
                : rootPIDs.contains(row.pid)
            if include { selected.insert(row.pid) }
        }
        func expand(_ pids: inout Set<Int>) {
            var stack = Array(pids)
            while let pid = stack.popLast() {
                guard let descendants = children[pid] else { continue }
                for child in descendants where pids.insert(child).inserted { stack.append(child) }
            }
        }
        expand(&excluded); expand(&selected)
        selected.subtract(excluded)
        var result = Dictionary<Int, TrafficProcess>(minimumCapacity: selected.count)
        for pid in selected { result[pid] = all[pid] }
        return result
    }

    // One pass over the table, keeping every same-path peer in the ambiguity
    // check even when the controller requests only a subset of socket owners.
    static func peers(_ all: [Int: TrafficProcess], selected: [Int: TrafficProcess], roots: [String], requested: Set<String>?)
        -> (paths: Set<String>, ambiguous: Set<String>, candidates: [Int: TrafficProcess]) {
        var paths: Set<String> = [], ambiguous: Set<String> = []
        for row in selected.values where paths.insert(row.path).inserted {
            if !roots.contains(where: { row.path.hasPrefix($0) }) { ambiguous.insert(row.path) }
        }
        var candidates: [Int: TrafficProcess] = [:]
        for row in all.values where paths.contains(row.path) {
            if selected[row.pid] == nil { ambiguous.insert(row.path) }
            if requested?.contains(row.path) != false { candidates[row.pid] = row }
        }
        return (paths, ambiguous, candidates)
    }
}

final class TrafficMonitor {
    private let queue = DispatchQueue(label: "local.codexQuota.traffic", qos: .utility, autoreleaseFrequency: .workItem)
    private var process: TrafficCapture?
    private let readerQueue = DispatchQueue(label: "local.codexQuota.traffic.read", qos: .utility, autoreleaseFrequency: .workItem)
    private var parser = NettopParser()
    private var accumulator = FlowAccumulator()
    private let proxyMeter: ProxyTrafficMeter
    private let proxyEnabled: Bool
    private var known: Set<String> = []
    private var history = TrafficHistory()
    private var snapshot = TrafficSnapshot()
    private var timer: DispatchSourceTimer?
    private var proxyTimer: DispatchSourceTimer?
    private var otherSockets: [FlowReading] = []
    private var lastPublish = Date.distantPast
    private var suspended = false
    private var nextAttempt = DispatchTime(uptimeNanoseconds: 1)
    private var failures = 0
    private var nextSave = DispatchTime(uptimeNanoseconds: 1)
    private var dirty = false
    private var generation = UUID()
    private var historyError: String?
    private var saveError: String?
    private let storeURL: URL
    private let roots: [String]
    private let samplerURL: URL
    private let rootPIDs: Set<Int>
    private let extraProxyPorts: Set<Int>
    var onUpdate: (TrafficSnapshot) -> Void = { _ in }

    init(storeURL: URL? = nil, rootPIDs: Set<Int> = [], extraProxyPorts: Set<Int> = [], samplerURL: URL = URL(fileURLWithPath: "/usr/bin/nettop"), includeProxyForTestRoot: Bool = false) {
        self.samplerURL = samplerURL
        self.storeURL = storeURL ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CodexQuotaBar/traffic-external.json")
        self.proxyEnabled = rootPIDs.isEmpty || includeProxyForTestRoot
        self.proxyMeter = ProxyTrafficMeter(disabled: !self.proxyEnabled)
        self.rootPIDs = rootPIDs
        self.extraProxyPorts = extraProxyPorts
        roots = ["com.openai.codex"].compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)?.path.appending("/") }
    }
    func start() {
        queue.async {
            guard self.timer == nil else { return }
            if FileManager.default.fileExists(atPath: self.storeURL.path) {
                do { self.history = try JSONDecoder().decode(TrafficHistory.self, from: Data(contentsOf: self.storeURL)) }
                catch { self.historyError = "历史记录无法读取；原文件已保留，本次暂不写入" }
            } else { self.dirty = true }
            let t = DispatchSource.makeTimerSource(queue: self.queue)
            t.setEventHandler { [weak self] in self?.sample() }
            self.timer = t; t.resume()
            if self.proxyEnabled {
                let pt = DispatchSource.makeTimerSource(queue: self.queue)
                pt.setEventHandler { [weak self] in self?.sampleProxy() }
                self.proxyTimer = pt; pt.resume()
            }
            self.startSampling()
        }
    }
    private func startSampling() {
        guard !suspended else { return }
        timer?.schedule(deadline: .now() + 5, repeating: 5, leeway: .milliseconds(500))
        nextAttempt = .now()
        sample()
    }
    // A probe ending between display updates must receive the final counters,
    // including the last proxy samples not yet published to the main queue.
    @discardableResult
    func stop() -> TrafficSnapshot {
        queue.sync {
            timer?.cancel(); timer = nil; proxyTimer?.cancel(); proxyTimer = nil
            save(); close()
            return currentSnapshot()
        }
    }
    func suspend(_ value: Bool) {
        queue.async {
            guard self.suspended != value else { return }
            self.suspended = value
            if value {
                self.timer?.schedule(deadline: .distantFuture)
                self.proxyTimer?.schedule(deadline: .distantFuture)
                self.save(); self.close()
            } else {
                self.proxyMeter.invalidateEndpoints()
                self.snapshot.updatedAt = nil; self.snapshot.proxyAvailable = false
                self.snapshot.matchedProxyConnections = 0; self.otherSockets.removeAll()
                self.snapshot.proxyStatus = "正在恢复流量采样"; self.publish()
                self.startSampling()
            }
        }
    }
    func reset() {
        queue.async {
            self.close()
            self.history = TrafficHistory()
            self.accumulator = FlowAccumulator()
            self.historyError = nil; self.saveError = nil
            self.proxyMeter.resetBaseline()
            self.dirty = true
            self.save(); self.publish()
            self.sample()
        }
    }
    private func sample() {
        guard timer != nil, !suspended, process == nil, DispatchTime.now() >= nextAttempt else { return }
        let wasIdle = parser.processes.isEmpty || snapshot.updatedAt == nil
        guard refreshAttribution() else { samplingFailed("无法识别 Codex 进程，稍后自动重试"); return }
        guard !parser.processes.isEmpty else {
            proxyTimer?.schedule(deadline: .distantFuture)
            snapshot.updatedAt = Date(); snapshot.error = historyError
            snapshot.proxyAvailable = false; snapshot.matchedProxyConnections = 0
            snapshot.proxyStatus = "Codex 未运行，网络采样已暂停"
            save(); publish(); return
        }
        if wasIdle { proxyTimer?.schedule(deadline: .now() + 0.25, leeway: .milliseconds(25)) }
        // A bounded snapshot avoids keeping NetworkStatistics callbacks alive between reads.
        // Keep the accumulator across snapshots: restarting nettop must never replay totals.
        let session = generation
        let filters = parser.processes.count <= 20 ? parser.processes.keys.sorted().flatMap { ["-p", String($0)] } : []
        let arguments = ["-L", "1", "-s", "5", "-c", "-n", "-x", "-J", "interface,bytes_in,bytes_out"] + filters
        guard let capture = TrafficCapture(path: samplerURL.path, arguments: arguments) else {
            samplingFailed("无法启动系统流量采样")
            return
        }
        process = capture
        readerQueue.async { [weak self] in
            let result = capture.collect()
            let captured = Date()
            self?.queue.async { [weak self] in
                guard let self = self, self.generation == session, self.process === capture else { return }
                let sampleData: Data
                switch result {
                case .output(let data): sampleData = data
                case .timeout: self.samplingFailed("网络采样超时，已停止并降低重试频率"); return
                case .failed: self.samplingFailed("流量采样中断，稍后自动重试"); return
                }
                self.close()
                // Each invocation has a new header. Flush its final sample at EOF.
                self.parser.beginSnapshot()
                self.parser.parse(sampleData)
                guard let readings = self.parser.finishSnapshot() else {
                    self.samplingFailed("流量采样格式不完整，稍后自动重试"); return
                }
                self.snapshot.systemSamples += 1
                self.failures = 0; self.nextAttempt = .now()
                // The interface is part of the direct key. Local and tunnel rows
                // can never become eligible direct traffic under the same key.
                let deltas = self.accumulator.ingest(readings.filter { $0.canAttributeProxy && $0.eligible }, now: captured)
                self.history.addSample(deltas, at: captured)
                if !deltas.isEmpty { self.dirty = true }
                self.otherSockets = readings.filter { !$0.canAttributeProxy }
                if !self.proxyEnabled { self.snapshot.proxyStatus = "测试隔离：不读取真实代理" }
                self.snapshot.updatedAt = captured; self.snapshot.error = self.historyError
                if DispatchTime.now() >= self.nextSave { self.save() }
                self.publish()
            }
        }
    }
    private func resolveProxyOwnership(for requested: Set<String>?) -> ProxyOwnership {
        parser.discoverChildren()
        known.formUnion(parser.processes.values.lazy.map { $0.identity })
        snapshot.processCount = parser.processes.count
        let peers = TrafficIndex.peers(parser.allProcesses, selected: parser.processes, roots: roots, requested: requested)
        var sockets = peers.candidates.isEmpty ? [] : ProcessSockets.read(peers.candidates, selected: Set(parser.processes.keys))
        sockets.append(contentsOf: otherSockets)
        return ProxyOwnership(sockets: sockets, allowedPaths: peers.paths, ambiguousPaths: peers.ambiguous)
    }
    private func sampleProxy() {
        guard !suspended, !parser.processes.isEmpty else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let proxy = proxyMeter.sample(resolvePaths: resolveProxyOwnership)
        // Keep short-connection resolution when a controller is present. Avoid
        // polling sockets or waking every 250 ms through controller backoff.
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9
        let delay = proxy.available ? max(0.025, 0.25 - elapsed) : proxyMeter.nextRetryDelay()
        proxyTimer?.schedule(deadline: .now() + delay, leeway: .milliseconds(proxy.available ? 25 : 100))
        history.addSample(proxy.deltas, at: proxy.captured, prefix: "代理转发 · ")
        if !proxy.deltas.isEmpty { dirty = true }
        let statusChanged = snapshot.proxyAvailable != proxy.available || snapshot.proxyStatus == "代理统计初始化中"
        snapshot.proxyStatus = proxy.status; snapshot.proxyAvailable = proxy.available
        snapshot.matchedProxyConnections = proxy.matches
        if DispatchTime.now() >= nextSave { save() }
        // Fast accounting does not imply fast AppKit redraws.
        if statusChanged || Date().timeIntervalSince(lastPublish) >= 6 { publish() }
    }
    private func samplingFailed(_ message: String) {
        snapshot.systemFailures += 1
        close()
        failures = min(failures + 1, 4)
        nextAttempt = .now() + min(60, 5 * pow(2, Double(failures)))
        snapshot.error = message
        save(); publish()
    }
    private func refreshAttribution() -> Bool {
        guard let all = ProcessSockets.processTable(previous: parser.allProcesses) else { return false }
        parser.processes = TrafficIndex.select(all, roots: roots, known: known, rootPIDs: rootPIDs)
        parser.allProcesses = all
        known = Set(parser.processes.values.lazy.map { $0.identity })
        accumulator.pruneExitedOwners(live: known)
        snapshot.processCount = parser.processes.count
        var ports: Set<Int> = extraProxyPorts
        if let proxies = SCDynamicStoreCopyProxies(nil) as? [String: Any] {
            for kind in ["HTTP", "HTTPS", "SOCKS"] {
                if (proxies[kind + "Enable"] as? NSNumber)?.boolValue == true,
                   let host = proxies[kind + "Proxy"] as? String, ["localhost", "127.0.0.1", "::1"].contains(host),
                   let port = proxies[kind + "Port"] as? Int { ports.insert(port) }
            }
        }
        parser.proxyPorts = ports; snapshot.proxyPorts = ports
        return true
    }
    private func save() {
        guard historyError == nil, dirty else { return }
        do {
            try FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: storeURL, options: .atomic)
            saveError = nil; dirty = false; nextSave = .now() + 60
        } catch {
            nextSave = .now() + 30
            saveError = "流量已统计，但暂时无法保存历史"
        }
    }
    private func currentSnapshot() -> TrafficSnapshot {
        snapshot.history = history
        var value = snapshot
        value.error = value.error ?? saveError
        return value
    }
    private func publish() {
        lastPublish = Date()
        let value = currentSnapshot()
        DispatchQueue.main.async { [weak self] in self?.onUpdate(value) }
    }
    private func close() {
        generation = UUID()
        process?.cancel()
        process = nil
    }
}

func trafficSelfTests() {
    var saturated = ByteTotals(received: .max - 1, sent: .max)
    precondition(saturated.total == .max)
    saturated.add(ByteTotals(received: 2, sent: 1))
    precondition(saturated.received == .max && saturated.sent == .max && saturated.total == .max)
    var idle = FlowAccumulator()
    func socket(_ owner: String, _ index: Int, _ count: UInt64 = 100) -> FlowReading {
        FlowReading(key: "\(owner)|\(index)", group: "test", bytes: ByteTotals(received: count), ownerIdentity: owner)
    }
    let liveRows = (0...512).map { socket("live", $0) }
    let mixed = [socket("old", 0), socket("old", 1), socket("old", 1, 200),
                 socket("live", 513), socket("live", 513, 200)]
    precondition(idle.ingest(liveRows + mixed, now: Date(timeIntervalSince1970: 0)).isEmpty)
    precondition(idle.pruneExitedOwners(live: ["live", "old", "new"]) == 0)
    precondition(idle.pruneExitedOwners(live: ["live"]) == 2)
    precondition(idle.previous.count == 513 && idle.ambiguous == ["live|513"])
    precondition(idle.pruneExitedOwners(live: ["live"]) == 0)
    precondition(idle.ingest([socket("live", 0, 101), socket("live", 513, 201)])["test"]?.total == 1)
    let fixture = [
        TrafficProcess(pid: 100001, parent: 1, identity: "a", path: "/app/Main"),
        TrafficProcess(pid: 100002, parent: 100001, identity: "b", path: "/app/Helper"),
        TrafficProcess(pid: 100003, parent: 100002, identity: "c", path: "/app/Child"),
        TrafficProcess(pid: 100004, parent: 1, identity: "d", path: "/app/Helper"),
        TrafficProcess(pid: 100005, parent: 100001, identity: "e", path: "/Codex额度条.app/Helper"),
        TrafficProcess(pid: 100006, parent: 100005, identity: "f", path: "/tools/codex")
    ]
    let table = Dictionary(uniqueKeysWithValues: fixture.map { ($0.pid, $0) })
    let selected = TrafficIndex.select(table, roots: ["/app/Main"], known: [], rootPIDs: [])
    precondition(Set(selected.keys) == [100001, 100002, 100003])
    let peers = TrafficIndex.peers(table, selected: selected, roots: ["/app/"], requested: ["/app/Helper"])
    precondition(peers.ambiguous == ["/app/Helper"] && Set(peers.candidates.keys) == [100002, 100004])
    var streamed = NettopParser(processes: selected)
    streamed.parse(Data(",interface,bytes_in,bytes_out,\r\n\"工具,测试.100002\",,0,0,\r\ntcp4 10.0.0.1:9<->1.2.3.4:443,en0,31,3,".utf8))
    precondition(streamed.finishSnapshot()?.first?.bytes.total == 34)
    precondition(NettopParser.fields(",a,b,,") == ["", "a", "b", "", ""])
    precondition(NettopParser.fields("\"a,b\",c,") == ["a,b", "c", ""])
    precondition(NettopParser.addressKind("100.64.0.1") == "local")
    precondition(NettopParser.addressKind("::ffff:100.127.255.255") == "local")
    precondition(NettopParser.addressKind("100.128.0.1") == "external")
    let midnight = Calendar.current.startOfDay(for: Date())
    var rollover = TrafficHistory()
    rollover.addSample(["a": ByteTotals(received: 7), "b": ByteTotals(sent: 3)], at: midnight.addingTimeInterval(-0.1))
    rollover.addSample(["a": ByteTotals(received: 2)], at: midnight, prefix: "代理 · ")
    precondition(rollover.days.count == 2 && rollover.days[TrafficHistory.day(midnight)]?.total == 2)
    precondition(rollover.total.total == 12 && rollover.groups["代理 · a"]?.received == 2)
    let process = TrafficProcess(pid: 42, parent: 1, identity: "42:born", path: "/test/codex")
    var parser = NettopParser(processes: [42: process], proxyPorts: [7890])
    _ = parser.line(",bytes_out,interface,bytes_in,")
    _ = parser.line("codex.42,999999,,999999,")
    _ = parser.line("tcp4 10.0.0.2:1<->1.2.3.4:443,20,en0,100,")
    _ = parser.line("tcp4 127.0.0.1:2<->127.0.0.1:5000,1000,lo0,1000,")
    _ = parser.line("tcp4 127.0.0.1:3<->127.0.0.1:7890,30,lo0,200,")
    _ = parser.line("other.90,1000000,,1000000,")
    _ = parser.line("tcp4 10.0.0.2:5<->1.2.3.4:443,999,en0,999,")
    let first = parser.line(",bytes_out,interface,bytes_in,")!
    precondition(first.filter { $0.eligible }.count == 1 && first.filter { $0.eligible }.reduce(0, { $0 + $1.bytes.received }) == 100)
    var accumulator = FlowAccumulator()
    precondition(accumulator.ingest(first).values.reduce(0, { $0 + $1.total }) == 0)
    precondition(accumulator.ingest(first).values.reduce(0, { $0 + $1.total }) == 0)
    let next = [FlowReading(key: first[0].key, group: "test", bytes: ByteTotals(received: 160, sent: 50)),
                FlowReading(key: "new", group: "test", bytes: ByteTotals(received: 10, sent: 5))]
    precondition(accumulator.ingest(next)["test"]!.total == 105)
    precondition(accumulator.ingest([FlowReading(key: first[0].key, group: "test", bytes: ByteTotals(received: 5, sent: 2))]).isEmpty)
    precondition(!NettopParser.eligible("tcp6 [::1]:44<->[::1]:6000", interface: "lo0", proxyPorts: [7890]))
    precondition(!NettopParser.eligible("tcp6 [::1]:44<->[::1]:7890", interface: "lo0", proxyPorts: [7890]))
    precondition(!NettopParser.eligible("tcp6 ::1.44<->::1.7890", interface: "lo0", proxyPorts: [7890]))
    for flow in ["udp4 *:5353<->*:*", "udp6 *.5353<->*.*", "tcp4 10.0.0.1:2<->192.168.1.2:3", "udp4 10.0.0.1:2<->224.0.0.251:5353", "tcp6 fe80::1%en0.2<->fe80::2%en0.3"] {
        precondition(!NettopParser.eligible(flow, interface: "en0", proxyPorts: [7890]))
    }
    precondition(!NettopParser.eligible("tcp4 198.18.0.1:2<->198.18.0.22:443", interface: "utun6", proxyPorts: []))
    precondition(!NettopParser.eligible("tcp4 10.0.0.1:2<->1.2.3.4:443", interface: "utun6", proxyPorts: []))
    precondition(!NettopParser.eligible("tcp4 127.0.0.1:2<->127.0.0.1:7890", interface: "lo0", proxyPorts: [7890]))
    var duplicates = FlowAccumulator()
    let collisionA = FlowReading(key: "same-descriptor", group: "test", bytes: ByteTotals(received: 9_149_396))
    let collisionB = FlowReading(key: "same-descriptor", group: "test", bytes: ByteTotals(received: 8_980_502))
    for _ in 0..<100 { precondition(duplicates.ingest([collisionA, collisionB, collisionA]).isEmpty) }
    precondition(duplicates.ingest([collisionA]).isEmpty)
    let increment = FlowReading(key: collisionA.key, group: "test", bytes: ByteTotals(received: 9_149_400))
    precondition(duplicates.ingest([increment, increment])["test"]!.received == 4)
    precondition(duplicates.ingest([increment], now: Date().addingTimeInterval(7200)).isEmpty)
    var toggled = FlowAccumulator()
    _ = toggled.ingest([FlowReading(key: "proxy", group: "test", bytes: ByteTotals(received: 100), eligible: false)])
    precondition(toggled.ingest([FlowReading(key: "proxy", group: "test", bytes: ByteTotals(received: 900), eligible: true)]).isEmpty)
    precondition(toggled.ingest([FlowReading(key: "proxy", group: "test", bytes: ByteTotals(received: 910))])["test"]!.received == 10)
    // Finite nettop invocations end at EOF, with no second header to flush the sample.
    var finite = NettopParser(processes: [42: process]), finiteCounts = FlowAccumulator()
    for bytes in [100, 100, 130] {
        finite.beginSnapshot()
        _ = finite.line(",interface,bytes_in,bytes_out,")
        _ = finite.line("codex.42,,99999,99999,")
        _ = finite.line("tcp4 10.0.0.2:1<->1.2.3.4:443,en0,\(bytes),0,")
        let rows = finite.finishSnapshot()!
        precondition(rows.count == 1)
        let delta = finiteCounts.ingest(rows).values.reduce(0) { $0 + $1.total }
        precondition(delta == (bytes == 130 ? 30 : 0))
        precondition(finite.finishSnapshot() == nil)
    }
    var history = TrafficHistory()
    history.add(ByteTotals(received: 100, sent: 30), group: "test", now: Date(timeIntervalSince1970: 0))
    history.add(ByteTotals(received: 10, sent: 20), group: "test", now: Date(timeIntervalSince1970: 86400))
    precondition(history.days.count == 2 && history.total.total == 160)
    precondition(try! JSONDecoder().decode(TrafficHistory.self, from: JSONEncoder().encode(history)).total.total == 160)
    precondition(ByteTotals.format(1_500_000) == "1.5 MB")
    print("PASS: traffic scope, IPv4/IPv6 local exclusion, proxy toggles, ambiguous and duplicate rows, idle connections, counter regression, deltas and persistence")
}
