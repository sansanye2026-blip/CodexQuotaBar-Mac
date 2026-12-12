import Foundation
import Darwin

enum TcatController {
    static func endpoint() -> String? {
        // Read the app's supported controller switch, never its encrypted profiles.
        guard let raw = CFPreferencesCopyAppValue("flutter.config" as CFString, "com.tcatcloud" as CFString) as? String,
              let data = raw.data(using: .utf8),
              let config = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let patch = config["patchClashConfig"] as? [String: Any],
              let address = patch["external-controller"] as? String else { return nil }
        return localEndpoint(address)
    }
    static func localEndpoint(_ address: String) -> String? {
        let parts = address.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0] == "127.0.0.1", let port = Int(parts[1]), (1...65535).contains(port) else { return nil }
        return "loopback:\(port)"
    }
}

enum ProxySocketKey {
    static func make(network: String, host: String, port: Int) -> String {
        if (network == "tcp" || network == "udp") && host.utf8.allSatisfy({ $0 == 46 || (48...57).contains($0) }) {
            return "\(network)|\(host)|\(port)"
        }
        var address = String(host.split(separator: "%").first ?? "").lowercased()
        var v6 = in6_addr()
        if inet_pton(AF_INET6, address, &v6) == 1 {
            let bytes = withUnsafeBytes(of: v6) { Array($0) }
            if bytes.prefix(10).allSatisfy({ $0 == 0 }) && bytes[10] == 255 && bytes[11] == 255 {
                address = bytes.suffix(4).map(String.init).joined(separator: ".")
            } else {
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                _ = inet_ntop(AF_INET6, &v6, &buffer, socklen_t(INET6_ADDRSTRLEN))
                address = String(cString: buffer)
            }
        }
        return "\(network.lowercased())|\(address)|\(port)"
    }
}

struct ProxySample {
    var captured = Date()
    var deltas: [String: ByteTotals] = [:]
    var available = false
    var matches = 0
    var status = "代理外发未核算；仅显示已确认的直连外网"
}

struct ProxyOwnership {
    let sockets: [FlowReading]
    let allowedPaths: Set<String>
    let ambiguousPaths: Set<String>
}

// Decode the controller envelope once. Unknown JSON fields, domain lists,
// routing rules and metadata of already excluded IDs stay unmaterialized.
private struct ProxyRecord {
    struct Metadata {
        let network: String?, sourceIP: String?, sourcePort: Int?
        let destinationIP: String?, host: String?, processPath: String
    }
    let id: String
    let bytes: ByteTotals
    var metadata: Metadata?
    var start: String?
    var rejected = false

    static func fromDictionary(_ row: [String: Any]) -> ProxyRecord? {
        guard let id = row["id"] as? String, !id.isEmpty,
              let received = ProxyAccounting.bytes(row["download"]),
              let sent = ProxyAccounting.bytes(row["upload"]) else { return nil }
        var record = ProxyRecord(id: id, bytes: ByteTotals(received: received, sent: sent))
        if let m = row["metadata"] as? [String: Any] {
            record.metadata = Metadata(network: m["network"] as? String, sourceIP: m["sourceIP"] as? String,
                sourcePort: m["sourcePort"].flatMap { Int(String(describing: $0)) },
                destinationIP: m["destinationIP"] as? String, host: m["host"] as? String,
                processPath: m["processPath"] as? String ?? "")
        }
        record.start = row["start"] as? String
        record.rejected = (row["chains"] as? [String])?.contains { $0 == "REJECT" || $0 == "REJECT-DROP" } == true
        return record
    }
}

private struct ProxyFrame: Decodable {
    struct Context {
        let source: String
        let seen: Set<String>
        let excluded: Set<String>
        let accounting: ProxyAccounting
    }
    private enum Keys: String, CodingKey { case connections, id, download, upload, metadata, network, sourceIP, sourcePort, destinationIP, host, processPath, chains, start }
    private static let contextKey = CodingUserInfoKey(rawValue: "proxy.context")!
    var ids = Set<String>()
    var records: [ProxyRecord] = []

    static func read(_ data: Data, context: Context) -> ProxyFrame? {
        let decoder = JSONDecoder()
        decoder.userInfo[contextKey] = context
        return try? decoder.decode(Self.self, from: data)
    }
    init(from decoder: Decoder) throws {
        let root = try decoder.container(keyedBy: Keys.self)
        if try root.decodeNil(forKey: .connections) { return }
        var rows = try root.nestedUnkeyedContainer(forKey: .connections)
        guard let context = decoder.userInfo[Self.contextKey] as? Context else { return }
        if let count = rows.count { ids.reserveCapacity(min(count, 8192)) }
        while !rows.isAtEnd {
            let row = try rows.nestedContainer(keyedBy: Keys.self)
            guard let raw = try? row.decode(String.self, forKey: .id), !raw.isEmpty else { continue }
            let id = UUID(uuidString: raw) != nil ? raw : context.source + "|" + raw
            guard !context.excluded.contains(id) else { continue }
            // Preserve repeated IDs within a controller: FlowAccumulator must
            // see conflicting counters to reject an ambiguous observation.
            ids.insert(id)
            let known = context.seen.contains(id)
            let owned = context.accounting.owners[id] != nil
            guard !known || owned,
                  let received = try? row.decode(UInt64.self, forKey: .download),
                  let sent = try? row.decode(UInt64.self, forKey: .upload),
                  Double(received) < Double(UInt64.max), Double(sent) < Double(UInt64.max),
                  !received.addingReportingOverflow(sent).overflow else { continue }
            var record = ProxyRecord(id: id, bytes: ByteTotals(received: received, sent: sent))
            let prior = owned ? context.accounting.counters.previous["proxy:" + id] : nil
            if known, let prior, prior.bytes.received == received, prior.bytes.sent == sent {
                records.append(record)
                continue
            }
            if let m = try? row.nestedContainer(keyedBy: Keys.self, forKey: .metadata) {
                let port = owned ? nil : (try? m.decode(String.self, forKey: .sourcePort)).flatMap(Int.init)
                    ?? (try? m.decode(Int.self, forKey: .sourcePort))
                record.metadata = ProxyRecord.Metadata(
                    network: owned ? nil : try? m.decodeIfPresent(String.self, forKey: .network),
                    sourceIP: owned ? nil : try? m.decodeIfPresent(String.self, forKey: .sourceIP),
                    sourcePort: port,
                    destinationIP: try? m.decodeIfPresent(String.self, forKey: .destinationIP),
                    host: try? m.decodeIfPresent(String.self, forKey: .host),
                    processPath: (try? m.decodeIfPresent(String.self, forKey: .processPath)) ?? "")
            }
            if prior == nil { record.start = try? row.decode(String.self, forKey: .start) }
            record.rejected = (try? row.decode([String].self, forKey: .chains))?.contains { $0 == "REJECT" || $0 == "REJECT-DROP" } == true
            records.append(record)
        }
    }
}

// UUID-based counters from the proxy's outbound trackers, never its whole-app total.
struct ProxyAccounting {
    struct Owner { let identity: String; let group: String; let allowed: Bool }
    var startedAt = Date()
    var owners: [String: Owner] = [:]
    var counters = FlowAccumulator(needsBaseline: false)

    private static let preciseISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let wholeISO = ISO8601DateFormatter()
    static func timestamp(_ text: String?) -> Date? {
        guard let text = text else { return nil }
        return preciseISO.date(from: text) ?? wholeISO.date(from: text)
    }
    static func bytes(_ value: Any?) -> UInt64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite,
              n.doubleValue >= 0, n.doubleValue < Double(UInt64.max) else { return nil }
        return n.uint64Value
    }
    static func publicDestination(_ metadata: [String: Any]) -> Bool {
        publicDestination(ip: metadata["destinationIP"] as? String ?? "", hostname: metadata["host"] as? String)
    }
    private static func publicDestination(ip: String, hostname: String?) -> Bool {
        let fakeIP = (ip.hasPrefix("198.18.") || ip.hasPrefix("198.19.")) && ip.withCString { raw in
            var v4 = in_addr()
            return inet_pton(AF_INET, raw, &v4) == 1
        }
        // Fake-IP is a proxy DNS label, not the outbound destination. Only proxy
        // tracker bytes may use the public hostname; local/TUN bytes stay excluded.
        if !ip.isEmpty && !fakeIP { return NettopParser.addressKind(ip) == "external" }
        let host = (hostname ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let kind = NettopParser.addressKind(host)
        if kind != "unknown" { return kind == "external" }
        return host.contains(".") && !host.hasSuffix(".local") && !host.hasSuffix(".localhost")
            && !host.hasSuffix(".lan") && host != "home.arpa" && !host.hasSuffix(".home.arpa")
    }
    mutating func ingest(_ connections: [[String: Any]], sockets: [FlowReading], allowedPaths: Set<String> = [], ambiguousPaths: Set<String> = [], lookupIDs: Set<String>? = nil) -> (deltas: [String: ByteTotals], matches: Int) {
        ingestRecords(connections.compactMap(ProxyRecord.fromDictionary), sockets: sockets,
                      allowedPaths: allowedPaths, ambiguousPaths: ambiguousPaths, lookupIDs: lookupIDs)
    }
    fileprivate mutating func ingestRecords(_ connections: [ProxyRecord], sockets: [FlowReading], allowedPaths: Set<String>, ambiguousPaths: Set<String>, lookupIDs: Set<String>?) -> (deltas: [String: ByteTotals], matches: Int) {
        var sourceOwners: [String: Owner] = [:]
        for socket in sockets {
            guard let source = socket.proxySource, let identity = socket.ownerIdentity else { continue }
            if let existing = sourceOwners[source] {
                if existing.identity != identity || !socket.canAttributeProxy {
                    sourceOwners[source] = Owner(identity: existing.identity, group: existing.group, allowed: false)
                }
            } else {
                sourceOwners[source] = Owner(identity: identity, group: socket.group, allowed: socket.canAttributeProxy)
            }
        }
        var readings: [FlowReading] = []
        readings.reserveCapacity(connections.count)
        var matched = Set<String>(minimumCapacity: connections.count)
        for connection in connections {
            let id = connection.id, bytes = connection.bytes
            guard lookupIDs?.contains(id) != false || owners[id] != nil else { continue }
            let key = "proxy:" + id
            // An idle UUID contributes no bytes. Avoid bridging and parsing
            // all nested controller metadata at 4 Hz for every idle socket.
            // Revalidate the full row on every change and every regular lookup.
            if lookupIDs?.contains(id) == false, let owner = owners[id], let prior = counters.previous[key],
               prior.bytes.received == bytes.received, prior.bytes.sent == bytes.sent {
                readings.append(FlowReading(key: key, group: owner.group, bytes: bytes))
                matched.insert(id)
                continue
            }
            guard let metadata = connection.metadata else { continue }
            let processPath = metadata.processPath
            // A known different executable must never inherit a reused local endpoint.
            if !processPath.isEmpty && !allowedPaths.contains(processPath) { continue }
            guard !connection.rejected, Self.publicDestination(ip: metadata.destinationIP ?? "", hostname: metadata.host) else { continue }
            if owners[id] == nil,
               let network = metadata.network, let host = metadata.sourceIP, let port = metadata.sourcePort,
               let candidate = sourceOwners[ProxySocketKey.make(network: network, host: host, port: port)] {
                // A shared or ambiguous source endpoint must not be assigned by guessing.
                guard candidate.allowed else { continue }
                owners[id] = candidate
            }
            if owners[id] == nil, allowedPaths.contains(processPath), !ambiguousPaths.contains(processPath) {
                owners[id] = Owner(identity: "path:" + processPath, group: "应用进程", allowed: true)
            }
            guard let owner = owners[id] else { continue }
            if counters.previous[key] == nil && (Self.timestamp(connection.start).map { $0 < startedAt } ?? true) {
                counters.previous[key] = FlowAccumulator.Previous(bytes: bytes, seen: Date(), eligible: true)
            }
            readings.append(FlowReading(key: key, group: owner.group, bytes: bytes))
            matched.insert(id)
        }
        return (counters.ingest(readings), matched.count)
    }

    mutating func prune(before cutoff: Date) {
        // Keep the UUID and its byte baseline together. A connection which
        // reappears after an extended outage must start from a new baseline.
        startedAt = max(startedAt, cutoff)
        counters.previous = counters.previous.filter { $0.value.seen >= cutoff }
        counters.ambiguous.removeAll()
        owners = owners.filter { counters.previous["proxy:" + $0.key] != nil }
    }
}

struct ControllerEndpoint {
    let path: String
    var secret: String? = nil
}

enum ClashController {
    // Only read the top-level controller settings from Clash Verge's generated YAML.
    static func settings(_ text: String) -> [String: String] {
        let keys: Set<String> = ["external-controller", "external-controller-unix", "secret"]
        var result: [String: String] = [:]
        // All three top-level keys are ASCII. Avoid constructing strings
        // for every nested routing rule in large generated configurations.
        for bytes in text.utf8.split(whereSeparator: { $0 == 10 || $0 == 13 }) where bytes.first == 101 || bytes.first == 115 {
            let line = String(decoding: bytes, as: UTF8.self)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon])
            guard keys.contains(key) else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.first == "'", let end = value.lastIndex(of: "'"), end != value.startIndex {
                result[key] = String(value[value.index(after: value.startIndex)..<end]).replacingOccurrences(of: "''", with: "'")
            } else if value.first == "\"", let end = value.lastIndex(of: "\""), end != value.startIndex,
                      let quoted = try? JSONDecoder().decode(String.self, from: Data(value[...end].utf8)) {
                result[key] = quoted
            } else if value.first != "\"" && value.first != "'" {
                result[key] = value.components(separatedBy: " #")[0].trimmingCharacters(in: .whitespaces)
            }
        }
        return result
    }

    static func endpoints(in directory: URL) -> [ControllerEndpoint] {
        var settingsByFile: [[String: String]] = []
        for name in ["clash-verge.yaml", "config.yaml"] {
            if let contents = try? String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) {
                settingsByFile.append(settings(contents))
            }
        }
        let configuredSockets = settingsByFile.compactMap { $0["external-controller-unix"] }
        let sockets = configuredSockets + [
            FileManager.default.temporaryDirectory.appendingPathComponent("verge-mihomo.sock").path,
            "/var/run/clash-verge-service/users/\(getuid())/verge-mihomo.sock"
        ]
        var candidates = sockets.compactMap { path -> ControllerEndpoint? in
            guard path.hasPrefix("/"),
                  let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  attrs[.type] as? FileAttributeType == .typeSocket else { return nil }
            return ControllerEndpoint(path: path)
        }
        for settings in settingsByFile {
            guard let address = settings["external-controller"],
                  let endpoint = TcatController.localEndpoint(address) else { continue }
            candidates.append(ControllerEndpoint(path: endpoint, secret: settings["secret"]))
        }
        return candidates
    }
}

final class ProxyTrafficMeter {
    private var accounting = ProxyAccounting()
    private var cachedEndpoints: [(name: String, candidates: [ControllerEndpoint])] = []
    private var endpointsChecked = Date.distantPast
    private var preferred: [String: String] = [:]
    private var retryAfter: [String: Date] = [:]
    private var failures: [String: Int] = [:]
    private let disabled: Bool
    private let customEndpoints: [(name: String, path: String)]?
    private var observedIDs: Set<String> = []
    private var allowed: Set<String> = []
    private var lastLookup = Date.distantPast
    private var lastPrune = Date.distantPast

    init(disabled: Bool = false, endpoints: [(name: String, path: String)]? = nil) {
        self.disabled = disabled
        customEndpoints = endpoints
    }

    func resetBaseline() {
        accounting = ProxyAccounting(); observedIDs.removeAll()
    }
    func invalidateEndpoints() {
        endpointsChecked = .distantPast; lastLookup = .distantPast
        preferred.removeAll(); failures.removeAll(); retryAfter.removeAll()
    }
    func nextRetryDelay() -> Double {
        let now = Date()
        let next = cachedEndpoints.compactMap { retryAfter[$0.name] }.min()
        return max(0.25, min(5, next?.timeIntervalSince(now) ?? 5))
    }

    private func endpoints() -> [(name: String, candidates: [ControllerEndpoint])] {
        if let custom = customEndpoints { return custom.map { ($0.name, [ControllerEndpoint(path: $0.path)]) } }
        if (0..<5).contains(Date().timeIntervalSince(endpointsChecked)) { return cachedEndpoints }
        endpointsChecked = Date()
        let support = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        let clash = support.appendingPathComponent("io.github.clash-verge-rev.clash-verge-rev")
        var candidates: [(String, [ControllerEndpoint])] = []
        if let local = TcatController.endpoint() { candidates.append(("二猫云", [ControllerEndpoint(path: local)])) }
        let clashEndpoints = ClashController.endpoints(in: clash)
        if !clashEndpoints.isEmpty { candidates.append(("Clash Verge", clashEndpoints)) }
        cachedEndpoints = candidates
        return cachedEndpoints
    }

    func sample(sockets: [FlowReading], allowedPaths: Set<String> = [], ambiguousPaths: Set<String> = []) -> ProxySample {
        sample(forceLookup: true) {
            ProxyOwnership(sockets: sockets, allowedPaths: allowedPaths, ambiguousPaths: ambiguousPaths)
        }
    }
    func sample(forceLookup: Bool = false, resolve: () -> ProxyOwnership) -> ProxySample {
        sample(forceLookup: forceLookup, resolvePaths: { _ in resolve() })
    }
    func sample(forceLookup: Bool = false, resolvePaths: (Set<String>?) -> ProxyOwnership) -> ProxySample {
        if disabled { return ProxySample(status: "测试隔离：不读取真实代理") }
        var result = ProxySample(), all: [ProxyRecord] = [], names: [String] = []
        let now = result.captured
        // Prune before deciding which rows can skip metadata. An expired
        // owner must be resolved against the sockets of this same sample.
        if !(0..<300).contains(now.timeIntervalSince(lastPrune)) {
            accounting.prune(before: now.addingTimeInterval(-900))
            lastPrune = now
        }
        let fullScan = forceLookup || !(0..<5).contains(now.timeIntervalSince(lastLookup))
        var sampledPaths: Set<String> = [], ids: Set<String> = []
        for source in endpoints() {
            guard Date() >= retryAfter[source.name, default: .distantPast] else { continue }
            let previous = preferred[source.name]
            let ordered = source.candidates.filter { $0.path == previous } + source.candidates.filter { $0.path != previous }
            var found = false
            for endpoint in ordered {
                guard !sampledPaths.contains(endpoint.path) else { continue }
                guard let (status, data) = ProxyHTTP.request(endpoint.path, secret: endpoint.secret),
                      status == 200, let frame = ProxyFrame.read(data, context: .init(source: source.name,
                          seen: fullScan ? [] : observedIDs, excluded: ids, accounting: accounting)) else { continue }
                sampledPaths.insert(endpoint.path)
                preferred[source.name] = endpoint.path
                failures[source.name] = 0
                names.append(source.name)
                // Two local controllers can expose the same core a few ms
                // apart, with different byte counters for an identical UUID.
                // Pick one controller per UUID; preserve intra-source ambiguity.
                if ids.isEmpty { ids = frame.ids } else { ids.formUnion(frame.ids) }
                if all.isEmpty { all = frame.records } else { all.append(contentsOf: frame.records) }
                found = true
                break
            }
            if !found {
                preferred[source.name] = nil
                let count = min(5, failures[source.name, default: 0] + 1)
                failures[source.name] = count
                retryAfter[source.name] = Date().addingTimeInterval(min(5, 0.25 * pow(2, Double(count))))
            }
        }
        guard !names.isEmpty else { return result }
        result.captured = Date()
        // Preserve the sub-second counter stream without enumerating every
        // process and socket for each update of an already known connection.
        let lookupIDs = fullScan ? ids : ids.subtracting(observedIDs)
        observedIDs = ids
        var ownership: ProxyOwnership?
        if !lookupIDs.isEmpty {
            // Most controllers already identify the executable. For a new
            // connection, inspect only that image's peers. A missing path
            // requires an exact source socket lookup across all candidates.
            var paths: Set<String>? = []
            for row in all {
                guard lookupIDs.contains(row.id), accounting.owners[row.id] == nil else { continue }
                guard let path = row.metadata?.processPath, !path.isEmpty else { paths = nil; break }
                paths?.insert(path)
            }
            let current = resolvePaths(paths)
            ownership = current; allowed = current.allowedPaths
            if fullScan { lastLookup = now }
        }
        let measured = accounting.ingestRecords(all, sockets: ownership?.sockets ?? [], allowedPaths: allowed,
                                         ambiguousPaths: ownership?.ambiguousPaths ?? [], lookupIDs: lookupIDs)
        result.deltas = measured.deltas
        result.matches = measured.matches
        result.available = true
        result.status = names.joined(separator: " / ") + " 出站统计已连接 · \(measured.matches) 条 Codex 连接 · 0.25 秒采样"
        return result
    }
}

import CoreFoundation

func proxyTrafficSelfTests() {
    precondition(TcatController.localEndpoint("127.0.0.1:9090") == "loopback:9090")
    for address in ["0.0.0.0:9090", "example.com:9090", "127.0.0.1:0", "127.0.0.1:65536", "127.0.0.1:9090/path", ""] {
        precondition(TcatController.localEndpoint(address) == nil)
    }
    let now = Date(), socket = FlowReading(key: "local", group: "Codex", bytes: ByteTotals(), eligible: false,
        proxySource: "tcp|127.0.0.1|12345", ownerIdentity: "42:birth")
    let formatter = ISO8601DateFormatter()
    func connection(_ id: String, _ upload: Int, _ download: Int, port: Int = 12345, age: Double = 60, ip: String = "1.2.3.4") -> [String: Any] {
        ["id": id, "start": formatter.string(from: now.addingTimeInterval(age)), "upload": upload, "download": download,
         "metadata": ["network": "tcp", "sourceIP": "127.0.0.1", "sourcePort": String(port), "destinationIP": ip], "chains": ["PROXY"]]
    }
    var meter = ProxyAccounting(startedAt: now)
    let old = connection("old", 5000, 9000, age: -600)
    precondition(meter.ingest([old], sockets: [socket]).deltas.isEmpty)
    let new = connection("new", 10, 100)
    let result = meter.ingest([connection("old", 5005, 9020, age: -600), new, new, connection("other", 999999, 999999, port: 999), connection("lan", 999999, 999999, ip: "192.168.1.1")], sockets: [socket])
    precondition(result.deltas["Codex"]!.total == 135 && result.matches == 2)
    precondition(meter.ingest([new], sockets: []).deltas.isEmpty)
    precondition(meter.ingest([connection("new", 11, 110)], sockets: []).deltas["Codex"]!.total == 11)
    let other = FlowReading(key: "ambiguous", group: "Other", bytes: ByteTotals(), eligible: false,
        proxySource: socket.proxySource, ownerIdentity: "99:birth", canAttributeProxy: false)
    precondition(meter.ingest([connection("ambiguous", 9000, 9000)], sockets: [socket, other]).deltas.isEmpty)
    precondition(meter.ingest([connection("other-only", 9000, 9000)], sockets: [other]).deltas.isEmpty)
    precondition(ProxySocketKey.make(network: "TCP", host: "::ffff:127.0.0.1", port: 12345) == socket.proxySource)
    precondition(ProxyAccounting.publicDestination(["destinationIP": "198.18.0.98", "host": "example.com"]))
    precondition(!ProxyAccounting.publicDestination(["destinationIP": "198.18.0.98", "host": "nas.local"]))
    precondition(!ProxyAccounting.publicDestination(["destinationIP": "198.18.0.98", "host": "nas.home.arpa."]))
    precondition(!ProxyAccounting.publicDestination(["destinationIP": "198.18.0.98"]))
    precondition(!ProxyAccounting.publicDestination(["destinationIP": "192.168.1.2", "host": "example.com"]))
    var fakeCounter = ProxyAccounting(startedAt: now)
    var fakeConnection = connection("fake-public", 10, 100, ip: "198.18.0.98")
    var fakeMetadata = fakeConnection["metadata"] as! [String: Any]; fakeMetadata["host"] = "example.com"; fakeConnection["metadata"] = fakeMetadata
    precondition(fakeCounter.ingest([fakeConnection], sockets: [socket]).deltas["Codex"]?.total == 110)
    var paths = ProxyAccounting(startedAt: now)
    var byPath = connection("by-path", 10, 100)
    var metadata = byPath["metadata"] as! [String: Any]; metadata["processPath"] = "/app/codex"; byPath["metadata"] = metadata
    precondition(paths.ingest([byPath], sockets: [], allowedPaths: ["/app/codex"]).deltas["应用进程"]?.total == 110)
    var ambiguousPath = ProxyAccounting(startedAt: now)
    precondition(ambiguousPath.ingest([byPath], sockets: [], allowedPaths: ["/app/codex"], ambiguousPaths: ["/app/codex"]).deltas.isEmpty)
    var excludedSocket = socket; excludedSocket.canAttributeProxy = false
    precondition(ambiguousPath.ingest([byPath], sockets: [excludedSocket], allowedPaths: ["/app/codex"], ambiguousPaths: ["/app/codex"]).deltas.isEmpty)
    precondition(ambiguousPath.ingest([byPath], sockets: [excludedSocket], allowedPaths: ["/app/codex"]).deltas.isEmpty)
    precondition(ambiguousPath.ingest([byPath], sockets: [socket], allowedPaths: ["/app/codex"], ambiguousPaths: ["/app/codex"]).deltas["Codex"]?.total == 110)
    var wrongApp = ProxyAccounting(startedAt: now)
    precondition(wrongApp.ingest([byPath], sockets: [socket], allowedPaths: ["/different/app"]).deltas.isEmpty)
    precondition(ProxyHTTP.connections(Data("{\"connections\":null}".utf8))?.isEmpty == true)
    precondition(ProxyHTTP.connections(Data("{\"connections\":[]}".utf8))?.isEmpty == true)
    precondition(ProxyHTTP.connections(Data("{}".utf8)) == nil)
    var retired = ProxyAccounting(startedAt: now.addingTimeInterval(-7200))
    let oldID = connection("retire", 100, 100, age: -3600)
    precondition(retired.ingest([oldID], sockets: [socket]).deltas["Codex"]?.total == 200)
    retired.prune(before: now.addingTimeInterval(1))
    precondition(retired.owners.isEmpty && retired.counters.previous.isEmpty)
    precondition(retired.ingest([oldID], sockets: [socket]).deltas.isEmpty)
    precondition(retired.ingest([connection("retire", 100, 120, age: -3600)], sockets: [], lookupIDs: []).deltas["Codex"]?.total == 20)
    let fd = socketForProxySelfTest()
    defer { Darwin.close(fd) }
    var local = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
    _ = withUnsafeMutablePointer(to: &local) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
    let selfPID = Int(getpid()), port = Int(UInt16(bigEndian: local.sin_port))
    let localProcess = TrafficProcess(pid: selfPID, parent: 1, identity: "test", path: "/test")
    precondition(ProcessSockets.read([selfPID: localProcess], selected: [selfPID]).contains { $0.proxySource == "tcp|127.0.0.1|\(port)" && $0.canAttributeProxy })
    var known = [selfPID: localProcess], selected = known
    let child = Process(); child.executableURL = URL(fileURLWithPath: "/bin/sleep"); child.arguments = ["2"]
    try! child.run()
    ProcessSockets.discoverChildren(all: &known, selected: &selected)
    precondition(selected[Int(child.processIdentifier)]?.parent == selfPID)
    precondition(selected[Int(child.processIdentifier)]?.birthMicros != nil)
    child.terminate(); child.waitUntilExit()
    print("PASS: native IPv4 socket ownership, empty proxy API, metadata attribution, shared executable and own-helper exclusion")
    print("PASS: proxy outbound UUID counters, exact socket attribution, no local/other-app totals, baseline, deduplication and ambiguous-owner exclusion")
}

private func socketForProxySelfTest() -> Int32 {
    let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
    precondition(fd >= 0)
    var local = sockaddr_in()
    local.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); local.sin_family = sa_family_t(AF_INET)
    local.sin_addr.s_addr = inet_addr("127.0.0.1")
    let bound = withUnsafePointer(to: &local) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    precondition(bound == 0)
    return fd
}
