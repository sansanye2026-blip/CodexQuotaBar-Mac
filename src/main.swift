import AppKit
import CoreGraphics

let appID = "local.codex-quota-bar"
let barSize = NSSize(width: 152, height: 152)

func writePNG(_ image: NSImage, to url: URL) throws {
    guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
        let png = rep.representation(using: .png, properties: [:])
    else {
        throw AppServer.Failure(text: "无法生成 PNG")
    }
    try png.write(to: url)
}

final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

struct WindowTracker {
    static func bounds(for pid: pid_t) -> NSRect? {
        // Read the ordered CF dictionaries lazily. Bridging the whole desktop to
        // Swift dictionaries on every tick also copies unrelated window metadata.
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID),
              let primary = NSScreen.screens.first else { return nil }
        for case let window as NSDictionary in windows as NSArray {
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                (window[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1 > 0,
                let dict = window[kCGWindowBounds as String] as? NSDictionary,
                let rect = CGRect(dictionaryRepresentation: dict as CFDictionary),
                rect.width >= 300, rect.height >= 200
            else { continue }
            return NSRect(x: rect.minX, y: primary.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
        }
        return nil
    }
    static func clamp(_ origin: NSPoint, size: NSSize, inside frame: NSRect) -> NSPoint {
        NSPoint(
            x: min(max(origin.x, frame.minX + 8), max(frame.minX + 8, frame.maxX - size.width - 8)),
            y: min(max(origin.y, frame.minY + 8), max(frame.minY + 8, frame.maxY - size.height - 8)))
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let prefs = UserDefaults.standard
    let server = AppServer()
    let trafficMonitor = TrafficMonitor()
    let connectivityMonitor = ConnectivityMonitor()
    let modelCosts = ModelCostsPopover()
    let modelPicker = ModelPickerBridge()
    let bar = QuotaBarView(frame: NSRect(origin: .zero, size: barSize))
    var panel: FloatingPanel!
    var item: NSStatusItem!
    let menu = NSMenu()
    var followTimer: Timer?
    var refreshTimer: Timer?
    var targetBounds: NSRect?
    // A custom follow target controls geometry only. Never use it to resolve an executable.
    private let codexID = "com.openai.codex"
    private var appIDs: [String] { [codexID, "com.openai.chatgpt"] }
    var targetID: String { prefs.string(forKey: "targetID") ?? codexID }
    var overlayEnabled: Bool { prefs.object(forKey: "overlayEnabled") as? Bool ?? true }
    var alwaysShow: Bool { prefs.bool(forKey: "alwaysShow") }
    var theme: String { prefs.string(forKey: "theme") ?? "auto" }
    var lastFocus: String?
    var smokeVisibility: [Bool] = []
    var observers: [NSObjectProtocol] = []
    var sleeping = false

    private var pendingReset: Timer?
    private var lastRequest: TimeInterval = -.infinity
    private func scheduleReset(_ snapshot: QuotaSnapshot?) {
        pendingReset?.invalidate()
        pendingReset = nil
        guard let date = snapshot?.windows.compactMap(\.resetsAt).filter({ $0 > Date() }).min() else { return }
        let timer = Timer(fire: date.addingTimeInterval(1), interval: 0, repeats: false) { [weak self] _ in
            guard let self = self, !self.sleeping else { return }
            self.requestQuota()
        }
        pendingReset = timer
        RunLoop.main.add(timer, forMode: .common)
    }
    private func requestQuota(manual: Bool = false) {
        guard !sleeping else { return }
        lastRequest = ProcessInfo.processInfo.systemUptime
        if manual { bar.quotaFeedback = "正在刷新额度…" }
        server.refresh(manual: manual)
        updateDisplay()
    }
    private func quotaResult(_ result: Result<QuotaSnapshot, Error>) {
        guard !sleeping else { return }
        let manual = bar.quotaFeedback == "正在刷新额度…"
        switch result {
        case .success(let snapshot):
            bar.snapshot = snapshot
            bar.errorText = nil
            bar.quotaFeedback = nil
            scheduleReset(snapshot)
            if manual {
                let message = "已刷新 " + snapshot.fetchedAt.formatted(date: .omitted, time: .standard)
                bar.quotaFeedback = message
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                    guard let self, self.bar.quotaFeedback == message else { return }
                    self.bar.quotaFeedback = nil
                    self.updateDisplay()
                }
            }
        case .failure(let error):
            if (error as? AppServer.Failure)?.clearSnapshot == true {
                bar.snapshot = nil
                scheduleReset(nil)
            }
            let reason = error.localizedDescription
            bar.errorText = reason
            if reason.contains("登录") {
                bar.quotaFeedback = "请检查 Codex 登录"
            } else if reason.contains("未连通") {
                bar.quotaFeedback = "检查网络或代理"
            } else if reason.contains("超时") {
                bar.quotaFeedback = "请求超时，等待重试"
            } else if reason.contains("周期") {
                bar.quotaFeedback = "等待新周期数据"
            } else {
                bar.quotaFeedback = "刷新失败，点 ↻ 重试"
            }
        }
        updateDisplay()
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if prefs.integer(forKey: "cornerLayoutVersion") != 2 {
            prefs.removeObject(forKey: "offsetX")
            prefs.removeObject(forKey: "offsetY")
            prefs.set(2, forKey: "cornerLayoutVersion")
        }
        panel = FloatingPanel(
            contentRect: NSRect(origin: .zero, size: barSize), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: false)
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = GlassHost(bar, radius: 23)
        bar.onDrop = { [weak self] in self?.savePosition() }
        bar.onRefresh = { [weak self] in self?.refreshQuotaNow() }
        bar.onCheckConnection = { [weak self] in self?.connectivityMonitor.check() }
        bar.onToggleCosts = { [weak self] in
            guard let self = self else { return }
            self.modelCosts.toggle(above: self.panel)
        }
        bar.onToggleUsage = { [weak self] in
            guard let self else { return }
            self.modelCosts.toggle(above: self.panel, usage: true)
        }
        modelCosts.tile = bar
        modelCosts.onRefreshUsage = { [weak self] in self?.refreshQuotaNow() }
        modelCosts.onCheck = { [weak self] in self?.connectivityMonitor.check() }
        bar.onDragBegan = { [weak self] in self?.modelCosts.close(animated: false) }
        modelCosts.onChooseModel = { [weak self] entry in
            guard let self = self, !self.modelPicker.busy else { return }
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.codexID else {
                self.modelCosts.selectionNotice = "请先打开 Codex 对话，再选择模型"
                return
            }
            guard ModelPickerBridge.hasPermission else {
                self.modelCosts.showPermission()
                return
            }
            self.modelCosts.close(animated: false)
            self.modelCosts.selectionNotice = "正在切换 \(entry.model)…"
            self.modelPicker.choose(entry.model, targetID: self.codexID) { [weak self] result in
                guard let self = self else { return }
                switch result {
                case .success(let actual):
                    self.modelCosts.selectionNotice = "上次切换：" + actual
                    self.bar.updateTooltip()
                    self.bar.toolTip = (self.bar.toolTip ?? "") + "\n模型已选择：" + actual
                    self.item.button?.toolTip = self.bar.toolTip
                case .failure(let error):
                    self.modelCosts.selectionNotice = "上次未完成：" + error.localizedDescription
                    // A context change cancels further input; do not pull the user
                    // away from the app they just switched to with an alert.
                    guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.codexID else { return }
                    guard self.panel.isVisible else { return }
                    self.modelCosts.show(above: self.panel)
                    if (error as? ModelPickerFailure)?.permission == true { self.modelCosts.showPermission() }
                }
            }
        }
        bar.menu = menu
        menu.delegate = self
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "gauge.with.dots.needle.50percent", accessibilityDescription: "Codex 额度条")
        item.button?.imagePosition = .imageLeading
        item.button?.title = " …"
        item.menu = menu
        applyTheme()
        bar.displayMode = prefs.string(forKey: "displayMode") ?? "combined"
        trafficMonitor.onUpdate = { [weak self] snapshot in
            self?.bar.traffic = snapshot
            self?.updateDisplay()
        }
        trafficMonitor.start()
        connectivityMonitor.onUpdate = { [weak self] value in
            self?.bar.connectivity = value
            self?.updateDisplay()
        }
        connectivityMonitor.onNetworkChange = { [weak self] in self?.requestQuota() }
        connectivityMonitor.start()
        server.binaryPath = { [weak self] in self?.findCodex() }
        server.onResult = { [weak self] result in self?.quotaResult(result) }
        for name in [
            NSWorkspace.didActivateApplicationNotification, NSWorkspace.didWakeNotification,
            NSWorkspace.didUnhideApplicationNotification, NSWorkspace.didHideApplicationNotification,
        ] {
            observers.append(
                NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    if name == NSWorkspace.didWakeNotification {
                        self?.sleeping = false
                        self?.trafficMonitor.suspend(false)
                        self?.connectivityMonitor.suspend(false)
                        self?.follow()
                        self?.requestQuota()
                    } else {
                        self?.follow()
                    }
                })
        }
        observers.append(
            NotificationCenter.default.addObserver(
                forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
            ) { [weak self] _ in self?.follow() })
        observers.append(
            NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
                [weak self] _ in
                guard let self = self else { return }
                self.sleeping = true
                self.scheduleReset(nil)
                self.bar.quotaFeedback = nil
                self.followTimer?.invalidate()
                self.followTimer = nil
                self.connectivityMonitor.suspend(true)
                self.trafficMonitor.suspend(true)
                self.server.stop()
                self.modelCosts.close(animated: false)
                self.panel.orderOut(nil)
            })
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self = self, !self.sleeping else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastRequest > 8 { self.requestQuota() }
            if self.modelCosts.needsLiveRankings { RankingStore.shared.refresh() }
        }
        refreshTimer?.tolerance = 5
        updateDisplay()
        follow()
        if !lastRequest.isFinite { requestQuota() }
        // Optional bounded live smoke test; launched only from the development script.
        if CommandLine.arguments.contains("--smoke-test") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
                guard let self = self else { return }
                let report: [String: Any] = [
                    "connected": self.bar.snapshot != nil,
                    "remaining": self.bar.snapshot?.preferred?.percentage ?? "unknown",
                    "error": self.bar.errorText ?? "",
                    "targetID": self.targetID,
                    "targetWindowAvailable": self.targetBounds != nil,
                    "panelVisible": self.panel.isVisible,
                    "sawVisible": self.smokeVisibility.contains(true),
                    "sawHidden": self.smokeVisibility.contains(false),
                    "panelWithinTargetWindow": self.targetBounds?.contains(self.panel.frame) ?? false,
                    "screenCount": NSScreen.screens.count,
                ]
                if let index = CommandLine.arguments.firstIndex(of: "--smoke-report"), index + 1 < CommandLine.arguments.count,
                    let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
                {
                    try? data.write(to: URL(fileURLWithPath: CommandLine.arguments[index + 1]))
                }
                NSApp.terminate(nil)
            }
        }
    }
    func applicationWillTerminate(_ notification: Notification) {
        modelCosts.close(animated: false)
        followTimer?.invalidate()
        refreshTimer?.invalidate()
        pendingReset?.invalidate()
        server.stop()
        trafficMonitor.stop()
        connectivityMonitor.stop()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    func findCodex() -> String? {
        if let custom = prefs.string(forKey: "codexPath"), FileManager.default.isExecutableFile(atPath: custom) { return custom }
        var candidates: [String] = []
        for id in appIDs {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
                candidates += ["Contents/Resources/codex", "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"].map {
                    app.appendingPathComponent($0).path
                }
            }
        }
        candidates += [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/Applications/Codex.app/Contents/Resources/codex",
            "/Applications/Codex.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
            "/opt/homebrew/bin/codex", "/usr/local/bin/codex",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".npm-global/bin/codex").path,
        ]
        for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            candidates.append(String(directory) + "/codex")
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    func updateDisplay() {
        if let snapshot = bar.snapshot {
            if snapshot.preferred?.expired() == true || !(-5..<300).contains(Date().timeIntervalSince(snapshot.fetchedAt)) {
                bar.snapshot = nil
                if bar.quotaFeedback == nil { bar.quotaFeedback = "等待额度更新" }
            }
        }
        let title: String
        if bar.displayMode == "combined" {
            let quota = bar.snapshot?.preferred?.percentage ?? "—"
            let traffic = bar.traffic.updatedAt == nil ? "—" : ByteTotals.format(bar.traffic.today.total)
            let stale = bar.errorText != nil || bar.snapshot?.stale() == true || !bar.traffic.healthy
            title = " \(quota) · \(traffic)\(stale ? " ·" : "")"
        } else if bar.displayMode == "quota" {
            title = " \(bar.snapshot?.preferred?.percentage ?? "—")\(bar.errorText != nil || bar.snapshot?.stale() == true ? " ·" : "")"
        } else {
            let bytes = bar.displayMode == "total" ? bar.traffic.history.total : bar.traffic.today
            title = " \(bar.traffic.updatedAt == nil ? "—" : ByteTotals.format(bytes.total))\(bar.traffic.healthy ? "" : " ·")"
        }
        if item.button?.title != title { item.button?.title = title }
        bar.updateTooltip()
        if item.button?.toolTip != bar.toolTip { item.button?.toolTip = bar.toolTip }
        if panel.isVisible { bar.invalidateChanges() }
        if modelCosts.isVisible { modelCosts.updateUsage() }
    }
    func follow() {
        let front = NSWorkspace.shared.frontmostApplication
        let focused = front?.bundleIdentifier == targetID
        connectivityMonitor.setActive(focused)
        // Activation notifications restore tracking. Hidden panels need no window polling.
        guard !sleeping, overlayEnabled, alwaysShow || focused else {
            followTimer?.invalidate()
            followTimer = nil
            targetBounds = nil
            lastFocus = front?.bundleIdentifier
            modelCosts.close(animated: false)
            if panel.isVisible { panel.orderOut(nil) }
            if args.contains("--smoke-test"), smokeVisibility.last != false { smokeVisibility.append(false) }
            return
        }
        if followTimer == nil {
            followTimer = Timer.scheduledTimer(withTimeInterval: 0.9, repeats: true) { [weak self] _ in self?.follow() }
            followTimer?.tolerance = 0.2
        }
        let target = focused ? front : NSRunningApplication.runningApplications(withBundleIdentifier: targetID).first
        targetBounds = target.flatMap { WindowTracker.bounds(for: $0.processIdentifier) }
        if focused && (lastFocus != targetID || (!panel.isVisible && targetBounds != nil)) {
            if ProcessInfo.processInfo.systemUptime - lastRequest >= 15 || bar.snapshot?.stale() == true { requestQuota() }
        }
        lastFocus = front?.bundleIdentifier
        guard overlayEnabled, alwaysShow || (focused && targetBounds != nil) else {
            modelCosts.close(animated: false)
            if panel.isVisible { panel.orderOut(nil) }
            if args.contains("--smoke-test"), smokeVisibility.last != false { smokeVisibility.append(false) }
            return
        }
        if !bar.isDragging {
            if let bounds = targetBounds {
                let right = (prefs.object(forKey: "offsetX") as? Double).map { CGFloat($0) } ?? 16
                let bottom = (prefs.object(forKey: "offsetY") as? Double).map { CGFloat($0) } ?? 16
                var origin = WindowTracker.clamp(
                    NSPoint(x: bounds.maxX - barSize.width - right, y: bounds.minY + bottom), size: barSize, inside: bounds)
                if let screen = NSScreen.screens.max(by: {
                    $0.frame.intersection(bounds).width * $0.frame.intersection(bounds).height < $1.frame.intersection(bounds).width
                        * $1.frame.intersection(bounds).height
                }) {
                    origin = WindowTracker.clamp(origin, size: barSize, inside: screen.visibleFrame)
                }
                if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
            } else if !panel.isVisible, let frame = NSScreen.main?.visibleFrame {
                panel.setFrameOrigin(NSPoint(x: frame.maxX - barSize.width - 16, y: frame.minY + 16))
            }
        }
        if !panel.isVisible {
            panel.orderFrontRegardless()
            updateDisplay()
        }
        if modelCosts.isVisible { modelCosts.reposition() }
        if args.contains("--smoke-test"), smokeVisibility.last != true { smokeVisibility.append(true) }
    }
    func savePosition() {
        guard let bounds = targetBounds else { return }
        prefs.set(Double(bounds.maxX - panel.frame.maxX), forKey: "offsetX")
        prefs.set(Double(panel.frame.minY - bounds.minY), forKey: "offsetY")
    }
    func applyTheme() {
        panel.appearance = theme == "dark" ? NSAppearance(named: .darkAqua) : theme == "light" ? NSAppearance(named: .aqua) : nil
        bar.needsDisplay = true
    }
    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()
        func info(_ title: String) {
            let i = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            i.isEnabled = false
            menu.addItem(i)
        }
        let traffic = bar.traffic
        if let snapshot = bar.snapshot {
            for quota in snapshot.windows where !quota.expired() {
                info("\(quota.label)剩余 \(quota.percentage)  ·  \(quota.resetText) 重置")
            }
            let f = DateFormatter()
            f.dateFormat = "HH:mm:ss"
            info("更新于 \(f.string(from: snapshot.fetchedAt))\(snapshot.stale() || bar.errorText != nil ? " · 旧数据" : "")")
        }
        if let error = bar.errorText { info(error) }
        add("立即刷新额度", #selector(refreshQuotaNow))
        if panel.isVisible {
            add("模型排行与成本", #selector(openRankings))
            add("额度与近 7 天流量", #selector(openUsage))
        }
        menu.addItem(.separator())
        func group(_ title: String) -> NSMenu {
            let submenu = NSMenu(title: title)
            let root = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            root.submenu = submenu
            menu.addItem(root)
            return submenu
        }
        let link = group(bar.connectivity.label)
        for check in bar.connectivity.checks { link.addItem(withTitle: check.text, action: nil, keyEquivalent: "") }
        link.addItem(withTitle: bar.connectivity.route, action: nil, keyEquivalent: "")
        link.addItem(withTitle: "立即检测 OpenAI 连接", action: #selector(checkConnection), keyEquivalent: "").target = self
        let net = group("今日外网  " + ByteTotals.format(traffic.today.total))
        net.addItem(
            withTitle: "↓ " + ByteTotals.format(traffic.today.received) + "    ↑ " + ByteTotals.format(traffic.today.sent), action: nil,
            keyEquivalent: "")
        net.addItem(withTitle: "累计外网  " + ByteTotals.format(traffic.history.total.total), action: nil, keyEquivalent: "")
        net.addItem(withTitle: traffic.proxyStatus, action: nil, keyEquivalent: "")
        if let error = traffic.error { net.addItem(withTitle: error, action: nil, keyEquivalent: "") }
        net.addItem(.separator())
        menu.addItem(.separator())
        let modes = NSMenu(title: "显示内容")
        for (key, title) in [("combined", "额度 + 今日流量"), ("today", "今日流量"), ("total", "累计流量"), ("quota", "额度与重置时间")] {
            let i = NSMenuItem(title: title, action: #selector(changeDisplayMode(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = key
            i.state = bar.displayMode == key ? .on : .off
            modes.addItem(i)
        }
        let modeItem = NSMenuItem(title: "方块显示内容", action: nil, keyEquivalent: "")
        modeItem.submenu = modes
        menu.addItem(modeItem)
        let sources = NSMenu(title: "来源")
        for (name, bytes) in traffic.history.groups.sorted(by: { $0.value.total > $1.value.total }).prefix(12) where bytes.total > 0 {
            let i = NSMenuItem(title: name + "  " + ByteTotals.format(bytes.total), action: nil, keyEquivalent: "")
            sources.addItem(i)
        }
        if sources.items.isEmpty { sources.addItem(NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")) }
        let sourcesItem = NSMenuItem(title: "流量来源（累计）", action: nil, keyEquivalent: "")
        sourcesItem.submenu = sources
        net.addItem(sourcesItem)
        let days = NSMenu(title: "最近记录")
        for key in traffic.history.days.keys.sorted().reversed().prefix(7) {
            days.addItem(
                NSMenuItem(title: key + "  " + ByteTotals.format(traffic.history.days[key]!.total), action: nil, keyEquivalent: ""))
        }
        if days.items.isEmpty { days.addItem(NSMenuItem(title: "暂无记录", action: nil, keyEquivalent: "")) }
        let daysItem = NSMenuItem(title: "最近 7 日记录", action: nil, keyEquivalent: "")
        daysItem.submenu = days
        net.addItem(daysItem)
        net.addItem(withTitle: "流量统计说明", action: #selector(trafficInfo), keyEquivalent: "").target = self
        net.addItem(withTitle: "重置流量记录…", action: #selector(resetTraffic), keyEquivalent: "").target = self
        add("打开 Codex", #selector(openCodex))
        add("显示监控方块", #selector(toggleOverlay), checked: overlayEnabled)
        add("切换应用时自动隐藏", #selector(toggleAlways), checked: !alwaysShow)
        add("恢复右下角位置", #selector(resetPosition))
        let appearance = NSMenu(title: "外观")
        for (key, title) in [("auto", "自动 · 跟随系统"), ("light", "浅色"), ("dark", "深色")] {
            let i = NSMenuItem(title: title, action: #selector(changeTheme(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = key
            i.state = theme == key ? .on : .off
            appearance.addItem(i)
        }
        let appearanceItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        appearanceItem.submenu = appearance
        menu.addItem(appearanceItem)
        menu.addItem(.separator())
        let targets = NSMenu(title: "跟随应用")
        var applications = NSWorkspace.shared.runningApplications.filter {
            $0.activationPolicy == .regular && $0.bundleIdentifier != appID && $0.bundleIdentifier != nil
        }
        applications.sort { ($0.localizedName ?? "") < ($1.localizedName ?? "") }
        for app in applications {
            let i = NSMenuItem(title: app.localizedName ?? "应用", action: #selector(changeTarget(_:)), keyEquivalent: "")
            i.target = self
            i.representedObject = app.bundleIdentifier
            i.state = app.bundleIdentifier == targetID ? .on : .off
            targets.addItem(i)
        }
        let targetItem = NSMenuItem(title: "跟随应用", action: nil, keyEquivalent: "")
        targetItem.submenu = targets
        menu.addItem(targetItem)
        add("选择 Codex 程序…", #selector(selectCodex))
        add("关于与使用方法", #selector(about))
        menu.addItem(.separator())
        add("退出额度条", #selector(quit), key: "q")
    }
    func add(_ title: String, _ action: Selector, checked: Bool? = nil, key: String = "") {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        if let checked = checked { i.state = checked ? .on : .off }
        menu.addItem(i)
    }
    @objc func changeDisplayMode(_ sender: NSMenuItem) {
        bar.displayMode = sender.representedObject as? String ?? "combined"
        prefs.set(bar.displayMode, forKey: "displayMode")
        updateDisplay()
    }
    @objc func trafficInfo() {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        showMessage(
            "Codex 外网用量",
            "从 \(f.string(from: bar.traffic.history.beganAt)) 开始统计外网口径。\n\n只加两部分：Codex 公网直连字节 + 二猫云等代理明细中能唯一对应到 Codex 的出站转发字节。所有本机回环、本地代理入口、隧道入口、内网发现均不计入。\n\n\(bar.traffic.proxyStatus)。代理接口不可用时不使用内部流量代替，显示的只是已核算部分。\n\n这是应用有效数据量估算，不是运营商计费：未含完整加密封装与重传开销；短连接、未连接 UDP、归属不明的连接可能漏计。共享应用中的 ChatGPT 流量仍无法单独拆分。\n\nOpenAI 状态使用当前系统代理 / TUN 检测 ChatGPT 服务与 API。检测不发送账号凭据或模型请求，不消耗模型额度。探测属于监控工具自身，不计入 Codex 流量。前台约 30 秒、后台约 3 分钟检查一次，网络或系统代理变化时立即重测，睡眠时暂停。\n\n仅本机保存流量汇总，不保存访问域名、目的地址或内容。"
        )
    }
    @objc func resetTraffic() {
        let alert = NSAlert()
        alert.messageText = "重新开始统计流量？"
        alert.informativeText = "将清空今日、累计、来源和每日记录，从现在重新计数。"
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "重新开始")
        if alert.runModal() == .alertSecondButtonReturn { trafficMonitor.reset() }
    }
    @objc func openUsage() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.modelCosts.show(above: self.panel, usage: true)
        }
    }
    @objc func openRankings() {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.modelCosts.show(above: self.panel)
        }
    }
    @objc func checkConnection() { connectivityMonitor.check() }

    @objc func refreshQuotaNow() {
        requestQuota(manual: true)
    }
    @objc func toggleOverlay() {
        prefs.set(!overlayEnabled, forKey: "overlayEnabled")
        follow()
    }
    @objc func toggleAlways() {
        prefs.set(!alwaysShow, forKey: "alwaysShow")
        follow()
    }
    @objc func resetPosition() {
        prefs.removeObject(forKey: "offsetX")
        prefs.removeObject(forKey: "offsetY")
        follow()
    }
    @objc func changeTheme(_ sender: NSMenuItem) {
        prefs.set(sender.representedObject as? String, forKey: "theme")
        applyTheme()
    }
    @objc func changeTarget(_ sender: NSMenuItem) {
        prefs.set(sender.representedObject as? String, forKey: "targetID")
        resetPosition()
    }
    @objc func openCodex() {
        if let url = appIDs.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    @objc func selectCodex() {
        NSApp.activate(ignoringOtherApps: true)
        let picker = NSOpenPanel()
        picker.title = "选择 Codex 可执行文件"
        picker.message = "选择 Codex 的 codex 程序，或 Codex / ChatGPT 应用。"
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.treatsFilePackagesAsDirectories = false
        if picker.runModal() == .OK, let url = picker.url {
            if url.pathExtension == "app" {
                let paths = ["Contents/Resources/codex", "Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex"]
                if let binary = paths.map({ url.appendingPathComponent($0).path }).first(where: {
                    FileManager.default.isExecutableFile(atPath: $0)
                }) {
                    prefs.set(binary, forKey: "codexPath")
                    if let id = Bundle(url: url)?.bundleIdentifier { prefs.set(id, forKey: "targetID") }
                } else {
                    showMessage("未找到 Codex 程序", "请选择已安装的 Codex 或含有 Codex 的 ChatGPT 应用。")
                    return
                }
            } else if FileManager.default.isExecutableFile(atPath: url.path) {
                prefs.set(url.path, forKey: "codexPath")
            } else {
                showMessage("文件不可执行", "请选择名为 codex 的可执行程序。")
                return
            }
            bar.snapshot = nil
            requestQuota(manual: true)
            follow()
        }
    }
    func showMessage(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }
    @objc func about() {
        NSApp.activate(ignoringOtherApps: true)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        showMessage(
            "Codex 流量与额度 " + version,
            "小方块默认贴在 Codex 窗口右下角，并随窗口移动与缩放。点百分比打开排行榜，点流量查看额度与近 7 天用量，点底部状态重测连接。点星标可收藏档位。点右上角或双击刷新额度，展开后按 ⌘1 到 ⌘4 切页，⌘F 搜索，⌘R 刷新当前数据。拖动调整位置，右键打开设置。\n\n每分钟读取本机 Codex 已登录账号的额度。切换应用自动隐藏，回到 Codex 再显示。\n\n自动外观跟随 macOS；如果 Codex 单独设置了主题，可在菜单里选择浅色或深色。\n\n个人工具，使用 Codex App Server 的只读额度接口。"
        )
    }
    @objc func quit() { NSApp.terminate(nil) }
}

func renderPreview(to path: String, snapshot: QuotaSnapshot?, dark: Bool) throws {
    let view = QuotaBarView(frame: NSRect(origin: .zero, size: barSize))
    view.snapshot = snapshot
    if args.contains("--error-preview") {
        view.errorText = "连接失败"
        view.quotaFeedback = "检查网络或代理"
    }
    view.connectivity = ConnectivitySnapshot(
        checks: [
            ServiceCheck(
                name: "预览示例",
                state: args.contains("--connection-offline")
                    ? .unavailable : args.contains("--connection-restricted") ? .restricted : .reachable, detail: "示例")
        ], checkedAt: Date())
    view.displayMode = args.contains("--combined-preview") ? "combined" : args.contains("--traffic-preview") ? "today" : "quota"
    if view.displayMode != "quota" {
        view.traffic.updatedAt = Date()
        view.traffic.proxyAvailable = true
        view.traffic.proxyStatus = "外观预览示例"
        view.traffic.history.add(ByteTotals(received: 36_200_000, sent: 4_800_000), group: "预览示例")
    }
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let image = NSImage(size: NSSize(width: barSize.width + 40, height: barSize.height + 40))
    image.lockFocus()
    (dark ? NSColor(white: 0.075, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
    NSRect(x: 0, y: 0, width: barSize.width + 40, height: barSize.height + 40).fill()
    let foreground = NSImage(size: barSize, flipped: true) { rect in
        view.appearance?.performAsCurrentDrawingAppearance { view.draw(rect) }
        return true
    }
    foreground.draw(in: NSRect(x: 20, y: 20, width: barSize.width, height: barSize.height))
    image.unlockFocus()
    try writePNG(image, to: URL(fileURLWithPath: path))
}

func renderIcon(to folder: String) throws {
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    for size in [16, 32, 128, 256, 512] {
        for scale in [1, 2] {
            let px = size * scale
            let image = NSImage(size: NSSize(width: px, height: px))
            image.lockFocus()
            let s = CGFloat(px)
            let inset = s * 0.08
            let shape = NSBezierPath(
                roundedRect: NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset), xRadius: s * 0.2, yRadius: s * 0.2
            )
            NSGradient(starting: NSColor(white: 0.22, alpha: 1), ending: NSColor(white: 0.08, alpha: 1))?.draw(in: shape, angle: -90)
            let center = NSPoint(x: s / 2, y: s / 2)
            let radius = s * 0.25
            let track = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            NSColor(white: 0.32, alpha: 1).setStroke()
            track.lineWidth = s * 0.067
            track.stroke()
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius, startAngle: 90, endAngle: -170, clockwise: true)
            NSColor(red: 0.58, green: 0.87, blue: 0.75, alpha: 1).setStroke()
            arc.lineWidth = s * 0.067
            arc.lineCapStyle = .round
            arc.stroke()
            image.unlockFocus()
            try writePNG(
                image, to: URL(fileURLWithPath: folder).appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"))
        }
    }
}

let args = CommandLine.arguments
if args.contains("--self-test") {
    quotaSelfTests()
    trafficSelfTests()
    proxyTrafficSelfTests()
    connectivitySelfTests()
    modelCostSelfTests()
    modelPickerSelfTests()
    let origin = WindowTracker.clamp(
        NSPoint(x: -200, y: 2000), size: barSize, inside: NSRect(x: -1000, y: 100, width: 900, height: 800))
    precondition(origin.x == -260 && origin.y == 740)
    print("PASS: window clamp on a display with negative coordinates")
} else if let index = args.firstIndex(of: "--quota-probe"), index + 1 < args.count {
    let server = AppServer()
    server.binaryPath = { args[index + 1] }
    var received = 0
    var failed = false
    server.onResult = { result in
        switch result {
        case .success(let snapshot):
            received += 1
            print("Quota response \(received): \(snapshot.preferred?.percentage ?? "—") at \(snapshot.fetchedAt)")
            if received == 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { server.refresh(manual: true) }
            }
        case .failure(let error):
            print(error.localizedDescription)
            failed = true
        }
    }
    server.refresh(manual: true)
    let end = Date().addingTimeInterval(35)
    while received < 2 && !failed && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    server.stop()
    exit(received >= 2 && !failed ? 0 : 1)
} else if args.contains("--connection-probe") {
    _ = NSApplication.shared
    let monitor = ConnectivityMonitor()
    if let i = args.firstIndex(of: "--test-proxy-port"), i + 1 < args.count, let port = Int(args[i + 1]) {
        monitor.testProxies = [
            "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": port,
            "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": port,
        ]
    }
    var finished = false
    monitor.onUpdate = { value in
        guard !value.checking else { return }
        let report: [String: Any] = [
            "state": value.state.rawValue, "label": value.label, "route": value.route,
            "checks": value.checks.map {
                ["name": $0.name, "state": $0.state.rawValue, "detail": $0.detail, "ms": $0.milliseconds ?? 0]
            },
        ]
        print(String(data: try! JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]), encoding: .utf8)!)
        finished = true
    }
    monitor.start()
    let end = Date().addingTimeInterval(12)
    while !finished && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
    monitor.stop()
    exit(finished ? 0 : 1)
} else if let index = args.firstIndex(of: "--model-picker-probe"), index + 1 < args.count {
    let application = NSApplication.shared
    application.setActivationPolicy(.prohibited)
    application.finishLaunching()
    let picker = ModelPickerBridge()
    var completed = false
    var successful = false
    picker.choose(args[index + 1], targetID: "com.openai.codex") { result in
        switch result {
        case .success(let actual):
            print("VERIFIED: " + actual)
            successful = true
        case .failure(let error): fputs(error.localizedDescription + "\n", stderr)
        }
        completed = true
    }
    let end = Date().addingTimeInterval(25)
    while !completed && Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.03)) }
    exit(successful ? 0 : 1)
} else if args.contains("--model-access-status") {
    print("modelPickerAccessibility=\(ModelPickerBridge.hasPermission)")
} else if let index = args.firstIndex(of: "--render-cost-preview"), index + 1 < args.count {
    _ = NSApplication.shared
    try renderCostPreview(path: args[index + 1], dark: args.contains("--dark"), full: args.contains("--cost-full-preview"))
} else if args.contains("--cost-interaction-test") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.finishLaunching()
    try costInteractionTest(directory: args.last!)
} else if let index = args.firstIndex(of: "--traffic-probe"), index + 2 < args.count {
    _ = NSApplication.shared
    let duration = min(60, max(5, Double(args[index + 1]) ?? 15))
    let destination = URL(fileURLWithPath: args[index + 2])
    var pids: Set<Int> = []
    if let i = args.firstIndex(of: "--traffic-root"), i + 1 < args.count, let pid = Int(args[i + 1]) { pids.insert(pid) }
    var extraPorts: Set<Int> = []
    if let i = args.firstIndex(of: "--traffic-test-proxy-port"), i + 1 < args.count, let port = Int(args[i + 1]) {
        extraPorts.insert(port)
    }
    let monitor = TrafficMonitor(
        storeURL: destination.appendingPathExtension("history"), rootPIDs: pids, extraProxyPorts: extraPorts,
        includeProxyForTestRoot: args.contains("--traffic-proxy-test"))
    var latest = TrafficSnapshot()
    monitor.onUpdate = { latest = $0 }
    monitor.start()
    let deadline = Date().addingTimeInterval(duration)
    while Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
    latest = monitor.stop()
    let result: [String: Any] = [
        "systemSamples": latest.systemSamples, "systemFailures": latest.systemFailures, "healthy": latest.healthy,
        "received": latest.history.total.received, "sent": latest.history.total.sent, "processCount": latest.processCount,
        "proxyPorts": latest.proxyPorts.sorted(), "proxyAvailable": latest.proxyAvailable, "proxyStatus": latest.proxyStatus,
        "proxyMatches": latest.matchedProxyConnections, "error": latest.error ?? "",
        "groups": latest.history.groups.mapValues { ["received": $0.received, "sent": $0.sent] },
    ]
    try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys]).write(to: destination)
    print(String(data: try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]), encoding: .utf8)!)
} else if let index = args.firstIndex(of: "--render-preview"), index + 2 < args.count {
    _ = NSApplication.shared
    let data = try Data(contentsOf: URL(fileURLWithPath: args[index + 1]))
    let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    let snapshot = QuotaSnapshot.parse(json)
    try renderPreview(to: args[index + 2], snapshot: snapshot, dark: args.contains("--dark"))
} else if let index = args.firstIndex(of: "--render-icon"), index + 1 < args.count {
    _ = NSApplication.shared
    try renderIcon(to: args[index + 1])
} else {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // A second launch should leave the existing menu-bar helper running.
    if NSRunningApplication.runningApplications(withBundleIdentifier: appID).filter({
        $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
    }).isEmpty {
        let delegate = AppDelegate()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
