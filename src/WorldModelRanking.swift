import Foundation
import CoreFoundation

// One atomic edition for the two tabs. No account information is sent to the publisher.
struct RankingSnapshot: Codable, Equatable {
    struct Record: Codable, Equatable {
        let model: String
        let tier: String
        let vendor: String
        let score: Double
        let cost: Double?
        let seconds: Double?
        let release: String?
        var key: String { model + "|" + tier }
        var price: String {
            guard let cost else { return "" }
            return String(format: cost > 0 && cost < 0.1 ? "%.4f" : "%.2f", cost)
        }
    }
    let version: String
    let asOf: Date
    let checked: Date
    let codex: [Record]
    let world: [Record]

    enum Issue: String, LocalizedError {
        case format = "来源格式变化"
        case partial = "榜单数据不完整"
        case rollback = "来源返回较旧版本"
        case invalidDate = "来源时间异常"
        case response = "榜单访问受限"
        case offline = "榜单连接失败"
        case save = "本地缓存写入失败"
        var errorDescription: String? { rawValue }
    }
    static let base = "https://artificialanalysis.ai"
    static let worldURL = base + "/leaderboards/models"
    static let codexURL = base + "/providers/openai"
    static let interval: Double = 12 * 3600
    // A successful download and a newer edition are different things. Compare
    // editions the same way when loading the cache and accepting a download.
    fileprivate func verifyEdition(after old: RankingSnapshot) throws {
        guard version.compare(old.version, options: .numeric) != .orderedAscending,
              asOf >= old.asOf else { throw Issue.rollback }
        guard world.count * 4 >= old.world.count * 3, codex.count * 4 >= old.codex.count * 3 else { throw Issue.partial }
    }
    func verify(after old: RankingSnapshot? = nil) throws {
        guard version.range(of: #"^\d+\.\d+(?:\.\d+)?$"#, options: .regularExpression) != nil else { throw Issue.format }
        guard asOf <= checked.addingTimeInterval(600), checked <= Date().addingTimeInterval(600),
              asOf.timeIntervalSince1970 > 0 else { throw Issue.invalidDate }
        let releaseDate = DateFormatter()
        releaseDate.locale = Locale(identifier: "en_US_POSIX")
        releaseDate.timeZone = TimeZone(secondsFromGMT: 0)
        releaseDate.dateFormat = "yyyy-MM-dd"
        for (records, minimum) in [(world, 35), (codex, 14)] {
            guard (minimum...1000).contains(records.count), Set(records.map(\.key)).count == records.count,
                  records.filter({ $0.cost != nil }).count > records.count / 2,
                  records.filter({ $0.seconds != nil }).count > records.count / 2,
                  records.filter({ $0.release != nil }).count > records.count / 2,
                  zip(records, records.dropFirst()).allSatisfy({ $0.score >= $1.score }) else { throw Issue.partial }
            for r in records {
                guard !r.model.isEmpty, !r.vendor.isEmpty, r.model.count <= 120, r.vendor.count <= 80, r.tier.count <= 42,
                      (r.model + r.vendor + r.tier).rangeOfCharacter(from: .controlCharacters) == nil,
                      (0...200).contains(r.score), (0...1000000).contains(r.cost ?? 0),
                      (0...10000000).contains(r.seconds ?? 0) else { throw Issue.format }
                if let date = r.release {
                    guard date.utf8.count == 10, let parsed = releaseDate.date(from: date),
                          releaseDate.string(from: parsed) == date else { throw Issue.format }
                }
            }
        }
        guard codex.allSatisfy({ $0.vendor == "OpenAI" && $0.model.hasPrefix("GPT-") && !$0.tier.isEmpty }),
              world.contains(where: { $0.vendor == "OpenAI" }) else { throw Issue.partial }
        if let old {
            try verifyEdition(after: old)
            guard checked >= old.checked else { throw Issue.rollback }
        }
    }
    func accepting(after old: RankingSnapshot?) throws -> RankingSnapshot {
        // CDN edges can serve the identical edition with different Date/Age headers.
        // Reconfirm an identical edition without moving its source timestamp backwards.
        guard let old, old.version == version, old.asOf > asOf, old.world == world, old.codex == codex else {
            try verify(after: old); return self
        }
        let confirmed = RankingSnapshot(version: version, asOf: old.asOf, checked: checked, codex: codex, world: world)
        try confirmed.verify(after: old)
        return confirmed
    }
    func write(to url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
    static func read(_ url: URL, after old: RankingSnapshot? = nil) -> RankingSnapshot? {
        guard let data = try? Data(contentsOf: url), data.count < 2_000_000,
              let value = try? JSONDecoder().decode(Self.self, from: data),
              (try? value.verify(after: old)) != nil else { return nil }
        return value
    }
    static let bundled: RankingSnapshot = {
        let candidates = [Bundle.main.url(forResource: "Rankings", withExtension: "json"),
                          Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("Rankings.json")]
        for case let path? in candidates { if let snapshot = read(path) { return snapshot } }
        // A missing resource must not bring down the actual quota monitor.
        return RankingSnapshot(version: "—", asOf: .distantPast, checked: .distantPast, codex: [], world: [])
    }()
}

// Read the public, server-rendered data as JSON. Never evaluate downloaded code.
enum RankingFeed {
    typealias Record = RankingSnapshot.Record
    typealias Issue = RankingSnapshot.Issue
    typealias Object = [String: Any]
    static func payload(_ data: Data) throws -> String {
        guard data.count < 8_000_000, let html = String(data: data, encoding: .utf8) else { throw Issue.format }
        var text = "", start = html.startIndex
        while let marker = html.range(of: "self.__next_f.push([1,", range: start..<html.endIndex),
              let end = html.range(of: ")</script>", range: marker.upperBound..<html.endIndex) {
            let chunk = Data(html[html.index(marker.upperBound, offsetBy: -3)..<end.lowerBound].utf8)
            guard let array = try JSONSerialization.jsonObject(with: chunk) as? [Any],
                  array.count == 2, let part = array[1] as? String else { throw Issue.format }
            text.append(part); start = end.upperBound
        }
        guard !text.isEmpty else { throw Issue.format }
        return text
    }
    static func objects(_ key: String, in text: String) throws -> [Object] {
        guard let start = text.range(of: "\"\(key)\":[")?.upperBound else { throw Issue.format }
        let bytes = text.utf8
        var depth = 1, string = false, escaped = false
        for pos in bytes[start...].indices {
            let byte = bytes[pos]
            if escaped { escaped = false; continue }
            if string && byte == 92 { escaped = true; continue }
            if byte == 34 { string.toggle(); continue }
            if string { continue }
            if byte == 91 { depth += 1 }
            if byte == 93 { depth -= 1 }
            if depth == 0 {
                let data = Data(bytes[bytes.index(before: start)...pos])
                guard let result = try JSONSerialization.jsonObject(with: data) as? [Object] else { throw Issue.format }
                return result
            }
        }
        throw Issue.format
    }
    static func version(_ text: String) throws -> String {
        let prefix = "Artificial Analysis Intelligence Index v"
        let match = #"Artificial Analysis Intelligence Index v[0-9]+\.[0-9]+(?:\.[0-9]+)?"#
        let contexts = [#"","shortName":"Artificial Analysis Intelligence Index""#, #""\],"evaluationName":"Artificial Analysis Intelligence Index""#]
        for context in contexts {
            if let range = text.range(of: match + context, options: .regularExpression) {
                return String(text[range].dropFirst(prefix.count).prefix(while: { $0.isNumber || $0 == "." }))
            }
        }
        throw Issue.format
    }
    static func parse(world: Data, provider: Data, asOf: Date, checked: Date = Date()) throws -> RankingSnapshot {
        let a = try payload(world), b = try payload(provider)
        let v = try version(a)
        guard try version(b) == v else { throw Issue.partial }
        var dates: [String: String] = [:]
        for item in try objects("releases", in: a) {
            if let slug = item["slug"] as? String, let date = item["releaseDate"] as? String { dates[slug] = date }
        }
        func number(_ field: Any?) throws -> Double? {
            guard let field, !(field is NSNull) else { return nil }
            guard let n = field as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite else { throw Issue.format }
            return n.doubleValue
        }
        func standard(_ tier: String) -> Bool {
            !tier.isEmpty && !tier.contains("(") && !tier.contains(")") && !tier.contains(",") &&
                !["fast", "ultrafast", "flex"].contains(tier.lowercased())
        }
        func sorted(_ records: [Record]) -> [Record] {
            records.sorted { $0.score == $1.score ? $0.key < $1.key : $0.score > $1.score }
        }
        var byTier: [String: Record] = [:], releases: [String: Record] = [:]
        var modelDates: [String: String] = [:]
        for item in try objects("initialModels", in: a) {
            guard let score = try number(item["intelligenceIndex"]), item["deprecated"] as? Bool == false else { continue }
            guard let release = item["release"] as? Object, let slug = release["slug"] as? String, let name = release["name"] as? String,
                  let vendor = item["modelCreatorName"] as? String else { throw Issue.format }
            let tier = item["suffix"] as? String ?? ""
            let row = try Record(model: name, tier: tier, vendor: vendor, score: score,
                             cost: number(item["intelligenceIndexCostPerTask"]), seconds: number(item["intelligenceIndexTimePerTask"]), release: dates[slug])
            modelDates[name] = dates[slug]
            if vendor == "OpenAI", name.hasPrefix("GPT-"), standard(tier) { byTier[row.key] = row }
            if let previous = releases[slug], previous.score >= score { continue }
            releases[slug] = row
        }
        // Standard endpoints only. Exclude Fast, Flex, and other duplicate price variants.
        var endpoints = Set<String>()
        for item in try objects("hostModels", in: b) {
            guard let model = item["model"] as? Object, let name = model["name"] as? String,
                  let score = try number(model["intelligenceIndex"]), name.hasPrefix("GPT-"),
                  let sep = name.range(of: " ("), name.last == ")" else { continue }
            let title = String(name[..<sep.lowerBound])
            let tier = String(name[sep.upperBound...].dropLast())
            guard standard(tier) else { continue }
            if let slug = item["slug"] as? String, ["_fast", "_ultrafast", "_flex"].contains(where: { slug.lowercased().hasSuffix($0) }) { continue }
            if let creator = model["creator"] as? Object, let vendor = creator["name"] as? String, vendor != "OpenAI" { throw Issue.format }
            let key = title + "|" + tier
            guard endpoints.insert(key).inserted else { throw Issue.partial }
            let date = ((model["release"] as? Object)?["slug"] as? String).flatMap { dates[$0] } ?? modelDates[title]
            let rawCost = item["intelligenceIndexCostPerTask"]
            if let rawCost, !(rawCost is NSNull || rawCost is Object) { throw Issue.format }
            let match = byTier[key]
            let row = try Record(model: title, tier: tier, vendor: "OpenAI", score: score,
                                 cost: number((rawCost as? Object)?["total"]) ?? match?.cost,
                                 seconds: number(item["intelligenceIndexTimePerTask"]) ?? match?.seconds, release: date)
            if let match {
                guard abs(match.score - score) <= 0.1, match.score.rounded() == score.rounded(),
                      match.cost == nil || match.price == row.price else { throw Issue.partial }
            }
            byTier[key] = row
        }
        guard !endpoints.isEmpty else { throw Issue.partial }
        let snapshot = RankingSnapshot(version: v, asOf: asOf, checked: checked,
                                       codex: sorted(Array(byTier.values)), world: sorted(Array(releases.values)))
        try snapshot.verify()
        return snapshot
    }

    // One collector per task, with callbacks serialized by URLSession. The
    // stream carries one completed page, never a queue of unbounded chunks.
    private final class PageCollector: NSObject, URLSessionDataDelegate {
        typealias Output = AsyncThrowingStream<(Data, Date), Error>
        private let output: Output.Continuation
        private var body = Data()
        private var asOf: Date?
        private var rejection: Issue?

        init(_ output: Output.Continuation) { self.output = output }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            rejection = .response
            completionHandler(nil)
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard rejection == nil, response.url == dataTask.originalRequest?.url,
                      let http = response as? HTTPURLResponse, http.statusCode == 200,
                      response.mimeType == "text/html", response.expectedContentLength < 8_000_000 else {
                    throw Issue.response
                }
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX"); parser.timeZone = TimeZone(secondsFromGMT: 0)
                parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                guard let stamp = parser.date(from: http.value(forHTTPHeaderField: "Date") ?? "") else { throw Issue.invalidDate }
                asOf = try RankingFeed.sourceDate(stamp: stamp, age: http.value(forHTTPHeaderField: "Age"), received: Date())
                completionHandler(.allow)
            } catch {
                rejection = error as? Issue ?? .response
                completionHandler(.cancel)
            }
        }
        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard rejection == nil else { return }
            // Enforce the cap on decoded bytes even for gzip or chunked HTML.
            guard data.count < 8_000_000 - body.count else {
                rejection = .format
                body = Data()
                dataTask.cancel()
                return
            }
            body.append(data)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let rejection { output.finish(throwing: rejection) }
            else if let error { output.finish(throwing: error) }
            else if let asOf { output.yield((body, asOf)); output.finish() }
            else { output.finish(throwing: Issue.response) }
            body = Data()
        }
    }
    // An intermediary can preserve Date while incrementing Age. Subtracting
    // Age from Date then makes a single, unchanged edition get older each read.
    static func sourceDate(stamp: Date, age: String?, received: Date) throws -> Date {
        guard let age = TimeInterval(age ?? "0"), age.isFinite, age >= 0,
              stamp.timeIntervalSince(received) <= 600 else { throw Issue.invalidDate }
        let asOf = min(stamp, received.addingTimeInterval(-age))
        guard received.timeIntervalSince(asOf) < 48 * 3600 else { throw Issue.invalidDate }
        return asOf
    }
    private static func fetch(_ url: String, _ session: URLSession) async throws -> (Data, Date) {
        let request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        let task = session.dataTask(with: request)
        let pages = PageCollector.Output { output in
            // The task retains its delegate until completion. The cancellation
            // hook must not keep the task alive via the stream continuation.
            output.onTermination = { [weak task] reason in
                if case .cancelled = reason { task?.cancel() }
            }
            task.delegate = PageCollector(output)
            task.resume()
        }
        var iterator = pages.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        return result
    }
    static func load(after prior: RankingSnapshot?) async throws -> RankingSnapshot {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForResource = 25
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        async let world = fetch(RankingSnapshot.worldURL, session)
        async let openAI = fetch(RankingSnapshot.codexURL, session)
        let (a,b) = try await (world, openAI)
        let result = try parse(world: a.0, provider: b.0, asOf: min(a.1, b.1))
        return try result.accepting(after: prior)
    }
}

// All state is confined to the main queue. Only immutable snapshots cross queues.
final class RankingStore: @unchecked Sendable {
    static let shared = RankingStore()
    private let cache: URL
    private(set) var current: RankingSnapshot
    private(set) var busy = false
    private(set) var error: String?
    private var attempted:TimeInterval = -.infinity
    var onChange: (() -> Void)?
    init(cache: URL? = nil) {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/CodexQuotaBar")
        self.cache = cache ?? dir.appendingPathComponent("rankings-v1.json")
        let seed = RankingSnapshot.bundled
        if let cached = RankingSnapshot.read(self.cache),
           seed.world.isEmpty || ((try? cached.verifyEdition(after: seed)) != nil &&
            (cached.version != seed.version || cached.asOf > seed.asOf || cached.checked > seed.checked)) {
            current = cached
        } else { current = seed }
    }
    func refresh(force: Bool = false) {
        let elapsed=Date().timeIntervalSince(current.checked)
        let uptime=ProcessInfo.processInfo.systemUptime
        guard !busy, force || ((elapsed >= RankingSnapshot.interval || elapsed < -600) && uptime-attempted >= 600) else { return }
        busy = true; attempted = uptime; error = nil; onChange?()
        let old = current, file = cache
        Task.detached(priority: .utility) { [weak self] in
            do {
                let value = try await RankingFeed.load(after: old.world.isEmpty ? nil : old)
                var saved = true
                do {
                    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try value.write(to: file)
                } catch { saved = false }
                let warning = saved ? nil : RankingSnapshot.Issue.save.rawValue
                DispatchQueue.main.async { [weak self] in
                    self?.current = value; self?.busy = false; self?.error = warning; self?.onChange?()
                }
            } catch {
                let message = ((error as? RankingSnapshot.Issue) ?? (error is URLError ? .offline : .format)).rawValue
                DispatchQueue.main.async { [weak self] in
                    self?.busy = false; self?.error = message; self?.onChange?()
                }
            }
        }
    }
}

func rankingSelfTests() {
    let seed = RankingSnapshot.bundled
    precondition((try? seed.verify()) != nil)
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: temp) }
    try! seed.write(to: temp)
    precondition(RankingSnapshot.read(temp, after: seed) == seed)
    try! Data("{".utf8).write(to: temp)
    precondition(RankingSnapshot.read(temp) == nil)
    for version in ["4.3.2", "5.0.1", "invalid"] {
        let old = RankingSnapshot(version: version, asOf: Date(), checked: Date(), codex: seed.codex, world: seed.world)
        precondition((try? old.verify(after: seed)) == nil)
    }
    let incomplete = RankingSnapshot(version: seed.version, asOf: Date(), checked: Date(),
                                     codex: Array(seed.codex.prefix(seed.codex.count / 2)), world: seed.world)
    precondition((try? incomplete.verify(after: seed)) == nil)
    try! incomplete.write(to: temp)
    precondition(RankingStore(cache: temp).current == seed)
    let original = Date(timeIntervalSince1970: 1_700_000_000)
    for offset in [1000.0, 1060.0] {
        let received = original.addingTimeInterval(offset)
        let observed = try? RankingFeed.sourceDate(stamp: original, age: String(offset - 180), received: received)
        precondition(observed == original)
    }
    precondition((try? RankingFeed.sourceDate(stamp: original, age: "NaN", received: original)) == nil)
    precondition((try? RankingFeed.sourceDate(stamp: original, age: "172801", received: original)) == nil)
    let stale = RankingSnapshot(version: seed.version, asOf: seed.asOf.addingTimeInterval(-120),
                                checked: Date(), codex: Array(seed.codex.dropLast()), world: seed.world)
    precondition((try? stale.accepting(after: seed)) == nil)
    let identical = RankingSnapshot(version: seed.version, asOf: seed.asOf.addingTimeInterval(-3600), checked: Date(), codex: seed.codex, world: seed.world)
    precondition((try? identical.accepting(after: seed))?.asOf == seed.asOf)
    let malformed = Data("<html>blocked</html>".utf8)
    precondition((try? RankingFeed.parse(world: malformed, provider: malformed, asOf: Date())) == nil)
    print("PASS: ranked datasets, rollback, incomplete feed, corrupt cache and offline fallback")
}
