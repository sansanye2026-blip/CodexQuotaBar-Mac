import AppKit
import QuartzCore

/// The bar, its date label and the empty space above it share one accessible
/// hit target. Native buttons keep keyboard and VoiceOver activation intact.
private final class UsageControl: NSButton {
    private var tracking: NSTrackingArea?
    private(set) var hovered = false
    var paint: ((UsageControl) -> Void)?
    var activate: (() -> Void)?
    var navigate: ((Int) -> Void)?
    override var isFlipped: Bool { true }

    init() {
        super.init(frame: .zero)
        title = ""
        isBordered = false
        wantsLayer = true
        setButtonType(.momentaryChange)
        target = self
        action = #selector(pressed)
        focusRingType = .exterior
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) { paint?(self) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
    }
    override func resetCursorRects() { if isEnabled { addCursorRect(visibleRect, cursor: .pointingHand) } }
    override func keyDown(with event: NSEvent) {
        if let navigate, event.keyCode == 123 || event.keyCode == 124 {
            navigate(event.keyCode == 123 ? -1 : 1)
            return
        }
        super.keyDown(with: event)
    }
    @objc private func pressed() { if isEnabled { activate?() } }
    func highlightChange() {
        guard Ink.motion, window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.57
        fade.toValue = 1
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "usage.selection")
    }
}

final class UsageView: NSView {
    static let contentHeight: CGFloat = 482
    var onCheck: (() -> Void)?
    override var isFlipped: Bool { true }

    private struct Day {
        let key: String
        let label: String
        let bytes: ByteTotals?
        var amount: UInt64? { bytes?.total }
        var description: String {
            guard let bytes else { return "\(label)无记录" }
            return
                "\(label) 共 \(ByteTotals.format(bytes.total))，下载 \(ByteTotals.format(bytes.received))，上传 \(ByteTotals.format(bytes.sent))"
        }
    }
    private var quotaState: QuotaPresentation?
    private struct TrafficState: Equatable {
        let ready, healthy, active, proxy: Bool
        let status: String
        let error: String?
    }
    private var trafficState: TrafficState?
    // A changing number shouldn't make AppKit rebuild a 720 × 622 retina
    // surface. These non-interactive bands sit behind the live chart controls.
    private final class Band: PanelArtwork {
        weak var owner: UsageView?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func paintLayer() {
            guard let owner else { return }
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: -frame.minY)
            owner.paint(self)
        }
    }
    private let quotaBand = Band(), totalBand = Band(), axisBand = Band(), statusBand = Band(), networkBand = Band()
    private var bands: [Band] { [quotaBand, totalBand, axisBand, statusBand, networkBand] }
    private var snapshot: QuotaSnapshot?
    private var error: String?
    private var feedback: String?
    private var connection = ConnectivitySnapshot()
    private var traffic = TrafficSnapshot()
    private var days: [Day] = []
    private var selectedDate: String?
    private var columns: [UsageControl] = []
    private let check = UsageControl()
    private var ceiling: Double = 0
    private var selected: Int { days.firstIndex(where: { $0.key == selectedDate }) ?? 6 }

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "HH:mm:ss"
        f.timeZone = .autoupdatingCurrent
        return f
    }()
    private let pad: CGFloat = 22
    private let top: CGFloat = 208
    // Taller panels devote available space to the data rather than oversized margins.
    private var chartGrowth: CGFloat { max(0, bounds.height - Self.contentHeight) }
    private var baseline: CGFloat { 313 + chartGrowth }
    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsLayout = true
            needsDisplay = true
            columns.forEach { $0.needsDisplay = true }
        }
    }
    private var right: CGFloat { bounds.width - pad }
    private var width: CGFloat { right - pad }
    private var compact: Bool { width < 430 }
    private var plotWidth: CGFloat { width - (compact ? 44 : 62) }
    private var dark: Bool { Ink.dark(self) }
    private var primary: NSColor { Ink.main(dark) }
    private var secondary: NSColor { Ink.sub(dark) }
    private var blue: NSColor { Ink.rgb(dark ? 0x65ABFF : Ink.contrast ? 0x114DBB : 0x297BF2) }
    private var teal: NSColor { Ink.rgb(dark ? 0x4BDCC6 : Ink.contrast ? 0x006F64 : 0x16B7A4) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.group)
        for band in bands {
            band.wantsLayer = true
            band.owner = self
            band.setAccessibilityElement(false)
            addSubview(band)
        }
        for i in 0..<7 {
            let button = UsageControl()
            button.paint = { [weak self] control in self?.drawDay(i, control) }
            button.activate = { [weak self] in self?.select(i) }
            button.navigate = { [weak self] delta in
                guard let self else { return }
                let index = min(6, max(0, i + delta))
                self.window?.makeFirstResponder(self.columns[index])
                self.select(index)
            }
            columns.append(button)
            addSubview(button)
        }
        check.paint = { [weak self] button in self?.drawCheck(button) }
        check.activate = { [weak self] in self?.onCheck?() }
        addSubview(check)
        update(snapshot: nil, error: nil, feedback: nil, traffic: traffic, connectivity: connection)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let edges: [CGFloat] = [0, 118, 198, 337 + chartGrowth, 386 + chartGrowth, Self.contentHeight + chartGrowth]
        for (i, band) in bands.enumerated() {
            let target = NSRect(x: 0, y: edges[i], width: bounds.width, height: edges[i + 1] - edges[i])
            if band.frame != target { band.frame = target; band.needsDisplay = true }
        }
        for (index, button) in columns.enumerated() {
            let x = pad + round(CGFloat(index) * plotWidth / 7)
            let end = pad + round(CGFloat(index + 1) * plotWidth / 7)
            button.frame = NSRect(x: x, y: top - 8, width: end - x, height: 146 + chartGrowth)
        }
        check.frame = NSRect(
            x: right - (compact ? 82 : 106), y: 416 + chartGrowth,
            width: compact ? 82 : 106, height: 34)
    }

    func update(
        snapshot: QuotaSnapshot?, error: String?, feedback: String?,
        traffic: TrafficSnapshot, connectivity: ConnectivitySnapshot
    ) {
        let nextQuota = QuotaPresentation(snapshot, error, feedback)
        let nextTraffic = TrafficState(ready: traffic.updatedAt != nil, healthy: traffic.healthy,
            active: traffic.processCount != 0, proxy: traffic.proxyAvailable,
            status: traffic.proxyStatus, error: traffic.error)
        let quotaChanged = quotaState != nextQuota
        let statusChanged = trafficState != nextTraffic
        let networkHint = connectivity.tooltip
        let networkChanged = check.toolTip != networkHint
        quotaState = nextQuota
        trafficState = nextTraffic
        self.snapshot = snapshot
        self.error = error
        self.feedback = feedback
        self.traffic = traffic
        connection = connectivity
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let today = TrafficHistory.day(now)
        let previous = days
        let oldCeiling = ceiling
        // Track a calendar date rather than an offset so a selected past day
        // stays selected across midnight. Absence in history is not zero.
        if days.last?.key != today {
            days = (-6...0).map { offset in
                let date = calendar.date(byAdding: .day, value: offset, to: now) ?? now
                let key = TrafficHistory.day(date)
                let label = offset == 0 ? "今天" : String(key.suffix(5)).replacingOccurrences(of: "-", with: "/")
                return Day(key: key, label: label, bytes: traffic.history.days[key])
            }
            if !days.contains(where: { $0.key == selectedDate }) { selectedDate = nil }
        } else if days.contains(where: { day in
            let next = traffic.history.days[day.key]
            return next?.received != day.bytes?.received || next?.sent != day.bytes?.sent
        }) {
            days = days.map { Day(key: $0.key, label: $0.label, bytes: traffic.history.days[$0.key]) }
        } else if !statusChanged && !quotaChanged && !networkChanged {
            return
        }
        let maxAmount = Double(days.compactMap(\.amount).max() ?? 0)
        if maxAmount > 0 {
            let base = pow(10, floor(log10(maxAmount)))
            let step = [1.0, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10].first(where: { $0 * base >= maxAmount }) ?? 10
            ceiling = ceil(step * base)
        } else {
            ceiling = 0
        }
        if statusChanged {
            totalBand.needsDisplay = true
            statusBand.needsDisplay = true
        }
        if networkChanged {
            check.isEnabled = !connection.checking
            check.setAccessibilityLabel(connection.checking ? "正在检测 OpenAI 连接" : "重新检测 OpenAI 连接")
            check.toolTip = networkHint
            check.needsDisplay = true
            networkBand.needsDisplay = true
        }
        if quotaChanged { quotaBand.needsDisplay = true }
        let summary = snapshot?.windows.filter { !$0.expired() }.map { "\($0.label)剩余 \($0.percentage)，\($0.resetText) 重置" }.joined(
            separator: "，")
        let details = [error, feedback, summary, traffic.error, traffic.proxyStatus, networkHint].compactMap { $0 }.joined(
            separator: "\n")
        if toolTip != details {
            toolTip = details
            setAccessibilityLabel(details)
        }
        redrawDays(previous: oldCeiling == ceiling ? previous : [])
    }
    private func select(_ i: Int) {
        guard days.indices.contains(i), i != selected else { return }
        selectedDate = i == 6 ? nil : days[i].key
        redrawDays()
        columns[i].highlightChange()
    }
    private func redrawDays(previous: [Day] = []) {
        var changed = false
        for (i, day) in days.enumerated() {
            if previous.indices.contains(i), previous[i].key == day.key,
                previous[i].bytes?.received == day.bytes?.received,
                previous[i].bytes?.sent == day.bytes?.sent
            {
                continue
            }
            changed = true
            let button = columns[i]
            button.toolTip = day.description
            button.setAccessibilityLabel((selected == i ? "已选中，" : "") + day.description)
            button.needsDisplay = true
        }
        if changed {
            totalBand.needsDisplay = true
            if previous.isEmpty || previous.compactMap(\.amount).count != days.compactMap(\.amount).count {
                axisBand.needsDisplay = true
                statusBand.needsDisplay = true
            }
        }
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        subviews.forEach { $0.needsDisplay = true }
    }
    private func paint(_ band: Band) {
        if band === quotaBand { drawQuota() }
        if band === totalBand { line(118); drawTraffic() }
        if band === axisBand { drawAxis() }
        if band === statusBand { drawTrafficStatus() }
        if band === networkBand { line(386 + chartGrowth); drawConnection() }
    }
    private func line(_ y: CGFloat) {
        Ink.line(dark).setFill()
        NSRect(x: pad, y: y, width: width, height: Ink.contrast ? 1 : 0.5).fill()
    }
    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: x, y: y, width: w, height: h)
    }

    private func drawQuota() {
        let now = Date()
        var windows = snapshot?.windows.filter({ !$0.expired(at: now) && $0.remaining != nil }) ?? []
        windows.sort { ($0.minutes ?? 0) > ($1.minutes ?? 0) }
        let stale = error != nil || snapshot?.stale(at: now) == true
        if snapshot?.preferred?.expired(at: now) == true { windows.removeAll() }
        let single = windows.count == 1
        let label = windows.first?.label
        let heading = single ? (label == "周" ? "本周剩余" : "\(label ?? "额度")剩余") : "剩余额度"
        Ink.text(heading, box(pad, 8, 116, 24), 15, primary, .semibold)
        let updated = snapshot.map { Self.clock.string(from: $0.fetchedAt) + " 更新" }
        let notice = feedback ?? (stale ? "数据待更新" : updated ?? "正在读取")
        Ink.text(notice, box(pad + 116, 8, width - 116, 24), 12, stale ? Ink.gold(dark) : secondary, .regular, .right, digits: true)
        guard let first = windows.first else {
            Ink.ring(box(pad, 46, 50, 50), percent: nil, color: secondary, dark: dark)
            Ink.text("—", box(pad + 62, 44, 45, 52), 32, secondary, .medium)
            var detail = error ?? (snapshot == nil ? "等待 Codex 返回额度" : "等待新的额度周期")
            if compact, error != nil {
                if detail.contains("登录") {
                    detail = "在 Codex 登录后重新刷新"
                } else if detail.contains("未连通") {
                    detail = "检查网络或代理后再试"
                } else if detail.count > 15 {
                    detail = "稍后将自动重试"
                }
            }
            Ink.text(detail, box(pad + 117, 46, width - 117, 50), 13, secondary, .medium, .right)
            return
        }
        if single {
            let size: CGFloat = compact ? 42 : 54
            drawRing(first, x: pad, y: 71 - size / 2, size: size, stale: stale, tint: blue)
            Ink.text(
                first.percentage, box(pad + size + 12, 41, compact ? 96 : 130, 58),
                compact ? 32 : 40, stale ? Ink.gold(dark) : primary, .semibold, .left, digits: true)
            if width >= 480 {
                let x = pad + width * 0.415
                let each = width * 0.32
                Ink.text("重置时间", box(x, 44, each, 21), 12, secondary)
                Ink.text(first.resetText, box(x, 68, each, 26), 17, primary, .medium, digits: true)
                Ink.text("距离重置", box(x + each, 44, width * 0.26, 21), 12, secondary)
                Ink.text(
                    first.resetsAt == nil ? "—" : first.countdown(at: now), box(x + each, 68, width * 0.26, 26),
                    16, primary, .medium, digits: true)
            } else {
                let x = pad + 156
                Ink.text(
                    first.resetsAt == nil ? "重置时间未知" : first.countdown(at: now) + "后重置",
                    box(x, 45, right - x, 20), 12, secondary, .regular, .right)
                Ink.text(first.resetText, box(x, 66, right - x, 28), 16, primary, .medium, .right, digits: true)
            }
            return
        }
        let stacked = width < 540
        for (i, window) in windows.prefix(2).enumerated() {
            let x = pad + (width / 2 + 9) * CGFloat(i)
            let w = width / 2 - 9
            let number = window.percentage
            let name = window.label == "周" ? "周额度" : "\(window.label)额度"
            let reset = window.resetsAt == nil ? "重置时间未知" : window.resetText + " 重置"
            if stacked {
                drawRing(window, x: x, y: 47, size: 36, stale: stale, tint: i == 0 ? blue : teal)
                Ink.text(name, box(x + 46, 34, w - 46, 20), 12, secondary, .medium)
                Ink.text(number, box(x + 45, 53, w - 45, 31), 26, primary, .semibold, .left, digits: true)
                Ink.text(reset, box(x, 87, w, 19), 12, secondary, .regular, .left, digits: true)
            } else {
                drawRing(window, x: x, y: 46, size: 50, stale: stale, tint: i == 0 ? blue : teal)
                Ink.text(number, box(x + 62, 42, 91, 55), number.count == 4 ? 30 : 34, primary, .semibold, .left, digits: true)
                let detail = x + (number.count == 4 ? 159 : 147)
                Ink.text(name, box(detail, 46, w - (detail - x), 22), 14, primary, .medium)
                Ink.text(reset, box(detail, 70, w - (detail - x), 24), 12, secondary, .regular, .left, digits: true)
            }
        }
    }
    private func drawRing(_ window: QuotaWindow, x: CGFloat, y: CGFloat, size: CGFloat, stale: Bool, tint: NSColor) {
        let amount = Int(floor(window.remaining ?? 0))
        Ink.ring(box(x, y, size, size), percent: amount, color: stale || amount < 15 ? Ink.gold(dark) : tint, dark: dark)
    }

    private func drawTraffic() {
        guard days.count == 7 else { return }
        let partial = !traffic.healthy || !traffic.proxyAvailable
        let incomplete = days.contains { $0.bytes == nil }
        let count = days.compactMap(\.amount).count
        let total = days.compactMap(\.amount).reduce(UInt64(0)) { sum, x in
            x > UInt64.max - sum ? UInt64.max : sum + x
        }
        Ink.text("近 7 天外网流量", box(pad, 130, 134, 24), 15, primary, .semibold)
        let summary = count == 0 ? "" : (incomplete || partial ? "已记录 " : "合计 ") + ByteTotals.format(total)
        Ink.text(summary, box(pad + 136, 130, width - 136, 24), 13, secondary, .medium, .right, digits: true)
        let current = days[selected]
        let labelSpace: CGFloat = compact ? 41 : 49
        Ink.text(current.label, box(pad, 163, labelSpace, 27), compact ? 12 : 14, secondary, .medium, .left, digits: true)
        var end = right
        let fontSize: CGFloat = compact ? 12 : 13
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .medium)
        for i in [1, 0] {
            guard let bytes = current.bytes else { break }
            let v = ByteTotals.format(i == 0 ? bytes.received : bytes.sent)
            let valueWidth = ceil((v as NSString).size(withAttributes: [.font: font]).width) + 2
            let x = end - valueWidth - (compact ? 18 : 48)
            let title = i == 0 ? "下载" : "上传"
            let tint = i == 0 ? blue : teal
            if compact {
                Ink.icon(i == 0 ? "arrow.down" : "arrow.up", box(x, 168, 14, 15), tint, .bold)
            } else {
                tint.setFill()
                NSBezierPath(ovalIn: box(x, 172, 8, 8)).fill()
                Ink.text(title, box(x + 14, 163, 30, 26), 13, secondary)
            }
            Ink.text(v, box(end - valueWidth, 163, valueWidth, 26), fontSize, primary, .medium, .right, digits: true)
            end = x - (compact ? 14 : 24)
        }
        Ink.text(
            current.amount.map(ByteTotals.format) ?? "无记录", box(pad + labelSpace, 158, end - pad - labelSpace, 36),
            compact ? 18 : 24, current.bytes == nil ? secondary : primary, .semibold, .left, digits: true)
    }

    private func drawAxis() {
        let count = days.compactMap(\.amount).count
        if ceiling > 0 {
            let ticks = chartGrowth > 78 ? 4 : 2
            for tick in 0...ticks {
                let y = baseline - CGFloat(tick) * (baseline - top) / CGFloat(ticks)
                Ink.line(dark).setFill()
                box(pad, y, plotWidth, Ink.contrast ? 1 : 0.5).fill()
                let amount = ceiling * Double(tick) / Double(ticks)
                let unit = tick == 0 ? "0" : axisValue(amount)
                Ink.text(
                    unit, box(pad + plotWidth, y - 9, width - plotWidth, 18), compact ? 10 : 11,
                    secondary, .regular, .right, digits: true)
            }
        } else {
            Ink.text(
                count == 0 ? "近 7 天暂无流量记录" : "已记录的流量均为零",
                box(pad, 230 + chartGrowth / 2, plotWidth, 36), 13, secondary, .regular, .center)
        }
    }

    private func drawTrafficStatus() {
        let count = days.compactMap(\.amount).count
        let incomplete = count < 7
        let partial = !traffic.healthy || !traffic.proxyAvailable
        let message: String
        if let error = traffic.error {
            message = "统计不完整 · " + error
        } else if traffic.updatedAt == nil {
            message = "等待流量采样，当前仅显示已有记录"
        } else if !traffic.healthy {
            message = "流量采样已中断，当前统计不完整"
        } else if !traffic.proxyAvailable {
            message = traffic.processCount == 0 ? "Codex 未运行，采样已暂停" : "未接入代理出站统计，流量可能低于实际用量"
        } else if incomplete {
            message = "近 7 天有 \(count) 天记录，横线表示无记录"
        } else {
            message = "仅统计直连外网和可归属的代理出站流量"
        }
        let connectionText = traffic.proxyStatus.components(separatedBy: " · ").first ?? ""
        let showSource = width > 510 && traffic.proxyAvailable && !partial && connectionText.contains("已连接")
        let trailing: CGFloat = showSource ? min(270, width * 0.42) : 0
        if showSource {
            Ink.text(connectionText, box(right - trailing, 349 + chartGrowth, trailing, 25), 12, Ink.green(dark), .medium, .right)
        }
        let indent: CGFloat = partial ? 21 : 0
        if partial { Ink.icon("exclamationmark.triangle", box(pad, 354 + chartGrowth, 15, 15), Ink.gold(dark)) }
        Ink.text(
            message, box(pad + indent, 349 + chartGrowth, width - indent - trailing, 25), 12,
            partial ? Ink.gold(dark) : secondary, partial ? .medium : .regular)
    }
    private func axisValue(_ n: Double) -> String {
        var value = n
        var index = 0
        let units = ["B", "KB", "MB", "GB", "TB", "PB", "EB"]
        while value >= 1000 && index < units.count - 1 {
            value /= 1000
            index += 1
        }
        return String(format: value.rounded() == value ? "%.0f" : "%.1f", value) + (compact ? "" : " ") + units[index]
    }

    private func drawDay(_ i: Int, _ button: UsageControl) {
        guard days.indices.contains(i) else { return }
        let active = i == selected
        let hovered = button.hovered || button.isHighlighted
        let day = days[i]
        let cx = button.bounds.midX
        let base = baseline - button.frame.minY
        let w = min(44, round(button.bounds.width * 0.57))
        let tint = Ink.blue(dark)
        if hovered {
            tint.withAlphaComponent(dark ? 0.13 : 0.06).setFill()
            NSBezierPath(roundedRect: button.bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10).fill()
        }
        if let bytes = day.bytes, bytes.total > 0, ceiling > 0 {
            let height = max(2, (baseline - top) * CGFloat(Double(bytes.total) / ceiling))
            let rect = box(cx - w / 2, base - height, w, height)
            let radius = min(height / 2, min(8, w / 3))
            let shape = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            // A single clip keeps the download/upload boundary exact, even
            // for a day almost entirely made up of one direction.
            let alpha: CGFloat = active || hovered || Ink.contrast ? 1 : (dark ? 0.61 : 0.59)
            let down = height * CGFloat(Double(bytes.received) / Double(bytes.total))
            let up = height - down
            blue.withAlphaComponent(alpha).setFill()
            box(rect.minX, base - down, w, down).fill()
            teal.withAlphaComponent(alpha).setFill()
            box(rect.minX, rect.minY, w, up).fill()
            if NSWorkspace.shared.accessibilityDisplayShouldDifferentiateWithoutColor || Ink.contrast {
                NSGraphicsContext.saveGraphicsState()
                box(rect.minX, rect.minY, w, up).clip()
                let path = NSBezierPath()
                for offset in stride(from: -height, to: w, by: 6) {
                    path.move(to: NSPoint(x: rect.minX + offset, y: base))
                    path.line(to: NSPoint(x: rect.minX + offset + height, y: rect.minY))
                }
                NSColor.white.withAlphaComponent(Ink.contrast ? 0.70 : 0.43).setStroke()
                path.lineWidth = 1.3
                path.stroke()
                NSGraphicsContext.restoreGraphicsState()
            }
            NSGraphicsContext.restoreGraphicsState()
        } else if day.bytes == nil {
            secondary.setFill()
            NSBezierPath(roundedRect: box(cx - 5, base - 5, 10, 2), xRadius: 1, yRadius: 1).fill()
        } else {
            blue.setStroke()
            let zero = NSBezierPath(ovalIn: box(cx - 2.5, base - 7, 5, 5))
            zero.lineWidth = 1.5
            zero.stroke()
        }
        let dateBox = box(0, 119 + chartGrowth, button.bounds.width, 24)
        if active {
            let pill = box(cx - min(28, cx - 1), 120 + chartGrowth, min(56, button.bounds.width - 2), 22)
            tint.withAlphaComponent(dark ? 0.17 : 0.10).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 11, yRadius: 11).fill()
        }
        Ink.text(
            day.label, dateBox, compact ? 10.5 : 12, active ? tint : secondary,
            active ? .semibold : .regular, .center, digits: true)
    }

    private func drawConnection() {
        let tint: NSColor
        switch connection.state {
        case .reachable: tint = Ink.green(dark)
        case .restricted: tint = Ink.gold(dark)
        case .unavailable: tint = Ink.rgb(dark ? 0xFF9993 : 0xB72D29)
        case .unknown: tint = secondary
        }
        let stateColor = connection.checking ? secondary : tint
        stateColor.setFill()
        NSBezierPath(ovalIn: box(pad, 415 + chartGrowth, 8, 8)).fill()
        let w = width - (compact ? 94 : 120)
        Ink.text(connection.label, box(pad + 16, 406 + chartGrowth, w - 16, 25), 15, primary, .semibold)
        if let last = connection.checkedAt, !connection.checking, w >= 206 {
            Ink.text(
                Self.clock.string(from: last), box(pad + 143, 406 + chartGrowth, w - 143, 25), 12, secondary, .regular, .left,
                digits: true)
        }
        let detail: String
        if connection.checking {
            detail = "正在检查 ChatGPT 和 OpenAI API"
        } else if connection.state == .unknown {
            detail = connection.route + " · 等待检测"
        } else if let issue = connection.checks.first(where: { $0.state != .reachable }) {
            detail = (compact ? "" : issue.name + " · ") + issue.detail
        } else {
            detail = connection.route + (compact ? "" : " · 仅检测网络连通性")
        }
        Ink.text(detail, box(pad, 432 + chartGrowth, w, 23), 12.5, secondary)
    }
    private func drawCheck(_ button: UsageControl) {
        let emphasized = button.hovered || button.isHighlighted
        let tint = button.isEnabled ? primary : secondary
        let pill = NSBezierPath(roundedRect: button.bounds, xRadius: 17, yRadius: 17)
        primary.withAlphaComponent(emphasized ? 0.115 : 0.062).setFill()
        pill.fill()
        if Ink.contrast {
            secondary.setStroke()
            pill.lineWidth = 2
            pill.stroke()
        }
        let label = connection.checking ? "检测中" : compact ? "重测" : "重新检测"
        let x = (button.bounds.width - 22 - CGFloat(label.count) * 13) / 2
        Ink.icon(connection.checking ? "ellipsis" : "arrow.clockwise", box(x, 9, 15, 16), tint)
        Ink.text(label, box(x + 21, 0, button.bounds.width - x - 21, button.bounds.height), 13, tint, .medium)
    }
}
