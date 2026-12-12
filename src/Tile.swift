import AppKit
import QuartzCore

// Save the rendered time state, not just the timestamp: a countdown or a
// validity boundary can change while the account response stays the same.
struct QuotaPresentation: Equatable {
    let snapshot: QuotaSnapshot?
    let stale: Bool
    let countdowns: [String]
    let error, feedback: String?
    let zone: Int
    init(_ value: QuotaSnapshot?, _ error: String?, _ feedback: String?) {
        let now = Date()
        snapshot = value
        stale = value?.stale(at: now) == true
        countdowns = value?.windows.map { $0.countdown(at: now) } ?? []
        self.error = error
        self.feedback = feedback
        zone = TimeZone.autoupdatingCurrent.secondsFromGMT(for: now)
    }
}

/// One view and a short, event-driven highlight. The glass lives in GlassHost.
final class QuotaBarView: NSView {
    var snapshot: QuotaSnapshot?
    var errorText: String?
    var quotaFeedback: String?
    var traffic = TrafficSnapshot()
    var connectivity = ConnectivitySnapshot()
    var displayMode = "combined" {
        didSet {
            guard oldValue != displayMode else { return }
            highlight(nil)
            installActions()
            needsDisplay = true
        }
    }
    var onDrop: (() -> Void)?
    var onRefresh: (() -> Void)?
    var onCheckConnection: (() -> Void)?
    var onToggleCosts: (() -> Void)?
    var onToggleUsage: (() -> Void)?
    var onDragBegan: (() -> Void)?
    var costsExpanded = false { didSet { if oldValue != costsExpanded { needsDisplay = true } } }
    var usageExpanded = false { didSet { if oldValue != usageExpanded { needsDisplay = true } } }
    private var didDrag = false
    private var dragPoint: NSPoint?
    private var dragOrigin: NSPoint?
    private var pressed: Target?
    private var hovered: Target?
    private var tracking: NSTrackingArea?
    private var tint: Tint?
    private enum Target { case ranking, refresh, usage, connection }
    private var combined: Bool { displayMode == "combined" }
    private var onlyTraffic: Bool { !combined && displayMode != "quota" }
    static let refreshRect = NSRect(x: 118, y: 3, width: 30, height: 29)
    private static let usageFrame = NSRect(x: 7, y: 89, width: 138, height: 41)
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    var isDark: Bool { Ink.dark(self) }
    var textColor: NSColor { Ink.main(isDark) }
    var muted: NSColor { Ink.sub(isDark) }
    var accent: NSColor {
        if errorText != nil || snapshot?.stale() == true || (snapshot?.preferred?.remaining ?? 100) < 15 {
            return Ink.gold(isDark)
        }
        return Ink.blue(isDark)
    }
    var isDragging: Bool { didDrag }
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "HH:mm"
        return f
    }()
    private static let seconds: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private static let shortStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.timeZone = .autoupdatingCurrent
        f.dateFormat = "MM/dd HH:mm"
        return f
    }()

    // Compare what the tile actually prints. The monitor keeps every byte even
    // when an increment is smaller than the last displayed decimal place.
    private struct TrafficInk: Equatable {
        let ready, healthy, proxy: Bool
        let received, sent, total: String
        init(_ sample: TrafficSnapshot, overall: Bool) {
            ready = sample.updatedAt != nil
            healthy = sample.healthy
            proxy = sample.proxyAvailable
            let value = overall ? sample.history.total : sample.today
            received = ByteTotals.format(value.received)
            sent = ByteTotals.format(value.sent)
            total = ByteTotals.format(value.total)
        }
    }
    private var lastMode: String?
    private var lastQuota: QuotaPresentation?
    private var lastTraffic: TrafficInk?
    private var lastConnection: String?
    private static let quotaArea = NSRect(x: 0, y: 0, width: 152, height: 87)
    private static let trafficArea = NSRect(x: 0, y: 87, width: 152, height: 44)
    private static let connectionArea = NSRect(x: 0, y: 131, width: 152, height: 21)

    func invalidateChanges() {
        let quota = onlyTraffic ? nil : QuotaPresentation(snapshot, errorText, quotaFeedback)
        let bytes = displayMode == "quota" ? nil : TrafficInk(traffic, overall: displayMode == "total")
        let label = combined ? connectivity.label : nil
        if lastMode != displayMode {
            needsDisplay = true
        } else {
            if quota != lastQuota { setNeedsDisplay(combined ? Self.quotaArea : bounds) }
            if bytes != lastTraffic { setNeedsDisplay(combined ? Self.trafficArea : bounds) }
            if label != lastConnection { setNeedsDisplay(Self.connectionArea) }
        }
        lastMode = displayMode
        lastQuota = quota
        lastTraffic = bytes
        lastConnection = label
    }
    override func draw(_ dirtyRect: NSRect) {
        let dark = isDark
        Ink.surface(bounds, dark: dark, radius: 23, tile: true)
        if onlyTraffic {
            drawTrafficOnly(dark)
            return
        }
        if !combined || dirtyRect.intersects(Self.quotaArea) { drawQuota(dark) }
        if combined && dirtyRect.intersects(Self.trafficArea) { drawTraffic(dark) }
        if combined && dirtyRect.intersects(Self.connectionArea) { drawConnection(dark) }
    }

    // Use the same >_ geometry as AppIcon.svg, keeping the two strokes crisp
    // even when the quota has reached zero and the outer ring is just a track.
    private func drawMark(_ rect: NSRect, _ color: NSColor) {
        let s = rect.width / 620
        func point(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: rect.midX + x * s, y: rect.midY + y * s) }
        let p = NSBezierPath()
        p.move(to: point(-119, -94))
        p.line(to: point(-25, -1))
        p.line(to: point(-119, 92))
        p.move(to: point(42, 91))
        p.line(to: point(138, 91))
        p.lineJoinStyle = .round
        p.lineCapStyle = .round
        p.lineWidth = 51 * s
        color.setStroke()
        p.stroke()
    }
    // Smaller, baseline-aligned suffixes keep the value dominant at 100% and
    // leave space for both the quota ring and the disclosure affordance.
    private func metric(_ value: String, unit: String, in box: NSRect, size: CGFloat, color: NSColor, centered: Bool = false) {
        func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
            let base = NSFont.systemFont(ofSize: size, weight: weight)
            guard let rounded = base.fontDescriptor.withDesign(.rounded) else { return base }
            return NSFont(descriptor: rounded, size: size) ?? base
        }
        func label(_ size: CGFloat) -> NSAttributedString {
            let text = NSMutableAttributedString(
                string: value,
                attributes: [
                    .font: font(size, .semibold), .foregroundColor: color,
                ])
            if !unit.isEmpty {
                text.append(
                    NSAttributedString(
                        string: unit,
                        attributes: [
                            .font: font(size * (unit == "%" ? 0.68 : 0.53), .medium),
                            .foregroundColor: color,
                        ]))
            }
            return text
        }
        var text = label(size)
        if text.size().width > box.width { text = label(floor(size * box.width / text.size().width)) }
        let extent = text.size()
        text.draw(
            at: NSPoint(
                x: centered ? floor(box.midX - extent.width / 2) : box.minX,
                y: floor(box.midY - extent.height / 2)))
    }
    private func drawQuota(_ dark: Bool) {
        let main = Ink.main(dark)
        let sub = Ink.sub(dark)
        let blue = Ink.blue(dark)
        let warning = Ink.gold(dark)
        let quota = snapshot?.preferred
        let expired = quota?.expired() == true
        let stale = errorText != nil || snapshot?.stale() == true
        let refreshing = quotaFeedback == "正在刷新额度…"
        let title = quota.map { $0.label == "周" ? "本周剩余" : $0.label + "剩余" } ?? "Codex 额度"
        let time = snapshot.map { Self.clock.string(from: $0.fetchedAt) } ?? ""
        let status = stale ? (quota == nil || expired ? "待更新" : "旧数据") : time
        Ink.text(title, NSRect(x: 14, y: 8, width: 65, height: 19), 11.6, main, .semibold)
        Ink.text(status, NSRect(x: 79, y: 8, width: 38, height: 19), 10.6, stale ? warning : sub, .medium, .right, digits: true)
        let refreshColor = hovered == .refresh || refreshing ? blue : stale ? warning : sub
        Ink.icon(refreshing ? "ellipsis" : "arrow.clockwise", NSRect(x: 125, y: 10.5, width: 14, height: 14), refreshColor, .semibold)

        let color = accent
        let percent = expired ? nil : quota?.remaining.map { Int(floor($0)) }
        let ring = combined ? NSRect(x: 14, y: 31, width: 32, height: 32) : NSRect(x: 13, y: 40, width: 39, height: 39)
        Ink.ring(ring, percent: percent, color: color, dark: dark)
        drawMark(ring, color)
        let number = combined ? NSRect(x: 53, y: 26, width: 70, height: 41) : NSRect(x: 58, y: 36, width: 68, height: 46)
        metric(
            percent.map(String.init) ?? "—", unit: percent == nil ? "" : "%", in: number, size: combined ? 35 : 39,
            color: percent == nil ? sub : stale ? warning : main)
        let button = NSRect(x: 126, y: ring.midY - 6, width: 12, height: 12)
        let expanded = costsExpanded && !usageExpanded
        Ink.icon(expanded ? "chevron.down" : "chevron.up", button, hovered == .ranking || expanded ? blue : sub, .semibold)

        let hint: String
        let icon: String
        if let feedback = quotaFeedback {
            let refreshed = feedback.hasPrefix("已刷新")
            if refreshed, let snapshot { hint = "已刷新 " + Self.seconds.string(from: snapshot.fetchedAt) } else { hint = feedback }
            icon = refreshed ? "checkmark" : refreshing ? "arrow.clockwise" : "exclamationmark.circle"
        } else if stale {
            hint = expired ? "等待新周期数据" : "等待额度更新"
            icon = "exclamationmark.circle"
        } else if let quota {
            hint = quota.resetsAt == nil ? "重置时间未知" : quota.countdown() + "后重置"
            icon = "clock"
        } else {
            hint = "正在读取额度…"
            icon = "hourglass"
        }
        let hintColor = refreshing ? blue : stale ? warning : sub
        if combined {
            Ink.icon(icon, NSRect(x: 14, y: 69, width: 12, height: 12), hintColor)
            Ink.text(hint, NSRect(x: 30, y: 65.5, width: 110, height: 19), 11.25, hintColor, .medium, .left, digits: true)
        } else {
            Ink.line(dark).setFill()
            NSRect(x: 14, y: 91, width: 124, height: 0.5).fill()
            Ink.text(hint, NSRect(x: 8, y: 98, width: 136, height: 21), 12.25, stale ? warning : main, .medium, .center, digits: true)
            let stamp = expired ? "等待新周期" : (quota?.resetText ?? "—")
            Ink.text(stamp, NSRect(x: 8, y: 119, width: 136, height: 20), 11.5, sub, .regular, .center, digits: true)
        }
    }
    private func drawTraffic(_ dark: Bool) {
        let blue = Ink.blue(dark)
        let main = Ink.main(dark)
        let sub = Ink.sub(dark)
        let ready = traffic.updatedAt != nil
        let healthy = traffic.healthy
        let today = traffic.today
        let active = usageExpanded || hovered == .usage
        let well = NSBezierPath(roundedRect: Self.usageFrame, xRadius: 12, yRadius: 12)
        blue.withAlphaComponent(usageExpanded ? 0.145 : dark ? 0.095 : 0.058).setFill()
        well.fill()
        if Ink.contrast {
            Ink.line(dark).setStroke()
            well.lineWidth = 1
            well.stroke()
        }
        let title = !ready ? "流量统计" : !healthy ? "待更新" : traffic.proxyAvailable ? "今日外网" : "部分流量"
        let labelColor = ready && (!healthy || !traffic.proxyAvailable) ? Ink.gold(dark) : active ? blue : sub
        Ink.text(title, NSRect(x: 15, y: 90, width: 46, height: 20), 10.7, labelColor, .medium)
        if active {
            Ink.icon(usageExpanded ? "chevron.down" : "chevron.up", NSRect(x: 60, y: 96.5, width: 8, height: 8), blue, .bold)
        }
        let total = ready ? ByteTotals.format(today.total) : "—"
        Ink.text(
            total, NSRect(x: 68, y: 89.5, width: 69, height: 21), total.count > 7 ? 12.3 : 14, main, .semibold, .right, digits: true)
        let download = ready ? ByteTotals.format(today.received) : "—"
        let upload = ready ? ByteTotals.format(today.sent) : "—"
        let size: CGFloat = max(download.count, upload.count) > 7 ? 9.4 : 10.4
        Ink.icon("arrow.down", NSRect(x: 14, y: 113.5, width: 10, height: 11), blue, .bold)
        Ink.text(download, NSRect(x: 25, y: 110, width: 50, height: 18), size, sub, .medium, .left, digits: true)
        let w = ceil(
            (upload as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)]).width)
        Ink.icon("arrow.up", NSRect(x: 126 - min(49, w), y: 113.5, width: 10, height: 11), blue, .bold)
        Ink.text(upload, NSRect(x: 87, y: 110, width: 50, height: 18), size, sub, .medium, .right, digits: true)
    }
    private func drawConnection(_ dark: Bool) {
        let color: NSColor
        switch connectivity.checking ? .unknown : connectivity.state {
        case .reachable: color = Ink.green(dark)
        case .restricted: color = Ink.gold(dark)
        case .unavailable: color = Ink.rgb(dark ? 0xFF948D : 0xB22C24)
        case .unknown: color = Ink.sub(dark)
        }
        let indicator = NSRect(x: 16, y: 136.5, width: 5.5, height: 5.5)
        color.withAlphaComponent(0.12).setFill()
        NSBezierPath(ovalIn: indicator.insetBy(dx: -2, dy: -2)).fill()
        color.setFill()
        NSBezierPath(ovalIn: indicator).fill()
        Ink.text(connectivity.label, NSRect(x: 27, y: 130, width: 94, height: 19), 10.65, color, .medium)
        Ink.icon(
            hovered == .connection ? "arrow.clockwise" : "waveform.path.ecg",
            NSRect(x: 121, y: 133.5, width: 15, height: 12), color, .semibold)
    }
    private func drawTrafficOnly(_ dark: Bool) {
        let overall = displayMode == "total"
        let data = overall ? traffic.history.total : traffic.today
        let ready = traffic.updatedAt != nil
        let healthy = traffic.healthy
        let main = Ink.main(dark)
        let sub = Ink.sub(dark)
        let blue = Ink.blue(dark)
        Ink.text(overall ? "Codex 累计外网" : "Codex 今日外网", NSRect(x: 14, y: 10, width: 106, height: 19), 11.75, main, .semibold)
        Ink.icon(usageExpanded ? "chevron.down" : "chevron.up", NSRect(x: 125, y: 13, width: 12, height: 12), blue, .semibold)
        let parts = ByteTotals.format(data.total).split(separator: " ")
        metric(
            ready ? String(parts.first ?? "—") : "—", unit: ready && parts.count > 1 ? " " + String(parts[1]) : "",
            in: NSRect(x: 12, y: 30, width: 128, height: 41), size: 33, color: main, centered: true)
        let status = !ready ? "正在统计" : !healthy ? "流量待更新" : traffic.proxyAvailable ? "直连及代理转发" : "仅含已核算流量"
        Ink.text(
            status, NSRect(x: 10, y: 69, width: 132, height: 16), 10.8, healthy && traffic.proxyAvailable ? sub : Ink.gold(dark),
            .medium, .center)
        Ink.line(dark).setFill()
        NSRect(x: 14, y: 91, width: 124, height: 0.5).fill()
        for (download, y, value) in [(true, CGFloat(98), data.received), (false, CGFloat(120), data.sent)] {
            Ink.icon(download ? "arrow.down" : "arrow.up", NSRect(x: 14, y: y + 3, width: 12, height: 13), blue, .semibold)
            Ink.text(download ? "下载" : "上传", NSRect(x: 29, y: y, width: 29, height: 19), 11.5, sub, .medium)
            Ink.text(
                ready ? ByteTotals.format(value) : "—", NSRect(x: 58, y: y, width: 80, height: 19), 12.2, main, .medium, .right,
                digits: true)
        }
    }

    // Separate hit targets preserve direct, one-click controls in the compact layout.
    private func target(at p: NSPoint) -> Target? {
        guard bounds.contains(p) else { return nil }
        if onlyTraffic { return .usage }
        if Self.refreshRect.contains(p) { return .refresh }
        if combined && p.y >= 131 { return .connection }
        if combined && p.y >= Self.usageFrame.minY { return .usage }
        return .ranking
    }
    private func invoke(_ target: Target) {
        switch target {
        case .ranking: onToggleCosts?()
        case .refresh: onRefresh?()
        case .usage: onToggleUsage?()
        case .connection: onCheckConnection?()
        }
    }
    private final class Tint: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
    private func highlight(_ target: Target?, down: Bool = false) {
        guard hovered != target || down || pressed != nil else { return }
        hovered = target
        needsDisplay = true
        guard window?.isVisible == true else {
            tint?.alphaValue = 0
            return
        }
        let overlay: Tint
        if let tint {
            overlay = tint
        } else {
            overlay = Tint(frame: .zero)
            overlay.wantsLayer = true
            overlay.setAccessibilityElement(false)
            overlay.layer?.cornerCurve = .continuous
            overlay.alphaValue = 0
            addSubview(overlay)
            tint = overlay
        }
        let start = overlay.layer?.presentation()?.opacity ?? Float(overlay.alphaValue)
        var from = start
        if let target {
            let frame: NSRect
            switch target {
            case .ranking: frame = combined ? NSRect(x: 5, y: 5, width: 142, height: 81) : bounds.insetBy(dx: 5, dy: 5)
            case .usage: frame = combined ? Self.usageFrame : bounds.insetBy(dx: 5, dy: 5)
            case .refresh: frame = NSRect(x: 120, y: 6, width: 24, height: 24)
            case .connection: frame = NSRect(x: 10, y: 131, width: 132, height: 17)
            }
            if frame != overlay.frame { from = 0 }
            overlay.frame = frame
            overlay.layer?.cornerRadius = min(frame.height / 2, frame.height <= 41 ? 12 : 19)
            overlay.layer?.backgroundColor = Ink.blue(isDark).withAlphaComponent(isDark ? 0.115 : 0.085).cgColor
        }
        overlay.alphaValue = target == nil ? 0 : down ? 1 : 0.65
        overlay.layer?.removeAnimation(forKey: "tile.hover")
        guard Ink.motion else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = overlay.alphaValue
        fade.duration = down ? 0.07 : 0.14
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        overlay.layer?.add(fade, forKey: "tile.hover")
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }
    override func mouseMoved(with event: NSEvent) {
        if !didDrag { highlight(target(at: convert(event.locationInWindow, from: nil))) }
    }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { highlight(nil) }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onRefresh?()
            return
        }
        didDrag = false
        pressed = target(at: convert(event.locationInWindow, from: nil))
        highlight(pressed, down: true)
        dragPoint = NSEvent.mouseLocation
        dragOrigin = window?.frame.origin
    }
    override func mouseDragged(with event: NSEvent) {
        guard let point = dragPoint, let origin = dragOrigin else { return }
        let mouse = NSEvent.mouseLocation
        guard hypot(mouse.x - point.x, mouse.y - point.y) >= 4 || didDrag else { return }
        if !didDrag {
            didDrag = true
            highlight(nil)
            onDragBegan?()
            NSCursor.closedHand.push()
        }
        window?.setFrameOrigin(NSPoint(x: origin.x + mouse.x - point.x, y: origin.y + mouse.y - point.y))
    }
    override func mouseUp(with event: NSEvent) {
        guard dragPoint != nil else { return }
        let dragged = didDrag
        if dragged { NSCursor.pop() }
        dragPoint = nil
        dragOrigin = nil
        didDrag = false
        let end = target(at: convert(event.locationInWindow, from: nil))
        highlight(end)
        let start = pressed
        pressed = nil
        if dragged { onDrop?() } else if let end, end == start { invoke(end) }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        installActions()
    }
    private func installActions() {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        var actions = [NSAccessibilityCustomAction]()
        func add(_ name: String, _ target: Target) {
            actions.append(
                NSAccessibilityCustomAction(name: name) { [weak self] in
                    guard let self else { return false }
                    self.invoke(target)
                    return true
                })
        }
        if !onlyTraffic {
            add("模型排行榜", .ranking)
            add("刷新额度", .refresh)
        }
        if displayMode != "quota" { add("用量明细", .usage) }
        if combined { add("重新检测 OpenAI", .connection) }
        setAccessibilityCustomActions(actions)
    }
    override func accessibilityPerformPress() -> Bool {
        invoke(onlyTraffic ? .usage : .ranking)
        return true
    }
    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu else { return false }
        return menu.popUp(positioning: nil, at: .zero, in: self)
    }
    func updateTooltip() {
        var rows = [String]()
        if !onlyTraffic {
            if let quotaFeedback { rows.append(quotaFeedback) }
            if let snapshot, let quota = snapshot.preferred, !quota.expired() {
                rows.append("\(quota.label)剩余 \(quota.percentage) · \(quota.resetText) 重置")
                rows.append(
                    "额度更新于 " + Self.shortStamp.string(from: snapshot.fetchedAt) + (snapshot.stale() || errorText != nil ? " · 旧数据" : "")
                )
            } else if errorText == nil && quotaFeedback == nil {
                rows.append("正在读取 Codex 额度")
            }
            if let errorText { rows.append(errorText) }
        }
        if displayMode != "quota" {
            let today = traffic.today
            if traffic.updatedAt != nil {
                rows.append(
                    "今日外网 \(ByteTotals.format(today.total)) · 下载 \(ByteTotals.format(today.received)) · 上传 \(ByteTotals.format(today.sent))"
                )
                rows.append(
                    "累计 \(ByteTotals.format(traffic.history.total.total)) · 自 \(Self.shortStamp.string(from:traffic.history.beganAt))")
            }
            if let error = traffic.error { rows.append(error) }
            rows.append(traffic.proxyStatus)
            if !traffic.proxyAvailable { rows.append("只显示已核算部分，未计入代理入口流量") }
        }
        if combined {
            let stamp = connectivity.checkedAt.map { " · " + Self.seconds.string(from: $0) } ?? ""
            rows.append(connectivity.label + stamp + " · " + connectivity.route)
            if connectivity.state != .reachable { rows += connectivity.checks.map(\.text) }
            rows.append("只检测服务连通性，点底部状态重新检测。")
        }
        let shortcut = onlyTraffic ? "点击查看用量" : combined ? "点击额度看排行，点击流量看用量" : "点击额度看排行"
        let summary = rows.joined(separator: "\n")
        let help = shortcut + "。拖动调整位置，双击刷新额度，右键打开菜单。"
        let tip = summary + "\n" + help
        if tip != toolTip {
            toolTip = tip
            setAccessibilityLabel(summary)
            setAccessibilityHelp(help)
        }
    }
}
