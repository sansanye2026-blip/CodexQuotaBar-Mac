import AppKit
import QuartzCore

enum ModelFamily: String, CaseIterable {
    case astra = "Astra"
    case sol = "Sol"
    case terra = "Terra"
    case luna = "Luna"
    func color(dark: Bool) -> NSColor {
        switch (self, dark) {
        case (.astra, false): return NSColor(srgbRed: 0.43, green: 0.31, blue: 0.64, alpha: 1)
        case (.astra, true): return NSColor(srgbRed: 0.77, green: 0.68, blue: 0.92, alpha: 1)
        case (.sol, false): return NSColor(srgbRed: 0.57, green: 0.35, blue: 0.16, alpha: 1)
        case (.sol, true): return NSColor(srgbRed: 0.88, green: 0.72, blue: 0.52, alpha: 1)
        case (.terra, false): return NSColor(srgbRed: 0.14, green: 0.44, blue: 0.38, alpha: 1)
        case (.terra, true): return NSColor(srgbRed: 0.54, green: 0.79, blue: 0.70, alpha: 1)
        case (.luna, false): return NSColor(srgbRed: 0.16, green: 0.40, blue: 0.61, alpha: 1)
        case (.luna, true): return NSColor(srgbRed: 0.55, green: 0.75, blue: 0.91, alpha: 1)
        }
    }
}

struct ModelCostEntry {
    enum Emphasis { case standard, value, sweetSpot, capability, premium, expensive }
    let model: String
    let tier: String
    let score: Int
    let consumption: String
    let assessment: String
    let emphasis: Emphasis
    let isNew: Bool
    let usesUSD: Bool
    let worldRank: Int?
    let developer: String?
    var seconds: Double?
    var rawCost: Double?
    var rawTier = ""
    var rank: Int?
    var originalRank: Int?
    var rawScore: Double?
    var timeText: String { seconds.map { $0 < 6 ? "<0.1" : String(format: "%.1f", $0 / 60) } ?? "—" }
    var displayedCost: String {
        if consumption.isEmpty { return "—" }
        return usesUSD ? "$" + consumption : consumption
    }
    var family: ModelFamily? { model.split(separator: " ").last.flatMap { ModelFamily(rawValue: String($0)) } }
    var label: String {
        if let developer = developer {
            return "\(model) \(tier)，\(developer)，分数 \(score)，单任务成本 \(consumption.isEmpty ? "未公布" : displayedCost)"
        }
        return "\(model) \(tier)，分数 \(score)，\(usesUSD ? "单任务成本" : "相对消耗") \(displayedCost)，\(assessment)" + (isNew ? "，新增" : "")
    }
    init(
        _ model: String, _ tier: String, _ score: Int, _ consumption: String, _ assessment: String, _ emphasis: Emphasis = .standard,
        isNew: Bool = false, usesUSD: Bool = false, worldRank: Int? = nil, developer: String? = nil
    ) {
        self.model = model
        self.tier = tier
        self.score = score
        self.consumption = consumption
        self.assessment = assessment
        self.emphasis = emphasis
        self.isNew = isNew
        self.usesUSD = usesUSD
        self.worldRank = worldRank
        self.developer = developer
    }
    init(rank: Int, model: String, developer: String, score: Int, cost: String?) {
        self.init(model, "", score, cost ?? "", "", usesUSD: true, worldRank: rank, developer: developer)
    }
    // Transcribed from the user's reference, including its date; these are not live prices.
    private static let original: [ModelCostEntry] = [
        .init("GPT-6 Astra", "最高", 53, "326", "最强但最贵", .expensive),
        .init("GPT-6.1 Sol", "最高", 52, "72", "高分高性价比", .value),
        .init("GPT-6 Astra", "极高", 52, "231", "顶级高档", .premium),
        .init("GPT-6.1 Sol", "极高", 51, "39", "很强且更省", .value),
        .init("GPT-6 Astra", "高", 51, "173", "高质偏贵"),
        .init("GPT-6.1 Sol", "高", 50, "32", "高分甜点位", .sweetSpot),
        .init("GPT-6 Astra", "中", 50, "154", "稳定高档", .premium),
        .init("GPT-6.1 Sol", "中", 48, "21", "综合很强", .capability),
        .init("GPT-6 Sol", "最高", 48, "105", "上代高性能档"),
        .init("GPT-5.6 Sol", "最高", 47, "199", "强但成本高"),
        .init("GPT-6 Astra", "轻度", 46, "82", "低档仍很强", .capability),
        .init("GPT-6 Sol", "极高", 44, "52", "高分甜点位", .sweetSpot),
        .init("GPT-5.6 Sol", "极高", 44, "118", "同分更贵"),
        .init("GPT-6 Sol", "高", 43, "38", "综合均衡"),
        .init("GPT-6.1 Sol", "轻度", 42, "13", "低耗仍很强", .capability),
        .init("GPT-5.6 Sol", "高", 42, "81", "能力不错但偏贵"),
        .init("GPT-5.6 Terra", "最高", 42, "140", "成本偏高"),
        .init("GPT-6 Sol", "中", 40, "25", "中高档均衡"),
        .init("GPT-5.6 Sol", "中", 39, "50", "较贵"),
        .init("GPT-5.6 Terra", "极高", 38, "63", "中上档"),
        .init("GPT-6 Luna", "最高", 37, "7", "极省的高思考档", .value),
        .init("GPT-5.6 Luna", "最高", 37, "18", "同分更贵"),
        .init("GPT-5.6 Luna", "极高", 35, "9", "便宜且实用", .value),
        .init("GPT-6 Luna", "极高", 34, "4", "高性价比", .value),
        .init("GPT-6 Sol", "轻度", 34, "13", "稳妥入门档"),
        .init("GPT-5.6 Terra", "高", 34, "34", "一般"),
        .init("GPT-5.6 Sol", "轻度", 33, "26", "比 6 Sol 轻度更贵"),
        .init("GPT-6 Luna", "高", 32, "3", "极省甜点位", .sweetSpot),
        .init("GPT-5.6 Luna", "高", 32, "4", "仍可用"),
        .init("GPT-5.6 Terra", "中", 30, "18", "一般"),
        .init("GPT-6 Luna", "中", 29, "2", "超低成本", .value),
        .init("GPT-5.6 Terra", "轻度", 27, "14", "低耗一般"),
        .init("GPT-5.6 Luna", "中", 25, "2", "可用"),
        .init("GPT-6 Luna", "轻度", 21, "0.45", "极省但上限有限"),
        .init("GPT-5.6 Luna", "轻度", 21, "1", "基准档"),
    ]
    // Only missing tiers are added. Max in the new image is the existing highest tier.
    static let additions: [ModelCostEntry] = [
        .init("GPT-6.1 Terra", "Max", 48, "40", "高难图文、单项深推理", isNew: true),
        .init("GPT-6.1 Terra", "极高", 45, "19", "复杂图文、细致核验", isNew: true),
        .init("GPT-6.1 Terra", "高", 44, "13", "多步操作、图文交付", isNew: true),
        .init("GPT-6.1 Terra", "中", 41, "10", "文案、看图读表、操作", .sweetSpot, isNew: true),
        .init("GPT-6.1 Terra", "轻度", 36, "5", "短文改写、局部修复", isNew: true),
        .init("GPT-6.1 Terra", "无推理", 33, "11", "直接问答、轻量表达", isNew: true),
    ]
    static let historical: [ModelCostEntry] = (original + additions).enumerated().sorted {
        $0.element.score == $1.element.score ? $0.offset < $1.offset : $0.element.score > $1.element.score
    }.map { $0.element }

    static let current = makeEntries(RankingSnapshot.bundled, world: false)
    static let reference = current + historical
    static func makeEntries(_ edition: RankingSnapshot, world: Bool) -> [ModelCostEntry] {
        let records = world ? edition.world : edition.codex
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.timeZone = TimeZone(secondsFromGMT: 0)
        stamp.dateFormat = "yyyy-MM-dd"
        var picks = Set<String>()
        if !world {
            // Select one low-cost tier per family within two displayed points of the leader.
            for family in ModelFamily.allCases {
                let group = records.filter { $0.model.hasSuffix(" " + family.rawValue) && $0.cost != nil }
                guard let top = group.first else { continue }
                let band = group.filter { top.score.rounded() - $0.score.rounded() <= 2 }
                if let pick = band.min(by: { ($0.cost ?? .infinity) < ($1.cost ?? .infinity) }) { picks.insert(pick.key) }
            }
        }
        return records.enumerated().map { index, row in
            let new =
                row.release.flatMap { stamp.date(from: $0) }.map {
                    (0..<14 * 86400).contains(edition.asOf.timeIntervalSince($0))
                } ?? false
            let tiers = ["High": "高", "Xhigh": "极高", "Low": "轻度", "Medium": "中", "Non-reasoning": "无推理", "Persistent": "持久"]
            let tier = world ? row.tier : tiers[row.tier] ?? row.tier
            let pick = picks.contains(row.key)
            let note = pick ? "甜点位 · 同系列前两分内成本最低" : row.tier
            var entry = ModelCostEntry(
                row.model, tier, Int(row.score.rounded()), row.price, note, pick ? .sweetSpot : .standard,
                isNew: new, usesUSD: true, worldRank: world ? index + 1 : nil, developer: world ? row.vendor : nil)
            entry.rawScore = row.score
            entry.seconds = row.seconds
            entry.rank = index + 1
            entry.rawCost = row.cost
            entry.rawTier = row.tier
            return entry
        }
    }
}

enum WorldModelRanking {
    static let source = RankingSnapshot.worldURL
    static let entries = ModelCostEntry.makeEntries(RankingSnapshot.bundled, world: true)
}

struct ModelCostSelection {
    enum Sort { case intelligence, cost, time }
    var search = ""
    var family: ModelFamily?
    var vendor: String?
    var newOnly = false
    var sweetSpotOnly = false
    var sort: Sort = .intelligence
    var reverse = false
    var isDefault: Bool {
        search.isEmpty && family == nil && vendor == nil && !newOnly && !sweetSpotOnly && sort == .intelligence && !reverse
    }
    func apply(to entries: [ModelCostEntry]) -> [ModelCostEntry] {
        func normalized(_ value: String) -> String {
            ModelPickerLabels.normalized(value).replacingOccurrences(of: "-", with: "")
        }
        let words = normalized(search).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return entries.enumerated().filter { pair in
            let entry = pair.element
            guard family == nil || entry.family == family, vendor == nil || vendor == entry.developer,
                !newOnly || entry.isNew, !sweetSpotOnly || entry.emphasis == .sweetSpot
            else { return false }
            if words.isEmpty { return true }
            let alias = entry.tier == "最高" ? " Max" : entry.tier == "Max" ? " 最高" : ""
            let text = normalized(
                [entry.model, entry.tier, entry.rawTier, entry.assessment, entry.developer ?? "", alias].joined(separator: " "))
            return words.allSatisfy { text.contains($0) || text.replacingOccurrences(of: " ", with: "").contains($0) }
        }.sorted { a, b in
            if sort != .intelligence {
                func value(_ row: ModelCostEntry) -> Double? {
                    sort == .time ? row.seconds : row.rawCost ?? Double(row.consumption)
                }
                let left = value(a.element)
                let right = value(b.element)
                if left == nil || right == nil { return left == nil && right == nil ? a.offset < b.offset : left != nil }
                if left != right { return reverse ? left! > right! : left! < right! }
            }
            // Both datasets are already ranked by unrounded scores, including ties at display precision.
            return sort == .intelligence && reverse ? a.offset > b.offset : a.offset < b.offset
        }.map { $0.element }
    }
}

private enum CostStyle {
    static let rowHeight: CGFloat = 56
    static func inset(_ w: CGFloat) -> CGFloat { w < 550 ? 14 : 22 }
    static func headerY(_ w: CGFloat) -> CGFloat { w < 510 ? 190 : w < 638 ? 148 : 112 }
    static func bodyY(_ w: CGFloat) -> CGFloat { headerY(w) + 34 }
    static func columns(_ w: CGFloat, world: Bool = false, history: Bool = false) -> [NSRect] {
        let edge = inset(w)
        let gap: CGFloat = w < 540 ? 5 : 11
        var x = w - edge
        func take(_ n: CGFloat) -> NSRect {
            let frame = NSRect(x: x - n, y: 0, width: n, height: rowHeight)
            x = frame.minX - gap
            return frame
        }
        let favorite = take(history ? 0 : 32)
        let time = take(w < 500 ? 0 : history ? (w > 600 ? 148 : 112) : w < 625 ? 75 : 100)
        let cost = take(w < 500 ? 66 : w < 625 ? 84 : 104)
        let score = take(w < 500 ? 47 : w < 625 ? 63 : 76)
        let rank = NSRect(x: edge - 4, y: 0, width: w < 500 ? 20 : 30, height: rowHeight)
        let name = NSRect(x: rank.maxX + gap, y: 0, width: max(42, x - rank.maxX - gap), height: rowHeight)
        return [rank, name, score, cost, time, favorite]
    }
}

extension ModelFamily {
    fileprivate var symbol: String {
        switch self {
        case .astra: return "sparkles"
        case .sol: return "sun.max.fill"
        case .terra: return "leaf.fill"
        case .luna: return "moon.stars.fill"
        }
    }
}

extension ModelCostEntry {
    fileprivate var pinID: String {
        // Keep a favorite attached to its provider and effort, even after a re-rank.
        [developer == nil ? "codex" : "world", developer ?? "OpenAI", model, rawTier.isEmpty ? tier : rawTier]
            .map(ModelPickerLabels.normalized).joined(separator: "\u{1f}")
    }
}

private class SoftButton: NSButton {
    var hovering = false
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    private var tracking: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseEntered(with event: NSEvent) { changeHover(true) }
    override func mouseExited(with event: NSEvent) { changeHover(false) }
    func changeHover(_ next: Bool) {
        guard next != hovering else { return }
        hovering = next
        needsDisplay = true
        if Ink.motion && window?.isVisible == true {
            let transition = CATransition()
            transition.duration = 0.11
            transition.type = .fade
            layer?.add(transition, forKey: "hover")
        }
    }
    override func resetCursorRects() { if isEnabled { addCursorRect(bounds, cursor: .pointingHand) } }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }
    override var focusRingMaskBounds: NSRect { bounds }
    func bounce() {
        guard Ink.motion else { return }
        let pulse = CAKeyframeAnimation(keyPath: "transform.scale")
        pulse.values = [0.89, 1.075, 1]
        pulse.keyTimes = [0, 0.52, 1]
        pulse.duration = 0.245
        layer?.add(pulse, forKey: "press")
    }
}

private final class CostChip: SoftButton {
    var family: ModelFamily?
    var vendor: String?
    var symbol: String?
    var gold = false, tab = false, mini = false
    var label: String?
    override func draw(_ dirtyRect: NSRect) {
        let d = Ink.dark(self)
        let selected = state == .on
        let accent = family?.color(dark: d) ?? (gold ? Ink.gold(d) : Ink.blue(d))
        let normal = Ink.main(d)
        let muted = Ink.sub(d)
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let pill = NSBezierPath(roundedRect: rect, xRadius: rect.height / 2, yRadius: rect.height / 2)
        let hot = hovering || isHighlighted
        if tab {
            if hot && !selected {
                normal.withAlphaComponent(0.055).setFill()
                pill.fill()
            }
            let c = selected || hot ? normal : muted
            let compact = bounds.width < 84
            let name = label ?? title
            let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            let length = (name as NSString).size(withAttributes: [.font: font]).width
            let left = floor(bounds.midX - (length + 26) / 2)
            Ink.icon(
                (symbol ?? "") + (selected && symbol != "globe" ? ".fill" : ""),
                NSRect(x: compact ? bounds.midX - 10 : left, y: bounds.midY - 10, width: 20, height: 20), c, .semibold)
            if !compact {
                Ink.text(
                    name, NSRect(x: left + 26, y: 0, width: length + 3, height: bounds.height), 13, c, selected ? .semibold : .medium)
            }
            return
        }
        if !mini || hot || selected {
            let fill = selected ? (family == nil && !gold ? normal : accent) : normal.withAlphaComponent(hot ? 0.12 : d ? 0.071 : 0.045)
            fill.setFill()
            pill.fill()
        }
        let color =
            selected ? (d ? Ink.rgb(0x121417) : .white) : hot ? normal : (gold || family != nil ? accent : (mini ? muted : normal))
        if let symbol {
            Ink.icon(symbol, bounds.insetBy(dx: 8.5, dy: 8.5), color, .semibold)
        } else {
            Ink.text(label ?? title, bounds, bounds.width < 64 || mini ? 12 : 13, color, selected ? .semibold : .medium, .center)
        }
    }
}

private final class CostSortButton: SoftButton {
    override func draw(_ dirtyRect: NSRect) {
        let d = Ink.dark(self)
        Ink.text(title, bounds, 12, state == .on || hovering ? Ink.blue(d) : Ink.sub(d), state == .on ? .semibold : .medium, .right)
    }
}
private final class CostModelButton: SoftButton {
    var star = false
    override func draw(_ dirtyRect: NSRect) {
        let d = Ink.dark(self)
        if hovering || isHighlighted {
            Ink.main(d).withAlphaComponent(d ? 0.09 : 0.044).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 4), xRadius: 14, yRadius: 14).fill()
        }
        if !star && hovering && bounds.width > 245 {
            Ink.icon("arrow.up.right", NSRect(x: bounds.maxX - 27, y: bounds.midY - 8, width: 16, height: 16), Ink.blue(d))
        }
        if star {
            let filled = state == .on
            Ink.icon(
                filled ? "star.fill" : "star", bounds.insetBy(dx: 6.5, dy: 6.5),
                filled
                    ? Ink.rgb(d ? 0xFFCF68 : 0xE79803)
                    : hovering ? Ink.gold(d) : Ink.sub(d).withAlphaComponent(Ink.contrast ? 1 : d ? 0.87 : 0.80), .regular)
        }
    }
}
final class CostRowView: NSView {
    let entry: ModelCostEntry
    let index: Int
    private let modelButton = CostModelButton(), pin = CostModelButton()
    var onChooseModel: ((ModelCostEntry) -> Void)?
    var onPin: ((ModelCostEntry) -> Bool)?
    override var isFlipped: Bool { true }
    init(entry: ModelCostEntry, index: Int, available: Set<String>?, pinned: Bool) {
        self.entry = entry
        self.index = index
        super.init(frame: .zero)
        let detail =
            (entry.originalRank.map { (entry.developer == nil ? "Codex" : "世界榜") + " #" + String($0) + " · " } ?? "") + entry.label
            + (entry.seconds == nil ? "" : "，耗时 " + entry.timeText + " 分钟")
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        setAccessibilityLabel("\(entry.rank ?? index+1)，" + detail)
        toolTip = detail
        if entry.usesUSD {
            pin.title = ""
            pin.star = true
            pin.isBordered = false
            pin.setButtonType(.pushOnPushOff)
            pin.target = self
            pin.action = #selector(changePin)
            pin.wantsLayer = true
            updatePin(pinned)
            addSubview(pin)
        }
        guard entry.worldRank == nil else { return }
        guard let name = ModelPickerLabels.canonicalName(entry.model), available?.contains(name) != false else {
            toolTip = detail + "\n本机菜单未列出这个模型"
            return
        }
        modelButton.title = ""
        modelButton.isBordered = false
        modelButton.setButtonType(.momentaryChange)
        modelButton.target = self
        modelButton.action = #selector(chooseModel)
        modelButton.setAccessibilityLabel("在当前对话切换到 " + entry.model)
        modelButton.toolTip = detail + "\n点击切换模型，思考档位以 Codex 为准"
        addSubview(modelButton)
    }
    private func updatePin(_ active: Bool) {
        pin.state = active ? .on : .off
        pin.toolTip = (active ? "取消收藏 " : "收藏 ") + entry.model + " " + entry.tier
        pin.setAccessibilityLabel(pin.toolTip)
        pin.needsDisplay = true
    }
    @objc private func changePin() {
        updatePin(onPin?(entry) ?? false)
        pin.bounce()
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        guard size.width > 0 else { return }
        let c = CostStyle.columns(size.width, history: !entry.usesUSD)
        if modelButton.superview != nil { modelButton.frame = c[1].insetBy(dx: -4, dy: 0) }
        if pin.superview != nil { pin.frame = c[5].insetBy(dx: 0, dy: 11) }
        needsDisplay = true
    }
    @objc private func chooseModel() { onChooseModel?(entry) }
    func performModelClickForTest() { modelButton.performClick(nil) }
    func performPinForTest() { pin.performClick(nil) }
    func modelButtonIsHittableForTest() -> Bool {
        hitTest(NSPoint(x: frame.minX + modelButton.frame.midX, y: frame.minY + modelButton.frame.midY)) === modelButton
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let d = Ink.dark(self)
        let w = bounds.width
        let compact = w < 500
        let main = Ink.main(d)
        let sub = Ink.sub(d)
        let c = CostStyle.columns(w, history: !entry.usesUSD)
        let rank = entry.rank ?? index + 1
        let accent = entry.family?.color(dark: d) ?? Ink.blue(d)
        Ink.text(String(rank), c[0], compact ? 12 : 13, rank <= 3 ? main : sub, rank <= 3 ? .semibold : .regular, .center, digits: true)
        var title = c[1]
        if title.width > 182 {
            let disc = NSRect(x: title.minX + 1, y: 10, width: 36, height: 36)
            let hue: NSColor
            switch entry.developer {
            case "Anthropic": hue = Ink.rgb(d ? 0xFFB899 : 0xB34623)
            case "Google": hue = Ink.blue(d)
            case "Meta": hue = Ink.rgb(d ? 0x9DBDFF : 0x334FCA)
            default: hue = accent
            }
            let path = NSBezierPath(ovalIn: disc)
            NSGradient(starting: hue.withAlphaComponent(d ? 0.235 : 0.137), ending: hue.withAlphaComponent(d ? 0.092 : 0.049))?.draw(
                in: path, angle: 60)
            if let family = entry.family {
                Ink.icon(family.symbol, disc.insetBy(dx: 7.8, dy: 7.8), hue, .semibold)
            } else {
                Ink.text(String((entry.developer ?? entry.model).prefix(1)).uppercased(), disc, 16, hue, .semibold, .center)
            }
            title.origin.x += 48
            title.size.width -= 48
        }
        let name = NSRect(x: title.minX, y: 6, width: title.width, height: 24)
        Ink.text(entry.model, name, compact ? 13 : 15, main, .semibold)
        var detail = [entry.developer, entry.tier.isEmpty ? nil : entry.tier].compactMap { $0 }.joined(separator: " · ")
        let secondary = NSRect(x: title.minX, y: 29, width: title.width, height: 20)
        if !entry.usesUSD && compact { detail += " · " + entry.assessment }
        if entry.emphasis == .sweetSpot { detail += "  ·  甜点位" }
        if entry.isNew { detail += "  ·  新增" }
        Ink.text(
            detail, secondary, compact ? 11 : 12, entry.emphasis == .sweetSpot ? Ink.gold(d) : entry.developer == nil ? accent : sub,
            .medium)
        Ink.line(d).setFill()
        NSRect(x: title.minX, y: bounds.height - 0.5, width: w - CostStyle.inset(w) - title.minX, height: 0.5).fill()
        Ink.text(String(entry.score), c[2], compact ? 15 : 17, main, .semibold, .right, digits: true)
        Ink.text(entry.displayedCost, c[3], compact ? 12.5 : 15, entry.consumption.isEmpty ? sub : main, .medium, .right, digits: true)
        if !compact {
            Ink.text(
                entry.usesUSD ? entry.timeText : entry.assessment, c[4], entry.usesUSD ? 14 : 12, sub, .regular, .right,
                digits: entry.usesUSD)
        }
    }
}

// Materialize only the visible rows and one row of overscan on either side.
private final class CostDocumentView: NSView {
    override var isFlipped: Bool { true }
    let entries: [ModelCostEntry]
    var rows = [Int: CostRowView]()
    private let available: Set<String>?
    var isPinned: ((ModelCostEntry) -> Bool)?
    var onChoose: ((ModelCostEntry) -> Void)?
    var onPin: ((ModelCostEntry) -> Bool)?
    init(width: CGFloat, entries: [ModelCostEntry], available: Set<String>?) {
        self.entries = entries
        self.available = available
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: CostStyle.rowHeight * CGFloat(entries.count)))
    }
    required init?(coder: NSCoder) { fatalError() }
    func render(_ area: NSRect) {
        let h = CostStyle.rowHeight
        let first = max(0, Int(floor(area.minY / h)) - 1)
        let end = min(entries.count, Int(ceil(area.maxY / h)) + 1)
        let range = first..<max(first, end)
        for key in Array(rows.keys) where !range.contains(key) { rows.removeValue(forKey: key)?.removeFromSuperview() }
        for i in range where rows[i] == nil {
            let entry = entries[i]
            let row = CostRowView(entry: entry, index: i, available: available, pinned: isPinned?(entry) ?? false)
            row.frame = NSRect(x: 0, y: CGFloat(i) * h, width: bounds.width, height: h)
            row.autoresizingMask = [.width]
            row.onChooseModel = onChoose
            row.onPin = onPin
            rows[i] = row
            addSubview(row)
        }
    }
}

enum Shelf: Int, CaseIterable {
    case codex, world, saved, usage
    var title: String { ["Codex 模型", "世界排行", "我的收藏", "用量明细"][rawValue] }
    var symbol: String { ["terminal", "globe", "star", "chart.bar"][rawValue] }
}
final class ModelCostsView: PanelArtwork, NSSearchFieldDelegate {
    let scroll = NSScrollView()
    private let closeButton = CostChip(), reload = CostChip(), spinner = NSProgressIndicator()
    private let search = NSSearchField(), clear = CostChip()
    private let indicator = NSView()
    private var tabs = [CostChip](), families = [CostChip](), vendorButtons = [CostChip]()
    private let newChip = CostChip(), sweetChip = CostChip(), sourceChip = CostChip(), editionChip = CostChip()
    private let permission = CostChip()
    private final class SourceDocument: NSView { override var isFlipped: Bool { true } }
    private let sourceScroll = NSScrollView(), sourceDocument = SourceDocument()
    private let sourceLink = CostChip(), sourceBody = NSTextField(wrappingLabelWithString: "")
    private let scoreButton = CostSortButton(), costButton = CostSortButton(), timeButton = CostSortButton()
    private let emptyReset = CostChip()
    private(set) var selection = ModelCostSelection()
    private(set) var visibleEntries = [ModelCostEntry]()
    private(set) var page: Shelf = .codex
    private var lastTable: Shelf = .codex
    private var filters = [Shelf: ModelCostSelection]()
    private var positions = [Shelf: CGFloat]()
    private var historical = false, sourceExpanded = false, permissionHint = false
    private var showsWorld: Bool { page == .world }
    private var archive: Bool { page == .codex && historical }
    private var dashboard: Bool { page == .usage }
    var needsLiveRankings: Bool { !dashboard && !archive }
    private var favorites: Bool { page == .saved }
    private var pickerAllowed = true, live = false
    private var available: Set<String>?
    private var edition = RankingSnapshot.bundled
    private var worldRows = WorldModelRanking.entries, codexRows = ModelCostEntry.current
    private var savedRows = [ModelCostEntry]()
    private static let pinKey = "rankedFavorites.v1"
    private var pins = Set<String>()
    private static let archiveEntries = ModelCostEntry.historical.enumerated().map { i, row in
        var item = row
        item.rank = i + 1
        return item
    }
    private var entries: [ModelCostEntry] {
        switch page {
        case .usage: return []
        case .codex: return historical ? Self.archiveEntries : codexRows
        case .world: return worldRows
        case .saved: return savedRows
        }
    }
    private var notice: String?
    private var busy = false, failed = false
    private var feedbackID = 0
    var onClose: (() -> Void)?
    var onChooseModel: ((ModelCostEntry) -> Void)?
    var onPage: ((Shelf) -> Void)?
    struct Navigation {
        let last: Shelf
        let past: Bool
        let filters: [Shelf: ModelCostSelection]
        let positions: [Shelf: CGFloat]
    }
    var navigation: Navigation {
        var saved = filters
        saved[page] = selection
        return Navigation(last: lastTable, past: historical, filters: saved, positions: positions)
    }
    func restore(_ nav: Navigation) {
        lastTable = nav.last
        historical = nav.past
        filters = nav.filters
        positions = nav.positions
        applySelection(filters[page] ?? ModelCostSelection())
    }
    func releaseRows() {
        // A closed sheet keeps only its filters and scroll offsets, not the row tree.
        if !dashboard { scroll.documentView = nil }
    }
    var onRefreshUsage: (() -> Void)?
    var selectionNotice: String? {
        didSet {
            needsDisplay = true
            layoutContent()
        }
    }
    private let usage = UsageView(frame: .zero)
    var onCheck: (() -> Void)? { didSet { usage.onCheck = onCheck } }
    weak var tile: QuotaBarView?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if permissionHint {
            permissionHint = false
            layoutContent()
            needsDisplay = true
        }
    }
    private var padding: CGFloat { CostStyle.inset(bounds.width) }
    private var headerY: CGFloat { CostStyle.headerY(bounds.width) }
    private var columns: [NSRect] { CostStyle.columns(bounds.width, history: archive) }
    private var footerY: CGFloat { bounds.height - 105 }
    private var navY: CGFloat { bounds.height - 60 }
    private var navWidth: CGFloat { min(444, bounds.width - 2 * padding) }
    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()
    init(size: NSSize) {
        super.init(frame: NSRect(origin: .zero, size: size))
        wantsLayer = true
        layer?.cornerRadius = 26
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(drawVisibleRows), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        addSubview(scroll)
        func bind(_ b: SoftButton, _ name: String, _ action: Selector, _ type: NSButton.ButtonType = .momentaryChange) {
            b.isBordered = false
            b.wantsLayer = true
            b.title = name
            b.target = self
            b.action = action
            b.setButtonType(type)
            b.toolTip = name
            addSubview(b)
        }
        bind(closeButton, "收起 · Esc", #selector(closeCosts))
        closeButton.symbol = "xmark"
        bind(reload, "刷新排行榜", #selector(refreshRankings))
        reload.symbol = "arrow.clockwise"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        addSubview(spinner)
        search.controlSize = .large
        search.font = .systemFont(ofSize: 13.5)
        search.sendsSearchStringImmediately = true
        search.sendsWholeSearchString = false
        search.delegate = self
        search.focusRingType = .exterior
        addSubview(search)
        indicator.wantsLayer = true
        indicator.layer?.cornerRadius = 19
        addSubview(indicator)
        for kind in Shelf.allCases {
            let b = CostChip()
            b.tab = true
            b.symbol = kind.symbol
            b.tag = kind.rawValue
            b.label = ["Codex", "世界", "收藏", "用量"][kind.rawValue]
            bind(b, kind.title, #selector(changePage(_:)), .pushOnPushOff)
            b.toolTip = kind.title + "  ⌘" + String(kind.rawValue + 1)
            tabs.append(b)
        }
        for f in [nil] + ModelFamily.allCases.map({ Optional($0) }) {
            let b = CostChip()
            b.family = f
            bind(b, f?.rawValue ?? "全部", #selector(chooseFamily(_:)), .pushOnPushOff)
            families.append(b)
        }
        for (label, vendor) in [("全部", nil), ("OpenAI", "OpenAI"), ("Anthropic", "Anthropic"), ("Google", "Google"), ("Meta", "Meta")] {
            let b = CostChip()
            b.vendor = vendor
            bind(b, label, #selector(chooseVendor(_:)), .pushOnPushOff)
            b.toolTip = vendor ?? "不限厂商"
            vendorButtons.append(b)
        }
        bind(newChip, "新增", #selector(toggleNew(_:)), .toggle)
        bind(sweetChip, "甜点位", #selector(toggleSweet(_:)), .toggle)
        sweetChip.gold = true
        bind(scoreButton, "能力分", #selector(sortScore), .pushOnPushOff)
        bind(costButton, "成本", #selector(sortCost), .pushOnPushOff)
        bind(timeButton, "耗时", #selector(sortTime), .pushOnPushOff)
        for b in [scoreButton, costButton, timeButton] { b.toolTip = "按" + b.title + "排序，再点一次反向" }
        bind(sourceChip, "来源说明", #selector(toggleSource))
        sourceChip.mini = true
        bind(editionChip, "历史 v4 表", #selector(toggleEdition))
        editionChip.mini = true
        bind(permission, "辅助功能设置", #selector(openSettings))
        permission.gold = true
        bind(clear, "重置", #selector(resetFilters))
        clear.mini = true
        clear.toolTip = "清除筛选并恢复默认排序"
        bind(emptyReset, "清除筛选", #selector(emptyAction))
        bind(sourceLink, "打开 Artificial Analysis ↗", #selector(openSource))
        sourceBody.font = .systemFont(ofSize: 14)
        sourceBody.textColor = .labelColor
        sourceBody.isSelectable = true
        sourceScroll.drawsBackground = false
        sourceScroll.borderType = .noBorder
        sourceScroll.hasVerticalScroller = true
        sourceScroll.autohidesScrollers = true
        sourceScroll.scrollerStyle = .overlay
        sourceScroll.documentView = sourceDocument
        addSubview(sourceScroll)
        sourceDocument.addSubview(sourceBody)
        sourceDocument.addSubview(sourceLink)
        applySelection(ModelCostSelection())
    }
    required init?(coder: NSCoder) { fatalError() }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        indicator.layer?.backgroundColor = Ink.main(Ink.dark(self)).withAlphaComponent(Ink.dark(self) ? 0.14 : 0.082).cgColor
        needsDisplay = true
    }
    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        if !tabs.isEmpty {
            layoutContent()
            needsDisplay = true
        }
    }
    @objc private func drawVisibleRows() {
        (scroll.documentView as? CostDocumentView)?.render(scroll.documentVisibleRect)
    }
    private func rebuildSaved() {
        savedRows = (codexRows + worldRows).filter { pins.contains($0.pinID) }.sorted {
            let a = $0.rawScore ?? Double($0.score)
            let b = $1.rawScore ?? Double($1.score)
            if a != b { return a > b }
            return ($0.rawCost ?? .infinity) < ($1.rawCost ?? .infinity)
        }
        tabs[Shelf.saved.rawValue].toolTip = "我的收藏 · " + String(savedRows.count) + " 项  ⌘3"
    }
    @discardableResult func toggleFavorite(_ item: ModelCostEntry) -> Bool {
        let key = item.pinID
        if !pins.insert(key).inserted { pins.remove(key) }
        if live { UserDefaults.standard.set(pins.sorted(), forKey: Self.pinKey) }
        rebuildSaved()
        if favorites {
            let y = scroll.documentVisibleRect.minY
            applySelection(selection)
            scrollTo(y)
        }
        return pins.contains(key)
    }
    func beginUpdates() {
        guard !args.contains("--cost-interaction-test") else { return }
        live = true
        pickerAllowed = ModelPickerBridge.hasPermission
        if pickerAllowed { permissionHint = false }
        let previous = available
        let stored = Set(UserDefaults.standard.stringArray(forKey: Self.pinKey) ?? [])
        let pinChange = stored != pins
        if pinChange {
            pins = stored
            rebuildSaved()
        }
        available = ModelPickerLabels.availableModels()
        let store = RankingStore.shared
        store.onChange = { [weak self] in self?.sync() }
        sync(redraw: previous != available || pinChange)
        if needsLiveRankings { store.refresh() }
    }
    private func sync(redraw: Bool = false) {
        let store = RankingStore.shared
        let contentChanged =
            edition.codex != store.current.codex || edition.world != store.current.world || edition.version != store.current.version
        let changed = contentChanged || edition.asOf != store.current.asOf
        edition = store.current
        if changed {
            worldRows = ModelCostEntry.makeEntries(edition, world: true)
            codexRows = ModelCostEntry.makeEntries(edition, world: false)
            rebuildSaved()
        }
        if (changed || redraw) && !dashboard {
            let y = scroll.documentVisibleRect.minY
            applySelection(selection)
            scrollTo(y)
        }
        let ended = busy && !store.busy
        busy = store.busy
        failed = store.error != nil
        feedbackID += 1
        notice = busy ? "正在核对两张榜单…" : store.error.map { $0 == RankingSnapshot.Issue.save.rawValue ? "榜单已更新，本地保存失败" : $0 + "，保留上次数据" }
        if ended && !failed {
            notice = contentChanged ? "榜单已更新" : "已核对，排名没有变化"
            let id = feedbackID
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, self.feedbackID == id else { return }
                self.notice = nil
                self.needsDisplay = true
            }
        }
        layoutContent()
        needsDisplay = true
    }
    private var spinning = false
    private func updateSpinner() {
        let loading = dashboard ? tile?.quotaFeedback == "正在刷新额度…" : busy
        if reload.isEnabled == loading { reload.isEnabled = !loading }
        if reload.isHidden != loading { reload.isHidden = loading }
        let title = dashboard ? "刷新额度" : "刷新排行榜"
        let hint = dashboard ? "刷新额度  ⌘R" : "刷新两张榜单  ⌘R\n" + (notice ?? "核对于 " + Self.stamp.string(from: edition.checked))
        if reload.title != title { reload.title = title }
        if reload.toolTip != hint { reload.toolTip = hint }
        let animate = loading && window?.isVisible == true
        guard animate != spinning else { return }
        spinning = animate
        if animate { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }
    func stopSpinner() {
        if spinning { spinner.stopAnimation(nil); spinning = false }
        if live { RankingStore.shared.onChange = nil }
    }
    func updateUsage() {
        guard dashboard, let t = tile else { return }
        usage.update(
            snapshot: t.snapshot, error: t.errorText, feedback: t.quotaFeedback, traffic: t.traffic, connectivity: t.connectivity)
        updateSpinner()
    }
    func showPermission() {
        permissionHint = true
        pickerAllowed = false
        layoutContent()
        needsDisplay = true
    }
    @objc private func openSettings() {
        onClose?()
        ModelPickerBridge.requestPermission()
    }
    @objc private func refreshRankings() {
        if dashboard {
            onRefreshUsage?()
            return
        }
        guard live else { return }
        if archive {
            historical = false
            sourceExpanded = false
            applySelection(ModelCostSelection())
        }
        RankingStore.shared.refresh(force: true)
    }
    private func layoutContent() {
        let w = bounds.width
        let inset = padding
        let span = w - 2 * inset
        let narrow = w < 510
        let compact = w < 638
        closeButton.frame = NSRect(x: w - inset - 34, y: 20, width: 34, height: 34)
        reload.frame = closeButton.frame.offsetBy(dx: -42, dy: 0)
        spinner.frame = reload.frame.insetBy(dx: 7, dy: 7)
        let searchWidth = narrow ? span : min(215, w - 375)
        search.frame = NSRect(
            x: narrow ? inset : reload.frame.minX - searchWidth - 12, y: narrow ? 74 : 20, width: searchWidth, height: 34)
        search.isHidden = dashboard
        let step = (navWidth - 8) / 4
        for (i, t) in tabs.enumerated() {
            t.frame = NSRect(x: floor((w - navWidth) / 2 + 4 + CGFloat(i) * step), y: navY + 4, width: floor(step), height: 38)
            t.state = i == page.rawValue ? .on : .off
            t.needsDisplay = true
        }
        indicator.frame = tabs[page.rawValue].frame
        indicator.layer?.backgroundColor = Ink.main(Ink.dark(self)).withAlphaComponent(Ink.dark(self) ? 0.145 : 0.082).cgColor
        let filterY: CGFloat = narrow ? 118 : 76
        let buttons = showsWorld ? vendorButtons : families
        let extra: CGFloat = compact ? 0 : showsWorld ? 96 : 181
        let buttonWidth = (span - 24 - extra) / 5
        for (i, b) in buttons.enumerated() {
            b.frame = NSRect(x: inset + CGFloat(i) * (buttonWidth + 6), y: filterY, width: buttonWidth, height: 30)
            if showsWorld && b.vendor == "Anthropic" { b.label = buttonWidth < 74 ? "Claude" : "Anthropic" }
            if !showsWorld { b.label = (b.family?.rawValue ?? "全部") }
        }
        let y = compact ? filterY + 36 : filterY
        let x = compact ? inset : w - inset - extra + 10
        newChip.frame = NSRect(x: x, y: y, width: 77, height: 30)
        sweetChip.frame = NSRect(x: x + 83, y: y, width: 88, height: 30)
        let c = columns
        func place(_ button: CostSortButton, _ index: Int, _ method: ModelCostSelection.Sort, _ label: String) {
            let active = method == selection.sort
            let arrow = (method == .intelligence) != selection.reverse ? " ↓" : " ↑"
            button.title = label + (active ? arrow : "")
            button.state = active ? .on : .off
            button.needsDisplay = true
            button.frame = NSRect(x: c[index].minX, y: headerY, width: c[index].width, height: 34)
        }
        place(scoreButton, 2, .intelligence, w < 550 ? "分数" : "能力分")
        place(costButton, 3, .cost, archive ? "相对成本" : w < 540 ? "美元" : "美元/任务")
        place(timeButton, 4, .time, "分钟/任务")
        let cover = dashboard || sourceExpanded
        scoreButton.isHidden = cover
        costButton.isHidden = cover
        timeButton.isHidden = cover || archive || w < 500
        let body = dashboard ? 74 : headerY + 34
        let maxHeight = dashboard ? navY - body - 9 : footerY - body
        let chartHeight = max(UsageView.contentHeight, min(622, maxHeight - 30))
        let viewport = max(0, dashboard ? min(chartHeight, maxHeight) : maxHeight)
        let start = dashboard ? body + max(0, (maxHeight - viewport) * 0.35) : body
        scroll.frame = NSRect(x: 0, y: start, width: w, height: viewport)
        scroll.documentView?.setFrameSize(
            NSSize(width: w, height: dashboard ? chartHeight : CGFloat(visibleEntries.count) * CostStyle.rowHeight))
        drawVisibleRows()
        scroll.isHidden = sourceExpanded || (!dashboard && visibleEntries.isEmpty)
        let toolsY = footerY + 6
        let hasPermissionButton = permissionHint && !showsWorld && !dashboard && !sourceExpanded
        sourceChip.isHidden = dashboard || hasPermissionButton
        sourceChip.title = sourceExpanded ? "收起说明" : narrow ? "来源" : "来源说明"
        sourceChip.frame = NSRect(x: w - inset - (narrow ? 54 : 74), y: toolsY, width: narrow ? 54 : 74, height: 29)
        editionChip.isHidden = page != .codex || hasPermissionButton
        editionChip.title = historical ? "返回榜单" : "历史 v4 表"
        editionChip.frame = NSRect(x: sourceChip.frame.minX - 86, y: toolsY, width: 84, height: 29)
        permission.isHidden = !hasPermissionButton
        permission.frame = NSRect(x: w - inset - 112, y: toolsY, width: 112, height: 29)
        clear.isHidden = dashboard || selection.isDefault || sourceExpanded
        clear.frame = NSRect(x: w - inset - 42, y: headerY, width: 42, height: 31)
        if compact { clear.frame.origin.y = y } else if archive { clear.frame.origin.x = c[1].maxX - 44 }
        sourceScroll.isHidden = !sourceExpanded
        sourceBody.isHidden = !sourceExpanded
        sourceLink.isHidden = !sourceExpanded || archive
        for b in families { b.isHidden = cover || showsWorld }
        for b in vendorButtons { b.isHidden = cover || !showsWorld }
        newChip.isHidden = cover
        sweetChip.isHidden = cover || showsWorld
        if sourceExpanded {
            search.isHidden = true
            sourceBody.stringValue = sourceText()
            let descY: CGFloat = 88
            let fontSize: CGFloat = w < 480 ? 12.5 : 14
            sourceBody.font = .systemFont(ofSize: fontSize)
            let measured = ceil(sourceBody.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: span, height: 2000)).height ?? 246) + 6
            sourceScroll.frame = NSRect(x: inset, y: descY, width: span, height: max(0, footerY - descY - 8))
            sourceBody.frame = NSRect(x: 0, y: 0, width: span, height: measured)
            sourceLink.frame = NSRect(x: 0, y: sourceBody.frame.maxY + 9, width: 206, height: 34)
            sourceDocument.setFrameSize(NSSize(width: span, height: archive ? measured : sourceLink.frame.maxY + 5))
        }
        emptyReset.isHidden = cover || !visibleEntries.isEmpty
        emptyReset.frame = NSRect(x: w / 2 - 62, y: scroll.frame.midY + (scroll.frame.height > 106 ? 18 : -16), width: 124, height: 32)
        emptyReset.title = favorites && entries.isEmpty ? "浏览模型" : "清除筛选"
        updateSpinner()
    }
    func applySelection(_ newValue: ModelCostSelection) {
        selection = newValue
        if search.stringValue != selection.search { search.stringValue = selection.search }
        let data = entries
        visibleEntries = selection.apply(to: data)
        if favorites {
            visibleEntries = visibleEntries.enumerated().map { index, row in
                var value = row
                value.originalRank = row.rank
                value.rank = index + 1
                return value
            }
        }
        if dashboard {
            scroll.documentView = usage
            updateUsage()
        } else {
            let doc = CostDocumentView(width: bounds.width, entries: visibleEntries, available: available)
            doc.isPinned = { [weak self] in self?.pins.contains($0.pinID) ?? false }
            doc.onChoose = { [weak self] in self?.onChooseModel?($0) }
            doc.onPin = { [weak self] in self?.toggleFavorite($0) ?? false }
            scroll.documentView = doc
        }
        for b in families {
            b.isHidden = showsWorld || dashboard
            b.state = selection.family == b.family ? .on : .off
            let count = data.filter { b.family == nil || $0.family == b.family }.count
            b.title = (b.family?.rawValue ?? "全部") + " " + String(count)
            b.toolTip = b.title + " 项"
            b.needsDisplay = true
        }
        for b in vendorButtons {
            b.isHidden = !showsWorld
            b.state = selection.vendor == b.vendor ? .on : .off
            b.needsDisplay = true
        }
        search.placeholderString = showsWorld ? "搜索模型或厂商" : favorites ? "搜索收藏" : "搜索模型或档位"
        search.setAccessibilityLabel(search.placeholderString)
        newChip.title = "新增 " + String(data.filter(\.isNew).count)
        sweetChip.title = "甜点位 " + String(data.filter { $0.emphasis == .sweetSpot }.count)
        newChip.isHidden = dashboard
        sweetChip.isHidden = dashboard || showsWorld
        newChip.toolTip = archive ? "参考图补录的档位" : "快照日期前 14 天发布的模型"
        sweetChip.toolTip = archive ? "参考图标记的甜点位" : "每个 Codex 系列距最高分 2 分内的最低成本档"
        newChip.state = selection.newOnly ? .on : .off
        sweetChip.state = selection.sweetSpotOnly ? .on : .off
        newChip.needsDisplay = true
        sweetChip.needsDisplay = true
        setAccessibilityLabel(page.title + "，" + String(visibleEntries.count) + " 项")
        layoutContent()
        scrollToTop()
        needsDisplay = true
    }
    private func sourceText() -> String {
        if archive {
            return "历史参考表  ·  v4.3.2\n\n原图整理于 2026 年 9 至 10 月，以 GPT-5.6 Luna 轻度为 1。这里的数字表示相对成本，只能在这张历史表内比较。历史档位保留原图评价和排序，不跟随在线榜单更新。"
        }
        let scope =
            showsWorld
            ? "世界榜采用 Current 视图，每个版本保留得分最高的档位。"
            : favorites
                ? "收藏按模型、来源榜单和档位保存在本机。名次来自各自榜单，只展示当前榜单中仍有评测数据的项目。" : "Codex 榜采用 OpenAI 标准档及世界榜补充的评测档，排除加速定价。甜点位取同系列最高显示分数 2 分内成本最低的一档。"
        return "Artificial Analysis  ·  Intelligence Index v" + edition.version + "\n\n" + scope
            + "\n\n分数越高代表该项综合评测表现越好。成本和耗时按评测任务加权平均，横线表示未公布。实际对话的额度消耗和响应时间会随任务变化。\n\n新增涵盖快照日期前 14 天内发布的模型。\n网页时间  "
            + Self.stamp.string(from: edition.asOf) + "     核对时间  " + Self.stamp.string(from: edition.checked)
    }
    func setSourceExpanded(_ value: Bool) {
        sourceExpanded = value && !dashboard
        if sourceExpanded {
            window?.makeFirstResponder(self)
            sourceScroll.contentView.scroll(to: .zero)
        }
        layoutContent()
        needsDisplay = true
    }
    @objc private func toggleEdition() {
        historical.toggle()
        sourceExpanded = false
        applySelection(ModelCostSelection())
        Ink.slide(scroll, by: historical ? 14 : -14)
        if live && needsLiveRankings { RankingStore.shared.refresh() }
    }
    @objc private func changePage(_ sender: CostChip) {
        if let new = Shelf(rawValue: sender.tag) { select(new) }
    }
    func setWorldPage(_ value: Bool) { select(value ? .world : .codex) }
    func open(usage: Bool) {
        permissionHint = false
        let next: Shelf = usage ? .usage : lastTable
        if next == page && scroll.documentView == nil { applySelection(selection) }
        select(next)
        scrollToTop()
        updateUsage()
    }
    func select(_ next: Shelf) {
        let before = page
        if sourceExpanded { setSourceExpanded(false) }
        if next == page {
            layoutContent()
            scrollToTop()
            return
        }
        if window?.firstResponder is NSTextView { window?.makeFirstResponder(self) }
        filters[before] = selection
        positions[before] = scroll.documentVisibleRect.minY
        let oldX = indicator.layer?.presentation()?.position.x ?? indicator.layer?.position.x
        page = next
        if !dashboard { lastTable = next }
        permissionHint = false
        applySelection(filters[next] ?? ModelCostSelection())
        scrollTo(positions[next] ?? 0)
        if window?.isVisible == true && Ink.motion, let oldX {
            let move = CABasicAnimation(keyPath: "position.x")
            move.fromValue = oldX
            move.toValue = indicator.layer?.position.x
            move.duration = 0.25
            move.timingFunction = CAMediaTimingFunction(controlPoints: 0.19, 0.86, 0.29, 1)
            indicator.layer?.add(move, forKey: "tab")
            Ink.slide(scroll, by: next.rawValue > before.rawValue ? 17 : -17)
        }
        onPage?(page)
        if live && needsLiveRankings { RankingStore.shared.refresh() }
    }
    @objc private func openSource() {
        let address = showsWorld || favorites ? WorldModelRanking.source : "https://artificialanalysis.ai/providers/openai/"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }
    private func scrollTo(_ y: CGFloat) {
        let maximum = max(0, (scroll.documentView?.bounds.height ?? 0) - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(maximum, max(0, y))))
        scroll.reflectScrolledClipView(scroll.contentView)
        drawVisibleRows()
    }
    func scrollToTop() { scrollTo(0) }
    func controlTextDidChange(_ obj: Notification) {
        permissionHint = false
        sourceExpanded = false
        var v = selection
        v.search = search.stringValue
        applySelection(v)
    }
    private func changeFilter(_ fn: (inout ModelCostSelection) -> Void) {
        permissionHint = false
        sourceExpanded = false
        var v = selection
        fn(&v)
        applySelection(v)
        Ink.slide(scroll, by: 6)
    }
    @objc private func chooseFamily(_ b: CostChip) { changeFilter { $0.family = b.family } }
    @objc private func chooseVendor(_ b: CostChip) { changeFilter { $0.vendor = b.vendor } }
    @objc private func toggleNew(_ b: CostChip) { changeFilter { $0.newOnly = b.state == .on } }
    @objc private func toggleSweet(_ b: CostChip) { changeFilter { $0.sweetSpotOnly = b.state == .on } }
    private func sort(_ method: ModelCostSelection.Sort) {
        changeFilter {
            $0.reverse = $0.sort == method && !$0.reverse
            $0.sort = method
        }
    }
    @objc private func sortScore() { sort(.intelligence) }
    @objc private func sortCost() { sort(.cost) }
    @objc private func sortTime() { sort(.time) }
    @objc private func emptyAction() { if favorites && entries.isEmpty { select(.codex) } else { resetFilters() } }
    @objc private func resetFilters() { applySelection(ModelCostSelection()) }
    @objc private func toggleSource() { setSourceExpanded(!sourceExpanded) }
    @objc private func closeCosts() { onClose?() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
            let key = event.charactersIgnoringModifiers?.lowercased()
        {
            if let editor = window?.firstResponder as? NSTextView, editor === search.currentEditor() {
                switch key {
                case "a":
                    editor.selectAll(nil)
                    return true
                case "c":
                    editor.copy(nil)
                    return true
                case "v":
                    editor.pasteAsPlainText(nil)
                    return true
                case "x":
                    editor.cut(nil)
                    return true
                case "z":
                    editor.undoManager?.undo()
                    return true
                default: break
                }
            }
            if let i = Int(key), let page = Shelf(rawValue: i - 1) {
                select(page)
                return true
            }
            if key == "r" {
                refreshRankings()
                return true
            }
            if key == "f" && !dashboard {
                setSourceExpanded(false)
                window?.makeFirstResponder(search)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
    override func keyDown(with event: NSEvent) {
        let viewport = scroll.contentView.bounds.height
        let old = scroll.documentVisibleRect.minY
        switch event.keyCode {
        case 53: onClose?()
        case 125: scrollTo(old + CostStyle.rowHeight)
        case 126: scrollTo(old - CostStyle.rowHeight)
        case 121: scrollTo(old + viewport - CostStyle.rowHeight)
        case 116: scrollTo(old - viewport + CostStyle.rowHeight)
        case 115: scrollTo(0)
        case 119: scrollTo(.greatestFiniteMagnitude)
        default: super.keyDown(with: event)
        }
    }
    override func paintLayer() {
        let d = Ink.dark(self)
        let w = bounds.width
        let x = padding
        let muted = Ink.sub(d)
        let main = Ink.main(d)
        Ink.surface(bounds, dark: d, radius: 26)
        let titleWidth = (dashboard || sourceExpanded || w < 510 ? reload : search).frame.minX - x - 8
        let heading = sourceExpanded ? "数据来源与说明" : archive ? "历史对照表" : page.title
        Ink.text(heading, NSRect(x: x, y: 10, width: titleWidth, height: 33), 23, main, .bold)
        let count = visibleEntries.count == entries.count ? "\(entries.count) 项" : "\(visibleEntries.count) / \(entries.count) 项"
        let old = edition.asOf.timeIntervalSinceNow < -48 * 3600
        var stamp = count + "   ·   AA v" + edition.version + "   ·   " + (old ? "缓存 " : "") + Self.stamp.string(from: edition.asOf)
        if titleWidth < 238 {
            stamp = count + "  ·  v" + edition.version + "  ·  " + String(Self.stamp.string(from: edition.asOf).prefix(5))
        }
        if archive { stamp = count + "   ·   v4.3.2   ·   2026/09–10" }
        if dashboard { stamp = "Codex   ·   账户额度与近 7 天外网流量" }
        Ink.text(
            stamp, NSRect(x: x, y: 41, width: titleWidth, height: 22), 12, !dashboard && !archive && old ? Ink.gold(d) : muted, .medium,
            digits: true)
        if !dashboard {
            if !sourceExpanded {
                let c = columns
                Ink.text("#", NSRect(x: c[0].minX, y: headerY, width: c[0].width, height: 34), 13, muted, .medium, .center)
                Ink.text(
                    showsWorld ? "模型与厂商" : "模型与档位", NSRect(x: c[1].minX, y: headerY, width: c[1].width, height: 34), 12, muted, .medium)
                if archive && w >= 500 {
                    Ink.text("用途与评价", NSRect(x: c[4].minX, y: headerY, width: c[4].width, height: 34), 12, muted, .medium, .right)
                }
                Ink.line(d).setFill()
                NSRect(x: x, y: headerY + 33, width: w - 2 * x, height: 0.6).fill()
            }
            if !emptyReset.isHidden {
                let empty = favorites && entries.isEmpty
                let center = scroll.frame.midY
                if scroll.frame.height >= 158 {
                    Ink.icon(
                        empty ? "star" : "magnifyingglass", NSRect(x: w / 2 - 16, y: center - 78, width: 32, height: 32),
                        empty ? Ink.gold(d) : muted, .regular)
                }
                if scroll.frame.height > 106 {
                    Ink.text(
                        empty ? "还没有收藏" : "没有匹配的模型", NSRect(x: x, y: center - 40, width: w - 2 * x, height: 26), 16, main, .semibold,
                        .center)
                    Ink.text(
                        empty ? "点模型右边的星标，把常用档位留在这里" : "换个关键词，或试试清除筛选", NSRect(x: x, y: center - 14, width: w - 2 * x, height: 23), 13,
                        muted, .regular, .center)
                }
            }
            Ink.line(d).setFill()
            NSRect(x: x, y: footerY, width: w - 2 * x, height: 0.6).fill()
            let permissionShown = !permission.isHidden
            let end = permissionShown ? permission.frame.minX : (editionChip.isHidden ? sourceChip : editionChip).frame.minX
            let checked = Self.stamp.string(from: edition.checked)
            var hint = showsWorld ? "保留原榜名次" : favorites ? "收藏保存在本机" : !pickerAllowed ? "切换模型需辅助功能权限" : "点名称切换模型，档位以 Codex 为准"
            if archive {
                hint = "历史相对成本，以 Luna 轻度为 1"
            } else {
                hint =
                    "核对 " + (Calendar.current.isDateInToday(edition.checked) ? String(checked.suffix(5)) : checked) + "   ·   " + hint
            }
            if end - x < 320 {
                hint =
                    archive ? "历史相对成本" : "核对 " + (Calendar.current.isDateInToday(edition.checked) ? String(checked.suffix(5)) : checked)
                if !archive && end - x > 160 { hint += showsWorld ? " · 原榜名次" : favorites ? " · 本机收藏" : " · 仅切模型" }
            }
            if let selectionNotice, !showsWorld { hint = selectionNotice }
            if let notice, !archive { hint = notice }
            if permissionShown { hint = end - x < 315 ? "切换模型需辅助功能权限" : "切换模型需要允许“Codex流量与额度”使用辅助功能" }
            Ink.text(
                hint, NSRect(x: x, y: footerY + 5, width: end - x - 6, height: 30), 12,
                permissionShown || (failed && !archive) ? Ink.gold(d) : notice == nil ? muted : Ink.blue(d), .regular)
        }
        let nav = NSRect(x: (w - navWidth) / 2, y: navY, width: navWidth, height: 46)
        let path = NSBezierPath(roundedRect: nav, xRadius: 23, yRadius: 23)
        NSGraphicsContext.saveGraphicsState()
        if !Ink.solid {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(d ? 0.25 : 0.115)
            shadow.shadowBlurRadius = 10
            shadow.shadowOffset = NSSize(width: 0, height: -2)
            shadow.set()
        }
        Ink.rgb(d ? 0x25272B : 0xFFFFFF).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()
        Ink.line(d).setStroke()
        path.lineWidth = 0.7
        path.stroke()
    }
}

private final class ModelCostsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class ModelCostsPopover {
    private(set) var panel: NSPanel?
    private var retainedNavigation: ModelCostsView.Navigation?
    private var pendingRelease: DispatchWorkItem?
    private var outsideMonitor: Any?
    private var localMonitor: Any?
    private var anchor: NSWindow?
    private var expanded = false
    private var transition = UUID()
    private let animationsEnabled: Bool
    weak var tile: QuotaBarView?
    var onRefreshUsage: (() -> Void)?
    var onCheck: (() -> Void)?
    var onChooseModel: ((ModelCostEntry) -> Void)?
    var view: ModelCostsView? { (panel?.contentView as? GlassHost)?.body as? ModelCostsView }
    private var noticeID = 0
    var selectionNotice: String? {
        didSet {
            view?.selectionNotice = selectionNotice
            noticeID += 1
            guard selectionNotice != nil else { return }
            let id = noticeID
            DispatchQueue.main.asyncAfter(deadline: .now() + 9) { [weak self] in
                guard let self, self.noticeID == id else { return }
                self.selectionNotice = nil
            }
        }
    }
    func showPermission() { view?.showPermission() }
    func updateUsage() { view?.updateUsage() }
    private func showPage(_ page: Shelf) {
        tile?.usageExpanded = page == .usage
        tile?.costsExpanded = page != .usage
    }
    var needsLiveRankings: Bool { isVisible && view?.needsLiveRankings == true }
    var isVisible: Bool { expanded && panel?.isVisible == true }
    private var shouldAnimate: Bool { animationsEnabled && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    init(animationsEnabled: Bool = true) { self.animationsEnabled = animationsEnabled }
    static func frame(above anchor: NSRect, screen: NSRect) -> NSRect {
        let safe = screen.insetBy(dx: 12, dy: 12)
        let above = safe.maxY - anchor.maxY - 8
        let below = anchor.minY - safe.minY - 8
        let left = anchor.minX - safe.minX - 8
        let right = safe.maxX - anchor.maxX - 8
        var width = min(720, safe.width)
        let minimum = CostStyle.bodyY(width) + 105 + 3 * CostStyle.rowHeight
        let side = max(above, below) < minimum && max(left, right) >= 510
        if side { width = min(width, max(left, right)) }
        let down = above < minimum && below > above
        let space = side ? safe.height : (down ? below : above)
        let fixed = CostStyle.bodyY(width) + 105
        let rows = max(1, min(10, floor((space - fixed) / CostStyle.rowHeight)))
        let height = min(safe.height, fixed + rows * CostStyle.rowHeight)
        let targetX = side ? (left > right ? anchor.minX - width - 8 : anchor.maxX + 8) : anchor.maxX - width
        let targetY = side ? anchor.midY - height / 2 : down ? anchor.minY - height - 8 : anchor.maxY + 8
        return NSRect(
            x: min(max(targetX, safe.minX), safe.maxX - width),
            y: min(max(targetY, safe.minY), safe.maxY - height), width: width, height: height)
    }
    func toggle(above window: NSWindow, usage: Bool = false) {
        if isVisible && (view?.page == .usage) == usage { close() } else { show(above: window, usage: usage) }
    }
    func show(above window: NSWindow, usage: Bool = false) {
        guard window.isVisible else { return }
        guard !expanded else {
            view?.open(usage: usage)
            reposition()
            return
        }
        pendingRelease?.cancel()
        pendingRelease = nil
        if panel == nil {
            let p = ModelCostsPanel(
                contentRect: NSRect(x: 0, y: 0, width: 720, height: 740), styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.level = .floating
            p.animationBehavior = .none
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let content = ModelCostsView(size: p.frame.size)
            if let retainedNavigation { content.restore(retainedNavigation) }
            content.onClose = { [weak self] in self?.close() }
            content.onChooseModel = { [weak self] entry in self?.onChooseModel?(entry) }
            content.selectionNotice = selectionNotice
            content.tile = tile
            content.onCheck = { [weak self] in self?.onCheck?() }
            content.onRefreshUsage = { [weak self] in self?.onRefreshUsage?() }
            content.onPage = { [weak self] page in self?.showPage(page) }
            p.contentView = GlassHost(content, radius: 26)
            panel = p
        }
        guard let p = panel, let screen = window.screen ?? NSScreen.main else { return }
        transition = UUID()
        anchor = window
        p.appearance = window.appearance
        let target = Self.frame(above: window.frame, screen: screen.visibleFrame)
        let animate = shouldAnimate
        let wasVisible = p.isVisible
        p.setFrame(target, display: true)
        p.alphaValue = 1
        view?.open(usage: usage)
        if p.parent !== window {
            p.parent?.removeChildWindow(p)
            window.addChildWindow(p, ordered: .above)
        }
        p.makeKeyAndOrderFront(nil)
        view?.beginUpdates()
        if let view { p.makeFirstResponder(view) }
        expanded = true
        if !args.contains("--cost-interaction-test") {
            outsideMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.dismissIfOutside(at: NSEvent.mouseLocation)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            if event.type == .keyDown && event.keyCode == 53, let self,
                let panel = self.panel, event.window === panel,
                (panel.firstResponder as? NSTextView)?.hasMarkedText() != true
            {
                self.close()
                return nil
            }
            if event.type != .keyDown {
                self?.dismissIfOutside(
                    at: event.window.map { $0.convertPoint(toScreen: event.locationInWindow) } ?? NSEvent.mouseLocation)
            }
            return event
        }
        showPage(view?.page ?? .codex)
        if animate { animateContent(opening: true, fresh: !wasVisible) } else { resetContentMotion() }
    }
    private func resetContentMotion() {
        guard let layer = panel?.contentView?.layer else { return }
        layer.removeAnimation(forKey: "cost.opacity")
        layer.removeAnimation(forKey: "cost.offset")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
    }
    private func animateContent(opening: Bool, fresh: Bool = false) {
        guard let layer = panel?.contentView?.layer else { return }
        let presentation = layer.presentation()
        let below = (panel?.frame.midY ?? 0) < (anchor?.frame.midY ?? 0)
        let sign: CGFloat = ((layer.superlayer?.isGeometryFlipped ?? layer.isGeometryFlipped) != below) ? 1 : -1
        let fromOpacity = fresh ? Float(0) : (presentation?.opacity ?? layer.opacity)
        let small = CATransform3DScale(
            CATransform3DMakeTranslation(layer.bounds.width * 0.014, sign * layer.bounds.height * 0.024, 0), 0.964, 0.964, 1)
        let start = fresh ? small : (presentation?.transform ?? layer.transform)
        let end = opening ? CATransform3DIdentity : small
        let toOpacity: Float = opening ? 1 : 0
        let duration = opening ? 0.235 : 0.14
        layer.removeAnimation(forKey: "cost.opacity")
        layer.removeAnimation(forKey: "cost.offset")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = toOpacity
        layer.transform = end
        CATransaction.commit()
        let opacity = CABasicAnimation(keyPath: "opacity")
        opacity.fromValue = fromOpacity
        opacity.toValue = toOpacity
        opacity.duration = duration
        opacity.timingFunction = CAMediaTimingFunction(name: opening ? .easeOut : .easeIn)
        let offset = CABasicAnimation(keyPath: "transform")
        offset.fromValue = NSValue(caTransform3D: start)
        offset.toValue = NSValue(caTransform3D: end)
        offset.duration = duration
        offset.timingFunction = opening ? CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.26, 1) : opacity.timingFunction
        layer.add(opacity, forKey: "cost.opacity")
        layer.add(offset, forKey: "cost.offset")
    }

    func dismissIfOutside(at mouse: NSPoint) {
        if panel?.frame.contains(mouse) != true && anchor?.frame.contains(mouse) != true { close() }
    }
    func reposition() {
        guard expanded, let anchor = anchor, let panel = panel, let screen = anchor.screen ?? NSScreen.main else { return }
        let target = Self.frame(above: anchor.frame, screen: screen.visibleFrame)
        if panel.frame != target { panel.setFrame(target, display: true) }
        if panel.appearance != anchor.appearance { panel.appearance = anchor.appearance }
    }
    fileprivate func releaseHiddenPanel() {
        guard !expanded, let p = panel, !p.isVisible else { return }
        retainedNavigation = view?.navigation
        p.contentView = nil
        p.close()
        panel = nil
        pendingRelease = nil
    }
    func close(animated: Bool = true) {
        guard expanded || panel?.isVisible == true || outsideMonitor != nil || localMonitor != nil else { return }
        transition = UUID()
        let token = transition
        let wasExpanded = expanded
        expanded = false
        if let monitor = outsideMonitor {
            NSEvent.removeMonitor(monitor)
            outsideMonitor = nil
        }
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
        if wasExpanded {
            view?.stopSpinner()
            tile?.usageExpanded = false
            tile?.costsExpanded = false
        }
        guard let p = panel, p.isVisible else {
            anchor = nil
            return
        }
        let finish = { [weak self, weak p] in
            guard let self = self, let p = p, self.transition == token, !self.expanded else { return }
            p.parent?.removeChildWindow(p)
            p.orderOut(nil)
            p.alphaValue = 1
            self.resetContentMotion()
            self.anchor = nil
            self.view?.releaseRows()
            // Keep quick reopen responsive. Return the native glass and its backing
            // surfaces to AppKit after the user leaves, preserving only navigation.
            let job = DispatchWorkItem { [weak self] in self?.releaseHiddenPanel() }
            self.pendingRelease = job
            DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: job)
        }
        if animated && shouldAnimate && wasExpanded {
            animateContent(opening: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: finish)
        } else {
            finish()
        }
    }
}

func modelCostSelfTests() {
    rankingSelfTests()
    let world = WorldModelRanking.entries
    precondition(world.compactMap(\.worldRank) == Array(1...78))
    precondition(world.prefix(3).map(\.score) == [65, 64, 62])
    precondition(world.filter { $0.displayedCost == "—" }.count == 19)
    var worldSort = ModelCostSelection()
    worldSort.sort = .cost
    let sortedWorld = worldSort.apply(to: world)
    precondition(sortedWorld.first?.displayedCost == "$0.00" && sortedWorld.last?.displayedCost == "—")
    precondition(sortedWorld.first(where: { $0.score == 65 })?.worldRank == 1)
    var clock = ModelCostSelection()
    clock.sort = .time
    precondition(clock.apply(to: world).last?.seconds == nil)
    clock.reverse = true
    let slowest = clock.apply(to: world)
    precondition(slowest.first?.seconds == world.compactMap(\.seconds).max() && slowest.last?.seconds == nil)
    clock.sort = .cost
    precondition(
        clock.apply(to: world).first?.rawCost == world.compactMap(\.rawCost).max() && clock.apply(to: world).last?.rawCost == nil)
    clock.sort = .intelligence
    clock.vendor = "OpenAI"
    precondition(clock.apply(to: world).allSatisfy { $0.developer == "OpenAI" })
    let rows = ModelCostEntry.historical
    let current = ModelCostEntry.current
    precondition(current.count == 41 && current.allSatisfy(\.usesUSD))
    precondition(Set(current.map { $0.model + $0.tier }).count == current.count)
    let astra = current.filter { $0.model == "GPT-6.3 Astra" }
    let sol = current.filter { $0.model == "GPT-6.2 Sol" }
    precondition(astra.map(\.score) == [64, 63, 62, 61, 57, 43])
    precondition(astra.map(\.consumption) == ["6.13", "18.53", "2.74", "1.95", "1.01", "0.39"])
    precondition(sol.map(\.score) == [57, 56, 55, 52, 41])
    precondition(sol.map(\.consumption) == ["1.01", "0.65", "0.56", "0.41", "0.18"])
    precondition(current.filter(\.isNew).count == 6)
    precondition(rows.count == 41 && Set(rows.map { $0.model + $0.tier }).count == 41)
    precondition(rows.filter { !$0.isNew }.count == 35 && rows.filter { $0.isNew }.count == 6)
    precondition(ModelCostEntry.additions.map { $0.score } == [48, 45, 44, 41, 36, 33])
    precondition(ModelCostEntry.additions.map { $0.consumption } == ["40", "19", "13", "10", "5", "11"])
    precondition(rows.contains { $0.model == "GPT-6 Sol" && $0.tier == "最高" && !$0.isNew })
    precondition(rows.first?.score == 53 && rows.first?.consumption == "326")
    precondition(rows.first { $0.model == "GPT-6 Luna" && $0.tier == "轻度" }?.consumption == "0.45" && rows.last?.consumption == "1")
    precondition(zip(rows, rows.dropFirst()).allSatisfy { $0.0.score >= $0.1.score })
    var filter = ModelCostSelection()
    precondition(filter.apply(to: rows).map { $0.model + $0.tier } == rows.map { $0.model + $0.tier })
    filter.family = .terra
    precondition(filter.apply(to: rows).count == 11)
    filter.newOnly = true
    precondition(filter.apply(to: rows).count == 6)
    filter.sweetSpotOnly = true
    precondition(filter.apply(to: rows).map { $0.tier } == ["中"])
    filter.family = .luna
    precondition(filter.apply(to: rows).isEmpty)
    filter = ModelCostSelection()
    filter.search = "gpt6.1 TERRA 无推理"
    precondition(filter.apply(to: rows).first?.consumption == "11" && filter.apply(to: rows).count == 1)
    filter.search = "terra 最高"
    precondition(filter.apply(to: rows).count == 2)
    filter = ModelCostSelection()
    filter.sort = .cost
    let cheapest = filter.apply(to: rows)
    precondition(cheapest.first?.consumption == "0.45" && cheapest.last?.consumption == "326")
    precondition(zip(cheapest, cheapest.dropFirst()).allSatisfy { Double($0.0.consumption)! <= Double($0.1.consumption)! })
    for width: CGFloat in [540, 560, 640, 720] {
        let columns = CostStyle.columns(width)
        precondition(columns.allSatisfy { $0.width > 0 && $0.minX >= 0 && $0.maxX <= width })
        precondition(zip(columns, columns.dropFirst()).allSatisfy { $0.0.maxX < $0.1.minX })
    }
    print("PASS: combined filters, case/spacing and highest-tier aliases, decimal cost ordering and responsive columns")
    for screen in [NSRect(x: 0, y: 25, width: 1440, height: 875), NSRect(x: -1280, y: 0, width: 1280, height: 760)] {
        let anchor = NSRect(x: screen.maxX - 168, y: screen.minY + 16, width: 152, height: 152)
        let frame = ModelCostsPopover.frame(above: anchor, screen: screen)
        precondition(screen.contains(frame) && frame.minY > anchor.maxY && frame.maxX == anchor.maxX)
        for dx in [16.0, screen.width / 2 - 76, screen.width - 168] {
            for dy in stride(from: 16.0, through: screen.height - 168, by: 40) {
                let tile = NSRect(x: screen.minX + dx, y: screen.minY + dy, width: 152, height: 152)
                let placed = ModelCostsPopover.frame(above: tile, screen: screen)
                precondition(screen.contains(placed) && !placed.intersects(tile))
            }
        }
    }
    print("PASS: 35 retained rows, 6 new Terra tiers and exact values, stable ranking, decimal consumption and upward placement")
}

func renderCostPreview(path: String, dark: Bool, full: Bool) throws {
    let previewWidth: CGFloat = args.contains("--cost-tiny-preview") ? 398 : args.contains("--cost-compact-preview") ? 560 : 720
    let world = args.contains("--world-ranking-preview")
    let count = world ? WorldModelRanking.entries.count : ModelCostEntry.current.count
    let size = NSSize(
        width: previewWidth,
        height: full
            ? CGFloat(count) * CostStyle.rowHeight + CostStyle.bodyY(previewWidth) + 105
            : CostStyle.bodyY(previewWidth) + 105 + 8 * CostStyle.rowHeight)
    let cost = ModelCostsView(size: size)
    if world { cost.setWorldPage(true) }
    cost.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let host = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    host.isReleasedWhenClosed = false
    host.contentView = cost
    var selection = ModelCostSelection()
    if args.contains("--cost-terra-preview") { selection.family = .terra }
    if args.contains("--cost-empty-preview") { selection.search = "没有这个模型" }
    if args.contains("--cost-time-preview") { selection.sort = .time }
    if args.contains("--cost-cheap-preview") { selection.sort = .cost }
    cost.applySelection(selection)
    if args.contains("--saved-preview") {
        for i in [0, 3, 6, 11, 17, 22] { cost.toggleFavorite(ModelCostEntry.current[i]) }
        for i in [0, 2, 3] { cost.toggleFavorite(WorldModelRanking.entries[i]) }
        cost.select(.saved)
    }
    let sample = QuotaBarView(frame: NSRect(origin: .zero, size: barSize))
    if args.contains("--usage-preview") {
        sample.snapshot = QuotaSnapshot.parse([
            "rateLimits": [
                "primary": [
                    "usedPercent": 18, "windowDurationMins": 300, "resetsAt": Date().addingTimeInterval(7760).timeIntervalSince1970,
                ],
                "secondary": [
                    "usedPercent": 36, "windowDurationMins": 10080, "resetsAt": Date().addingTimeInterval(266400).timeIntervalSince1970,
                ],
            ]
        ])
        sample.connectivity = ConnectivitySnapshot(
            checks: [ServiceCheck(name: "示例", state: .reachable, detail: "可达")], checkedAt: Date())
        sample.traffic.updatedAt = Date()
        sample.traffic.proxyAvailable = true
        sample.traffic.proxyStatus = "Clash Verge 出站统计已连接"
        for (i, mb) in [41, 220, 160, 305, 90, 242, 138].enumerated() {
            let amount = UInt64(mb) * 1_000_000
            sample.traffic.history.add(
                ByteTotals(received: i == 0 ? 36_200_000 : amount * 4 / 5, sent: i == 0 ? 4_800_000 : amount / 5), group: "预览",
                now: Calendar.current.date(byAdding: .day, value: -i, to: Date())!)
        }
        cost.tile = sample
        cost.select(.usage)
    }
    if args.contains("--cost-source-preview") { cost.setSourceExpanded(true) }
    cost.layoutSubtreeIfNeeded()
    cost.scrollToTop()
    guard let bitmap = cost.bitmapImageRepForCachingDisplay(in: cost.bounds) else { throw AppServer.Failure(text: "无法绘制成本表预览") }
    cost.appearance?.performAsCurrentDrawingAppearance { cost.cacheDisplay(in: cost.bounds, to: bitmap) }
    if args.contains("--panel-only") {
        guard let png = bitmap.representation(using: .png, properties: [:]) else { throw AppServer.Failure(text: "无法生成预览") }
        try png.write(to: URL(fileURLWithPath: path))
        host.orderOut(nil)
        return
    }
    let tableImage = NSImage(size: size)
    tableImage.addRepresentation(bitmap)
    let canvas = NSSize(width: size.width + 40, height: size.height + 204)
    let image = NSImage(size: canvas)
    image.lockFocus()
    (dark ? NSColor(white: 0.055, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
    NSRect(origin: .zero, size: canvas).fill()
    tableImage.draw(in: NSRect(x: 20, y: 184, width: size.width, height: size.height))
    let bar = QuotaBarView(frame: NSRect(origin: .zero, size: barSize))
    bar.appearance = cost.appearance
    bar.costsExpanded = !args.contains("--usage-preview")
    bar.usageExpanded = !bar.costsExpanded
    bar.snapshot = QuotaSnapshot.parse([
        "rateLimits": [
            "secondary": [
                "usedPercent": 36, "windowDurationMins": 10080,
                "resetsAt": Date().addingTimeInterval(3 * 86400 + 7200).timeIntervalSince1970,
            ]
        ]
    ])
    bar.connectivity = ConnectivitySnapshot(checks: [ServiceCheck(name: "示例", state: .reachable, detail: "示例")], checkedAt: Date())
    bar.traffic.updatedAt = Date()
    bar.traffic.proxyAvailable = true
    bar.traffic.history.add(ByteTotals(received: 36_200_000, sent: 4_800_000), group: "预览")
    let square = NSImage(size: barSize, flipped: true) { rect in
        bar.appearance?.performAsCurrentDrawingAppearance { bar.draw(rect) }
        return true
    }
    square.draw(in: NSRect(x: canvas.width - barSize.width - 20, y: 20, width: barSize.width, height: barSize.height))
    image.unlockFocus()
    try writePNG(image, to: URL(fileURLWithPath: path))
    host.orderOut(nil)
}

func costInteractionTest(directory: String) throws {
    let root = URL(fileURLWithPath: directory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let screen = NSScreen.main!.visibleFrame
    let anchor = FloatingPanel(
        contentRect: NSRect(x: screen.maxX - 168, y: screen.minY + 16, width: 152, height: 152),
        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    anchor.isReleasedWhenClosed = false
    anchor.level = .floating
    anchor.isOpaque = false
    anchor.backgroundColor = .clear
    anchor.hasShadow = true
    let bar = QuotaBarView(frame: NSRect(origin: .zero, size: barSize))
    anchor.contentView = GlassHost(bar, radius: 23)
    let popup = ModelCostsPopover()
    popup.tile = bar
    bar.onToggleUsage = { popup.toggle(above: anchor, usage: true) }
    var presses = 0
    var drops = 0
    var refreshes = 0
    bar.onToggleCosts = {
        presses += 1
        popup.toggle(above: anchor)
    }
    bar.onDrop = { drops += 1 }
    bar.onRefresh = {
        refreshes += 1
        popup.close()
    }
    anchor.orderFrontRegardless()
    func pump() {
        let deadline = Date().addingTimeInterval(0.35)
        repeat {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            NSApp.updateWindows()
            CATransaction.flush()
            RunLoop.current.run(until: Date().addingTimeInterval(0.005))
        } while Date() < deadline
    }
    func event(_ type: NSEvent.EventType, clicks: Int = 1) -> NSEvent {
        NSEvent.mouseEvent(
            with: type, location: NSPoint(x: 60, y: 103), modifierFlags: [], timestamp: 0, windowNumber: anchor.windowNumber,
            context: nil, eventNumber: 0, clickCount: clicks, pressure: 0)!
    }
    precondition(!popup.isVisible)
    bar.mouseDown(with: event(.leftMouseDown))
    bar.mouseUp(with: event(.leftMouseUp))
    pump()
    precondition(popup.isVisible && presses == 1 && drops == 0)
    if !(popup.panel!.frame.minY > anchor.frame.maxY && screen.contains(popup.panel!.frame)) {
        fputs(
            "placement actual=\(popup.panel!.frame) anchor=\(anchor.frame) screen=\(screen) expected=\(ModelCostsPopover.frame(above: anchor.frame, screen: screen))\n",
            stderr)
    }
    precondition(popup.panel!.frame.minY > anchor.frame.maxY && screen.contains(popup.panel!.frame))
    let cost = popup.view!
    precondition(cost.visibleEntries.count == 41 && cost.visibleEntries.first?.model == "GPT-6.3 Astra")
    let worldTab = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "世界排行" }!
    worldTab.performClick(nil)
    precondition(worldTab.state == .on && cost.visibleEntries.count == 78 && cost.scroll.documentView!.subviews.count < 20)
    let time = cost.subviews.compactMap { $0 as? CostSortButton }.first { $0.title.hasPrefix("分钟") }!
    time.performClick(nil)
    precondition(cost.visibleEntries.first?.seconds == WorldModelRanking.entries.compactMap(\.seconds).min())
    time.performClick(nil)
    precondition(cost.visibleEntries.first?.seconds == WorldModelRanking.entries.compactMap(\.seconds).max())
    let vendor = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "OpenAI" }!
    vendor.performClick(nil)
    precondition(!cost.visibleEntries.isEmpty && cost.visibleEntries.allSatisfy { $0.developer == "OpenAI" })
    let worldSearch = cost.subviews.compactMap { $0 as? NSSearchField }.first!
    precondition(worldSearch.placeholderString == "搜索模型或厂商")
    var worldFilter = ModelCostSelection()
    worldFilter.search = "OpenAI Sol"
    cost.applySelection(worldFilter)
    precondition(cost.visibleEntries.map(\.worldRank) == [6])
    let codexTab = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "Codex 模型" }!
    codexTab.performClick(nil)
    precondition(codexTab.state == .on && cost.visibleEntries.count == 41)
    worldTab.performClick(nil)
    precondition(cost.visibleEntries.map(\.worldRank) == [6])
    codexTab.performClick(nil)
    let edition = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "历史 v4 表" }!
    let latestOnly = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "新增 6" }!
    latestOnly.performClick(nil)
    precondition(cost.visibleEntries.count == 6 && cost.visibleEntries.allSatisfy { $0.model.hasPrefix("GPT-6.3") })
    edition.performClick(nil)
    precondition(cost.visibleEntries.count == 41)
    cost.scroll.contentView.scroll(
        to: NSPoint(x: 0, y: max(0, cost.scroll.documentView!.bounds.height - cost.scroll.contentView.bounds.height)))
    cost.scroll.reflectScrolledClipView(cost.scroll.contentView)
    let last = (cost.scroll.documentView as! CostDocumentView).rows[40]!
    precondition(last.frame.intersects(cost.scroll.documentVisibleRect))
    cost.scrollToTop()
    let terra = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title.hasPrefix("Terra") }!
    terra.performClick(nil)
    precondition(cost.visibleEntries.count == 11 && terra.state == .on)
    let newOnly = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title.hasPrefix("新增") }!
    newOnly.performClick(nil)
    precondition(cost.visibleEntries.count == 6 && newOnly.state == .on)
    let sweet = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title.hasPrefix("甜点位") }!
    sweet.performClick(nil)
    precondition(cost.visibleEntries.count == 1 && cost.visibleEntries[0].tier == "中")
    var empty = ModelCostSelection()
    empty.search = "没有这个模型"
    cost.applySelection(empty)
    precondition(cost.visibleEntries.isEmpty)
    let recover = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "清除筛选" }!
    precondition(!recover.isHidden)
    recover.performClick(nil)
    precondition(cost.visibleEntries.count == 41)
    let sort = cost.subviews.compactMap { $0 as? CostSortButton }.first { $0.title.hasPrefix("相对成本") }!
    sort.performClick(nil)
    precondition(cost.visibleEntries.first?.consumption == "0.45" && sort.state == .on)
    cost.applySelection(ModelCostSelection())
    cost.setSourceExpanded(true)
    precondition(
        cost.subviews.compactMap { ($0 as? NSScrollView)?.documentView }.flatMap { $0.subviews }.contains {
            ($0 as? NSTextField)?.stringValue.contains("v4.3.2") == true && !$0.isHiddenOrHasHiddenAncestor
        })
    cost.setSourceExpanded(false)
    func key(_ code: UInt16) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: popup.panel!.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code)!
    }
    cost.keyDown(with: key(119))
    precondition(last.frame.intersects(cost.scroll.documentVisibleRect))
    cost.keyDown(with: key(115))
    precondition(cost.scroll.documentVisibleRect.minY == 0)
    let find = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: popup.panel!.windowNumber, context: nil,
        characters: "f", charactersIgnoringModifiers: "f", isARepeat: false, keyCode: 3)!
    precondition(cost.performKeyEquivalent(with: find) && popup.panel?.firstResponder is NSTextView)
    let editor = popup.panel!.firstResponder as! NSTextView
    editor.insertText("luna", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
    pump()
    precondition(cost.visibleEntries.count == 10 && editor.selectedRange().location == 4)
    edition.performClick(nil)
    var requestedModels = [String]()
    popup.onChooseModel = { requestedModels.append($0.model) }
    let firstModelRow = (cost.scroll.documentView as! CostDocumentView).rows[0]!
    precondition(firstModelRow.modelButtonIsHittableForTest())
    firstModelRow.performModelClickForTest()
    precondition(requestedModels == [ModelCostEntry.reference[0].model])
    precondition(popup.isVisible)
    popup.panel?.makeFirstResponder(cost)
    firstModelRow.performPinForTest()
    let savedTab = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "我的收藏" }!
    savedTab.performClick(nil)
    precondition(cost.page == .saved && cost.visibleEntries.count == 1 && cost.visibleEntries.first?.model == firstModelRow.entry.model)
    cost.toggleFavorite(WorldModelRanking.entries[0])
    precondition(cost.visibleEntries.compactMap(\.rank) == [1, 2])
    (cost.scroll.documentView as! CostDocumentView).rows[0]!.performPinForTest()
    precondition(cost.visibleEntries.count == 1)
    (cost.scroll.documentView as! CostDocumentView).rows[0]!.performPinForTest()
    precondition(cost.visibleEntries.isEmpty)
    codexTab.performClick(nil)
    let trafficTap = NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 65, y: 43), modifierFlags: [], timestamp: 0, windowNumber: anchor.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    bar.mouseDown(with: trafficTap)
    bar.mouseUp(with: trafficTap)
    precondition(cost.page == .usage && bar.usageExpanded && !bar.costsExpanded && popup.isVisible)
    var usageRefreshes = 0
    popup.onRefreshUsage = { usageRefreshes += 1 }
    let refreshUsage = cost.subviews.compactMap { $0 as? CostChip }.first { $0.title == "刷新额度" }!
    refreshUsage.performClick(nil)
    precondition(usageRefreshes == 1 && cost.scroll.documentView is UsageView)
    let usageButtons = cost.scroll.documentView!.subviews.compactMap { $0 as? NSButton }
    precondition(usageButtons.count >= 8)
    // A sample should update the graph without repainting the sheet chrome
    // or the quota and connection regions. Use only synthetic local counters.
    bar.traffic.updatedAt = Date()
    bar.traffic.history.add(ByteTotals(received: 5_000_000, sent: 400_000), group: "test")
    popup.updateUsage()
    pump()
    let bands = cost.scroll.documentView!.subviews.compactMap { $0 as? PanelArtwork }
    precondition(bands.count == 5 && bands.allSatisfy { $0.layer?.contents != nil })
    let unchanged = bands.map { $0.layer!.contents! as AnyObject }
    let chrome = cost.layer!.contents! as AnyObject
    popup.updateUsage()
    pump()
    precondition(zip(bands, unchanged).allSatisfy { ($0.layer?.contents as AnyObject?) === $1 })
    bar.traffic.history.add(ByteTotals(received: 1_000_000), group: "test")
    popup.updateUsage()
    pump()
    precondition((cost.layer?.contents as AnyObject?) === chrome)
    precondition((bands[0].layer?.contents as AnyObject?) === unchanged[0])
    precondition((bands[1].layer?.contents as AnyObject?) !== unchanged[1])
    precondition((bands[4].layer?.contents as AnyObject?) === unchanged[4])
    usageButtons[2].performClick(nil)
    popup.toggle(above: anchor)
    precondition(cost.page == .codex && !bar.usageExpanded && bar.costsExpanded)
    popup.showPermission()
    precondition(cost.subviews.contains { ($0 as? CostChip)?.title == "辅助功能设置" && !$0.isHidden })
    worldTab.performClick(nil)
    codexTab.performClick(nil)
    bar.mouseDown(with: event(.leftMouseDown))
    bar.mouseUp(with: event(.leftMouseUp))
    pump()
    precondition(!popup.isVisible && presses == 2)
    bar.mouseDown(with: event(.leftMouseDown))
    bar.mouseUp(with: event(.leftMouseUp))
    pump()
    precondition(popup.isVisible && cost.scroll.documentVisibleRect.minY == 0 && !(cost.scroll.documentView?.subviews.isEmpty ?? true))
    bar.mouseDown(with: event(.leftMouseDown, clicks: 2))
    bar.mouseUp(with: event(.leftMouseUp, clicks: 2))
    pump()
    precondition(!popup.isVisible && refreshes == 1 && presses == 3 && drops == 0)
    popup.show(above: anchor)
    pump()
    let escape = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: popup.panel!.windowNumber, context: nil,
        characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
    cost.keyDown(with: escape)
    pump()
    precondition(!popup.isVisible)
    popup.show(above: anchor)
    popup.dismissIfOutside(at: NSPoint(x: popup.panel!.frame.midX, y: popup.panel!.frame.midY))
    precondition(popup.isVisible)
    popup.dismissIfOutside(at: NSPoint(x: anchor.frame.midX, y: anchor.frame.midY))
    precondition(popup.isVisible)
    popup.dismissIfOutside(at: NSPoint(x: screen.minX + 2, y: screen.minY + 2))
    precondition(!popup.isVisible)
    pump()
    precondition(popup.panel?.isVisible == false)
    // A previous close completion must not hide a newly reopened panel.
    popup.show(above: anchor)
    popup.close()
    popup.show(above: anchor)
    pump()
    precondition(popup.isVisible && popup.panel?.alphaValue == 1)
    popup.close(animated: false)
    precondition(popup.panel?.isVisible == false)
    precondition(
        popup.panel?.contentView?.layer?.opacity == 1 && popup.panel?.contentView?.layer?.animation(forKey: "cost.opacity") == nil)
    let expected = popup.view?.page
    popup.releaseHiddenPanel()
    precondition(popup.panel == nil)
    popup.show(above: anchor)
    precondition(popup.view?.page == expected && popup.view !== cost && popup.view?.visibleEntries.count == 41)
    popup.close(animated: false)
    let instant = ModelCostsPopover(animationsEnabled: false)
    instant.show(above: anchor)
    precondition(instant.isVisible && instant.panel?.alphaValue == 1)
    instant.close()
    precondition(instant.panel?.isVisible == false)
    anchor.orderOut(nil)
    let action = NSEvent.mouseEvent(
        with: .leftMouseUp, location: NSPoint(x: 132, y: 136), modifierFlags: [], timestamp: 0, windowNumber: anchor.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 0)!
    bar.mouseDown(with: action)
    bar.mouseUp(with: action)
    precondition(refreshes == 2 && !popup.isVisible)
    let report: [String: Any] = [
        "unchangedLayersReused": true, "onlyTrafficRepainted": true,
        "panelRecreation": true, "favoritesToggleAndOrder": true, "trafficTileShortcut": true, "usageRefreshDispatch": true,
        "inlineAccessibilityHint": true,
        "viewportRendering": true, "singleRefresh": true, "worldVendor": true, "timeSortingBothWays": true,
        "nativeModelButtonDispatch": true, "interactiveFamilyFilters": true, "combinedNewSweetFilter": true, "emptyRecovery": true,
        "costSorting": true, "keyboardScrollAndFind": true, "liveSearchCaretPreserved": true, "layerAnimationCleanup": true,
        "sourceDisclosure": true, "rows": ModelCostEntry.current.count, "archiveRows": ModelCostEntry.historical.count,
        "newRows": ModelCostEntry.current.filter(\.isNew).count, "rapidReopenDuringAnimation": true, "immediateHideOnAppSwitch": true,
        "reducedMotionPath": true, "initiallyHidden": true, "clickToOpenAndClose": true, "upwardPlacement": true,
        "scrollToLastRow": true, "reopenAtTop": true, "doubleClickRefresh": true, "escapeDismiss": true, "outsideClickDismiss": true,
        "clicksDidNotSaveDragPosition": drops == 0,
    ]
    try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]).write(
        to: root.appendingPathComponent("interaction-report.json"))
    print("PASS: favorite order, isolated row recycling, usage shortcut and refresh, permission hint")
    print(
        "PASS: click open/close, upward placement, all 41 rows scrollable, reopening, double-click refresh, Escape and click/drag separation"
    )
}
