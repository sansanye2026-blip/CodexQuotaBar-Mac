import Foundation
import Darwin

// Offline regression and performance checks. No real process lists, proxy
// preferences, network endpoints, or traffic-history files are accessed.
private func cpuMilliseconds(since start: clock_t) -> Double {
    Double(clock() - start) * 1_000 / Double(CLOCKS_PER_SEC)
}

private func measure(_ label: String, cycles: Int, action: () -> Int) {
    var checksum = 0
    let start = clock()
    for _ in 0..<cycles { checksum &+= autoreleasepool(invoking: action) }
    let micros = cpuMilliseconds(since: start) * 1_000 / Double(cycles)
    print("\(label)  \(String(format: "%.2f", micros)) µs/cycle  × \(cycles)  checksum \(checksum)")
}

// Independent, deliberately simple reference implementation. Every process
// inherits its parent's status. Exclusion takes priority over selection.
private func referenceSelection(
    _ table: [Int: TrafficProcess], roots: [String], known: Set<String>, rootPIDs: Set<Int>
) -> Set<Int> {
    var excluded = Set(table.values.filter { $0.path.contains("/Codex额度条.app/") }.map(\.pid))
    var selected = Set(table.values.filter { row in
        if !rootPIDs.isEmpty { return rootPIDs.contains(row.pid) }
        return roots.contains { row.path.hasPrefix($0) } || row.path.hasSuffix("/codex") || known.contains(row.identity)
    }.map(\.pid))
    while true {
        let originalCount = excluded.count + selected.count
        for row in table.values {
            if excluded.contains(row.parent) { excluded.insert(row.pid) }
            if selected.contains(row.parent) { selected.insert(row.pid) }
        }
        if excluded.count + selected.count == originalCount { break }
    }
    return selected.subtracting(excluded)
}

private func testProcessAttribution() {
    let roots = ["fixtures/Target.app/"]
    var table: [Int: TrafficProcess] = [:]
    var lines = [",interface,bytes_in,bytes_out,"]
    for i in 1...1_400 {
        let path: String
        switch i {
        case 1: path = roots[0] + "main"
        case 8: path = "fixtures/Codex额度条.app/monitor"
        case 10, 16: path = "fixtures/bin/codex"
        default: path = "fixtures/bin/worker-\(i % 29)"
        }
        let pid = 1_000_000 + i
        let parent = i <= 400 && i > 1 ? 1_000_000 + i / 2 : 0
        table[pid] = TrafficProcess(pid: pid, parent: parent, identity: "\(pid):0", path: path)
        if i.isMultiple(of: 3) {
            lines.append("codex.\(pid),,100,200,")
            lines.append("tcp4 10.0.0.2:\(i)<->1.2.3.4:443,en0,100,200,")
            lines.append("tcp4 127.0.0.1:\(i)<->127.0.0.1:7890,lo0,100,200,")
        }
    }
    let request: Set<String> = ["fixtures/bin/worker-5", "fixtures/bin/worker-1"]
    for pids in [Set<Int>(), [1_000_008, 1_000_001], [1_000_027], [1_000_002, 1_000_005]] {
        let known: Set<String> = ["1000820:0"]
        let expected = referenceSelection(table, roots: roots, known: known, rootPIDs: pids)
        let actual = TrafficIndex.select(table, roots: roots, known: known, rootPIDs: pids)
        precondition(Set(actual.keys) == expected, "Process scope changed")
        precondition(!expected.contains(1_000_016), "A monitor-launched codex process leaked into the result")
        let paths = Set(actual.values.map(\.path))
        let peers = table.values.filter { paths.contains($0.path) }
        var ambiguous = Set(peers.filter { !expected.contains($0.pid) }.map(\.path))
        ambiguous.formUnion(paths.filter { path in !roots.contains { path.hasPrefix($0) } })
        for subset: Set<String>? in [nil, [], request, ["fixtures/not-present"]] {
            let found = TrafficIndex.peers(table, selected: actual, roots: roots, requested: subset)
            let candidates = Set(peers.filter { subset?.contains($0.path) != false }.map(\.pid))
            precondition(found.paths == paths && found.ambiguous == ambiguous)
            precondition(Set(found.candidates.keys) == candidates, "Missing socket candidate")
        }
    }

    let selected = TrafficIndex.select(table, roots: roots, known: [], rootPIDs: [])
    measure("Process tree", cycles: 40) {
        TrafficIndex.select(table, roots: roots, known: [], rootPIDs: []).count
    }
    measure("Shared paths", cycles: 120) {
        let peers = TrafficIndex.peers(table, selected: selected, roots: roots, requested: request)
        return peers.paths.count + peers.ambiguous.count + peers.candidates.count
    }

    let csv = Data((lines.joined(separator: "\n") + "\n").utf8)
    var parser = NettopParser(processes: selected, allProcesses: table)
    let expectedDirect = selected.keys.filter { ($0 - 1_000_000).isMultiple(of: 3) }.count
    measure("CSV", cycles: 22) {
        parser.beginSnapshot()
        parser.parse(csv)
        guard let rows = parser.finishSnapshot() else { preconditionFailure("Invalid CSV") }
        let direct = rows.filter(\.eligible).count
        let proxy = rows.filter { $0.proxySource != nil }.count
        precondition(direct == expectedDirect && proxy == 1_400 / 3)
        return rows.count + direct + proxy
    }
}

private func testCounters() {
    var inputs = (0..<220).map {
        FlowReading(key: "proxy:\($0)", group: "test", bytes: ByteTotals(received: UInt64($0), sent: 120))
    }
    inputs += [inputs[0], inputs[100], inputs[99]]
    var flow = FlowAccumulator()
    measure("Duplicate counters", cycles: 500) {
        let changes = flow.ingest(inputs)
        precondition(changes.isEmpty && flow.previous.count == 220)
        return flow.previous.count
    }
    let collision = FlowReading(key: "proxy:0", group: "test", bytes: ByteTotals(received: 999_000))
    precondition(flow.ingest(inputs + [collision]).isEmpty)
    precondition(flow.ingest(inputs).isEmpty)
    precondition(flow.ingest([FlowReading(key: "proxy:0", group: "test", bytes: ByteTotals(received: 1, sent: 122))])["test"]?.total == 3)
}

// Two controller IDs must not be guessed from a shared source. A long-lived
// UUID is counted by increments, including recovery from a temporary gap.
private func testProxyAccounting() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let socket = FlowReading(key: "local", group: "target", bytes: ByteTotals(), eligible: false,
                             proxySource: "tcp|127.0.0.1|15678", ownerIdentity: "pid:birth")
    var other = socket
    other.ownerIdentity = "other:birth"
    other.canAttributeProxy = false
    func row(_ id: String, _ down: Int, host: String = "1.2.3.4", started: Int = 20) -> [String: Any] {
        let meta: [String: Any] = ["network":"tcp", "sourceIP":"127.0.0.1", "sourcePort":"15678", "destinationIP":host]
        let start = ISO8601DateFormatter().string(from: now.addingTimeInterval(Double(started)))
        return ["id":id, "metadata":meta, "start":start, "download":down, "upload":0, "chains":["PROXY"]]
    }
    var accounting = ProxyAccounting(startedAt: now)
    precondition(accounting.ingest([row("prior", 200, started: -20)], sockets: [socket]).deltas.isEmpty)
    precondition(accounting.ingest([row("prior", 220, started: -20)], sockets: []).deltas["target"]?.total == 20)
    precondition(accounting.ingest([row("shared", 999)], sockets: [other, socket]).deltas.isEmpty)
    precondition(accounting.ingest([row("lan", 999, host: "192.168.0.10")], sockets: [socket]).deltas.isEmpty)
    precondition(accounting.ingest([row("short", 83)], sockets: [socket]).deltas["target"]?.total == 83)
    precondition(accounting.ingest([], sockets: []).deltas.isEmpty)
    precondition(accounting.ingest([row("short", 95)], sockets: []).deltas["target"]?.total == 12)
}

private func stress() {
    let process = TrafficProcess(pid: 42, parent: 1, identity: "42:process", path: "fixtures/bin/codex")
    var data = Data(",interface,bytes_in,bytes_out,\ncodex.42,,1024,2048,\n".utf8)
    for i in 1...30_000 {
        let row = i.isMultiple(of: 2)
            ? "tcp4 1.1.1.1:\(i)<->2.2.2.2:443,en0,100,200,"
            : "tcp6 ::1.\(i)<->::1.7890,lo0,40,100,"
        data.append(contentsOf: (row + "\n").utf8)
    }
    var parser = NettopParser(processes: [42:process], allProcesses: [42:process])
    parser.beginSnapshot()
    let start = clock()
    parser.parse(data)
    guard let rows = parser.finishSnapshot() else { preconditionFailure("Invalid CSV") }
    var counters = FlowAccumulator()
    precondition(counters.ingest(rows).isEmpty)
    precondition(rows.count == 30_000 && counters.previous.count == 30_000)
    let direct = rows.filter(\.eligible).count
    let proxy = rows.filter { $0.proxySource != nil }.count
    precondition(direct == 15_000 && proxy == 15_000)
    print("PASS  30,000 rows  direct \(direct)  proxy sources \(proxy)  \(String(format: "%.2f", cpuMilliseconds(since: start))) ms CPU")
}

if CommandLine.arguments.contains("--stress") {
    stress()
} else {
    trafficSelfTests()
    testProcessAttribution()
    testCounters()
    testProxyAccounting()
    print("PASS  shared paths, process trees, CSV, proxy ownership and repeated counters")
}
