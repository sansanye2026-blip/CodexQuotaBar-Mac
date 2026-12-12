import AppKit
import ApplicationServices

// On-demand automation of the app's own model picker. No configuration writes,
// message submission, server turns, or idle accessibility polling.
struct ModelPickerFailure: LocalizedError {
    let text: String
    var permission = false
    var errorDescription: String? { text }
}

enum ModelPickerLabels {
    // The leaderboard is a benchmark snapshot. Codex can already have a newer
    // version selected, so parsing the current picker cannot depend on that snapshot.
    static func normalized(_ value: String) -> String {
        value.replacingOccurrences(of: "–", with: "-").replacingOccurrences(of: "‑", with: "-")
            .replacingOccurrences(of: "‐", with: "-").replacingOccurrences(of: "−", with: "-")
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: " ").lowercased()
    }
    private static let identity = try! NSRegularExpression(
        pattern: #"^gpt[- ]?([0-9]{1,2}(?:\.[0-9]{1,2})?)[- ](astra|sol|terra|luna)$"#)
    private static let efforts: Set<String> = [
        "low", "medium", "high", "xhigh", "extra high", "max", "ultra", "persistent", "none",
        "轻度", "低", "中", "中等", "高", "极高", "最高", "最大", "超高", "持久", "持续", "无推理"
    ]
    static func canonicalName(_ name: String) -> String? {
        guard name.utf8.count < 96 else { return nil }
        let text = normalized(name) as NSString
        guard let match = identity.firstMatch(in: text as String, range: NSRange(location: 0, length: text.length)) else { return nil }
        return "GPT-" + text.substring(with: match.range(at: 1)) + " " + text.substring(with: match.range(at: 2)).capitalized
    }
    static func selectedModel(in label: String) -> String? {
        guard label.utf8.count < 160 else { return nil }
        if let exact = canonicalName(label) { return exact }
        let text = normalized(label)
        guard let space = text.lastIndex(of: " ") else { return nil }
        let effort = text.hasSuffix(" extra high") ? "extra high" : String(text[text.index(after: space)...])
        guard efforts.contains(effort) else { return nil }
        return canonicalName(String(text.dropLast(effort.count + 1)))
    }
    static func matches(_ label: String, model: String) -> Bool {
        guard let wanted = canonicalName(model) else { return false }
        return selectedModel(in: label) == wanted
    }

    // Decode just the fields needed to distinguish visible and hidden models.
    // The desktop cache, when present, wins over a possibly different CLI account.
    private struct Directory: Decodable {
        struct Entry: Decodable { let slug: String?; let display_name: String?; let visibility: String? }
        let models: [Entry]
        let fetched_at: String
    }
    static func availableModels() -> Set<String>? {
        let fm = FileManager.default
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].flatMap { $0.hasPrefix("/") ? URL(fileURLWithPath: $0) : nil }
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let desktop = home.appendingPathComponent("models_cache.codex_work_desktop.json")
        let file = fm.fileExists(atPath: desktop.path) ? desktop : home.appendingPathComponent("models_cache.json")
        guard let info = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
              info.isRegularFile == true, let size = info.fileSize, (1...8_388_608).contains(size),
              let data = try? Data(contentsOf: file) else { return nil }
        return visibleModels(in: data, at: Date())
    }
    static var models: Set<String> { availableModels() ?? [] }
    fileprivate static func visibleModels(in data: Data, at now: Date) -> Set<String>? {
        guard let directory = try? JSONDecoder().decode(Directory.self, from: data) else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let fetched = formatter.date(from: directory.fetched_at) ?? ISO8601DateFormatter().date(from: directory.fetched_at),
              (-300...3600).contains(now.timeIntervalSince(fetched)) else { return nil }
        var names = Set<String>(), recognized = false
        for model in directory.models {
            let slug = model.slug.flatMap(canonicalName)
            let display = model.display_name.flatMap(canonicalName)
            guard let name = slug ?? display, slug == nil || display == nil || slug == display,
                  model.visibility == "list" || model.visibility == "hide" else { continue }
            recognized = true
            if model.visibility == "list" { names.insert(name) }
        }
        return recognized ? names : nil
    }
}

private final class NativeModelPickerSession {
    private let app: NSRunningApplication
    private let root: AXUIElement
    private let window: AXUIElement
    private let windowTitle: String
    private let deadline = Date().addingTimeInterval(20)
    private let chooseTitles: Set<String> = ["选择模型", "Choose model", "Select model"]
    private var openedMenu = false
    private var readOnlyVerification = false

    init(app: NSRunningApplication) throws {
        self.app = app
        root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        guard let focused = Self.element(root, kAXFocusedWindowAttribute),
              Self.string(focused, kAXRoleAttribute) == kAXWindowRole,
              Self.attribute(focused, kAXMinimizedAttribute) as? Bool != true else {
            throw ModelPickerFailure(text: "没有找到 Codex 当前窗口，请先打开要切换的对话。")
        }
        window = focused; windowTitle = Self.string(focused, kAXTitleAttribute)
    }
    private static func attribute(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, name as CFString, &value) == .success ? value : nil
    }
    private static func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let value = attribute(e, name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
    private static func string(_ e: AXUIElement, _ name: String) -> String { attribute(e, name) as? String ?? "" }
    private func checkContext(requireFront: Bool? = nil) throws {
        guard Date() < deadline else { throw ModelPickerFailure(text: "模型菜单响应超时，已停止操作。") }
        guard !app.isTerminated else { throw ModelPickerFailure(text: "Codex 已退出，已停止操作。") }
        if requireFront ?? !readOnlyVerification {
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else {
                throw ModelPickerFailure(text: "Codex 已离开前台，已停止操作。请切回目标对话后重试。")
            }
        }
        guard let focused = Self.element(root, kAXFocusedWindowAttribute), CFEqual(focused, window) else {
            throw ModelPickerFailure(text: "目标窗口焦点已变化，已停止操作。")
        }
        guard Self.string(window, kAXTitleAttribute) == windowTitle else {
            throw ModelPickerFailure(text: "当前对话已变化，已停止操作。")
        }
    }
    private func controls() throws -> [(AXUIElement, String, String)] {
        try checkContext()
        var result = [(AXUIElement, String, String)](), count = 0
        func visit(_ e: AXUIElement, _ depth: Int) throws {
            count += 1
            guard depth < 65, count < 16000 else {
                throw ModelPickerFailure(text: "窗口内容过多，无法确认唯一的模型选择器。")
            }
            if count % 120 == 0 { try checkContext() }
            let role = Self.string(e, kAXRoleAttribute)
            if role == kAXMenuBarRole || role == kAXStaticTextRole || role == kAXTextAreaRole || role == kAXTextFieldRole { return }
            if role == kAXSheetRole || Self.string(e, kAXSubroleAttribute) == kAXDialogSubrole {
                throw ModelPickerFailure(text: "请先处理 Codex 当前弹窗，再选择模型。")
            }
            if role == kAXPopUpButtonRole || role == kAXMenuItemRole {
                result.append((e, role, Self.string(e, kAXTitleAttribute)))
            }
            if let children = Self.attribute(e, kAXChildrenAttribute) as? [AXUIElement] {
                for child in children { try visit(child, depth + 1) }
            }
        }
        try visit(window, 0)
        return result
    }
    private func picker(requireClosedMenu: Bool = false) throws -> AXUIElement? {
        let elements = try controls()
        if requireClosedMenu, elements.contains(where: { $0.1 == kAXMenuItemRole }) {
            throw ModelPickerFailure(text: "请先关闭 Codex 已打开的菜单，再选择模型。")
        }
        let candidates = elements.filter { $0.1 == kAXPopUpButtonRole && ModelPickerLabels.selectedModel(in: $0.2) != nil }
        guard candidates.count <= 1 else { throw ModelPickerFailure(text: "当前窗口有多个模型选择器，无法确定目标。请关闭其他选择器后重试。") }
        return candidates.first?.0
    }
    private func menu() throws -> [(AXUIElement, String)] {
        try controls().filter { $0.1 == kAXMenuItemRole }.map { ($0.0, $0.2) }
    }
    private func wait<T>(_ seconds: Double = 1.6, for read: () throws -> T?) throws -> T? {
        let end = min(deadline, Date().addingTimeInterval(seconds))
        repeat {
            try checkContext()
            if let value = try read() { return value }
            Thread.sleep(forTimeInterval: 0.10)
        } while Date() < end
        return nil
    }
    private func click(_ e: AXUIElement, expectedTitle: String, expectedRole: String) throws {
        try checkContext()
        let role = Self.string(e, kAXRoleAttribute), title = Self.string(e, kAXTitleAttribute)
        let permitted = role == kAXPopUpButtonRole && ModelPickerLabels.selectedModel(in: title) != nil || role == kAXMenuItemRole && (chooseTitles.contains(title) || ModelPickerLabels.canonicalName(title) != nil)
        guard permitted, role == expectedRole, title == expectedTitle else {
            throw ModelPickerFailure(text: "模型菜单已变化，已停止操作。")
        }
        guard Self.attribute(e, kAXEnabledAttribute) as? Bool != false,
              AXUIElementSetAttributeValue(e, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw ModelPickerFailure(text: "Codex 暂时不允许选择「\(title)」，请稍后重试。")
        }
        let focused: Bool? = try wait(0.9, for: {
            guard Self.attribute(e, kAXFocusedAttribute) as? Bool == true,
                  let focused = Self.element(self.root, kAXFocusedUIElementAttribute), CFEqual(focused, e) else { return nil }
            return true
        })
        guard focused == true else { throw ModelPickerFailure(text: "没有确认模型控件焦点，已停止操作。") }
        try checkContext()
        guard Self.string(e, kAXRoleAttribute) == expectedRole, Self.string(e, kAXTitleAttribute) == expectedTitle,
              Self.attribute(e, kAXEnabledAttribute) as? Bool != false,
              let current = Self.element(root, kAXFocusedUIElementAttribute), CFEqual(current, e) else {
            throw ModelPickerFailure(text: "模型选项或焦点已变化，已停止操作。")
        }
        // Space activates this exact focused picker/menu item. Unlike Return it
        // cannot submit a chat, and menu animations cannot move its target.
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 49, keyDown: false)
        down?.flags = []; up?.flags = []
        down?.postToPid(app.processIdentifier); up?.postToPid(app.processIdentifier)
        // Model and Power views share an animated surface. Wait for that view
        // transition before querying the next semantic control.
        for _ in 0..<6 { Thread.sleep(forTimeInterval: 0.10); try checkContext(requireFront: false) }
    }
    private func closeOwnedMenu() {
        guard openedMenu, (try? checkContext(requireFront: true)) != nil, let items = try? menu(), !items.isEmpty else { return }
        let known = items.first { chooseTitles.contains($0.1) || ["强度", "Power"].contains($0.1) || ModelPickerLabels.canonicalName($0.1) != nil }
        guard let (item, _) = known else { return }
        _ = AXUIElementPerformAction(item, kAXCancelAction as CFString)
        Thread.sleep(forTimeInterval: 0.15)
        guard (try? checkContext(requireFront: true)) != nil, let remaining = try? menu(), !remaining.isEmpty else { return }
        guard let target = remaining.first(where: { chooseTitles.contains($0.1) || ["强度", "Power"].contains($0.1) || ModelPickerLabels.canonicalName($0.1) != nil })?.0 else { return }
        _ = AXUIElementSetAttributeValue(target, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        Thread.sleep(forTimeInterval: 0.15)
        // Electron may advertise AXCancel without closing its custom menu. Escape
        // is allowed only while that exact known menu item still owns focus.
        guard (try? checkContext(requireFront: true)) != nil, Self.attribute(target, kAXFocusedAttribute) as? Bool == true,
              let focused = Self.element(root, kAXFocusedUIElementAttribute), CFEqual(focused, target) else { return }
        let down = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true)
        let up = CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: false)
        down?.flags = []; up?.flags = []
        down?.postToPid(app.processIdentifier); up?.postToPid(app.processIdentifier)
    }

    func choose(_ requested: String) throws -> String {
        guard let model = ModelPickerLabels.canonicalName(requested) else { throw ModelPickerFailure(text: "此模型仅供参考，不能在 Codex 中切换。") }
        guard let initial = try picker(requireClosedMenu: true) else { throw ModelPickerFailure(text: "没有找到当前对话的模型按钮。请回到 Codex 对话输入框。") }
        let initialLabel = Self.string(initial, kAXTitleAttribute)
        if ModelPickerLabels.matches(initialLabel, model: model) { return initialLabel }
        if let available = ModelPickerLabels.availableModels(), !available.contains(model) {
            throw ModelPickerFailure(text: "本机 Codex 的可用列表未列出 \(model)，未切换模型。")
        }
        defer { closeOwnedMenu() }
        try click(initial, expectedTitle: initialLabel, expectedRole: kAXPopUpButtonRole); openedMenu = true
        guard let items = try wait(for: { let values = try self.menu(); return values.isEmpty ? nil : values }) else {
            throw ModelPickerFailure(text: "Codex 模型菜单未打开，请重试。")
        }
        let choices = items.filter { chooseTitles.contains($0.1) }
        guard choices.count <= 1 else { throw ModelPickerFailure(text: "找到多个模型菜单，已停止操作。") }
        if let choose = choices.first {
            try click(choose.0, expectedTitle: choose.1, expectedRole: kAXMenuItemRole)
        }
        guard let available = try wait(for: {
            let items = try self.menu()
            return items.contains { ModelPickerLabels.canonicalName($0.1) == model } ? items : nil
        }) else { throw ModelPickerFailure(text: "Codex 当前菜单未列出 \(model)，未切换模型。") }
        let targets = available.filter { ModelPickerLabels.canonicalName($0.1) == model }
        guard targets.count == 1, let target = targets.first else {
            throw ModelPickerFailure(text: "找到多个同名模型，已停止操作。")
        }
        try click(target.0, expectedTitle: target.1, expectedRole: kAXMenuItemRole)
        // Selection is committed now. If the user leaves Codex, stop all further
        // input but allow a read-only check of the captured conversation's result.
        readOnlyVerification = true
        // Model selection can return to the Power menu. Let it settle, then dismiss
        // that menu via its own accessibility action before checking the composer.
        Thread.sleep(forTimeInterval: 0.30)
        closeOwnedMenu()
        guard let actual = try wait(2.2, for: { () throws -> String? in
            guard let control = try self.picker() else { return nil }
            let label = Self.string(control, kAXTitleAttribute)
            return ModelPickerLabels.matches(label, model: model) ? label : nil
        }) else { throw ModelPickerFailure(text: "未能确认模型切换结果，请查看 Codex 输入框；没有发送任何消息。") }
        openedMenu = false
        return actual
    }
}

final class ModelPickerBridge {
    private let queue = DispatchQueue(label: "local.codexQuota.modelPicker", qos: .userInitiated)
    private(set) var busy = false
    static var hasPermission: Bool { AXIsProcessTrusted() && CGPreflightPostEventAccess() }
    static func requestPermission() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    func choose(_ model: String, targetID: String, completion: @escaping (Result<String, Error>) -> Void) {
        guard !busy else { completion(.failure(ModelPickerFailure(text: "正在切换模型，请稍后重试。"))); return }
        guard ModelPickerLabels.canonicalName(model) != nil else {
            completion(.failure(ModelPickerFailure(text: "此模型仅供参考，不能在 Codex 中切换。"))); return
        }
        guard targetID == "com.openai.codex", let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == targetID else {
            completion(.failure(ModelPickerFailure(text: "请先切回 Codex，并打开要切换模型的对话。"))); return
        }
        guard Self.hasPermission else {
            completion(.failure(ModelPickerFailure(text: "首次使用需要在系统设置的「辅助功能」中允许「Codex流量与额度」操作 Codex 的模型按钮。授权后再点模型名称即可。", permission: true))); return
        }
        busy = true
        // Capture the intended window before dispatch. Never follow another window
        // or another chat if the user changes context while this action is running.
        do {
            let session = try NativeModelPickerSession(app: app)
            queue.async { [weak self] in
                let result = Result { try session.choose(model) }
                DispatchQueue.main.async { self?.busy = false; completion(result) }
            }
        } catch { busy = false; completion(.failure(error)) }
    }
}

func modelPickerSelfTests() {
    precondition(ModelPickerLabels.canonicalName("GPT-6.3-Astra") == "GPT-6.3 Astra")
    precondition(ModelPickerLabels.matches("GPT-6.3 Astra   Ultra", model: "gpt-6.3-astra"))
    precondition(ModelPickerLabels.matches("GPT-6.3 Astra Persistent", model: "GPT-6.3 Astra"))
    precondition(ModelPickerLabels.matches("GPT-6.4 Astra Extra High", model: "GPT-6.4 Astra"))
    precondition(!ModelPickerLabels.matches("GPT-6.3 Astra Pro", model: "GPT-6.3 Astra"))
    precondition(!ModelPickerLabels.matches("GPT-6.3 Astra", model: "GPT-6.2 Astra"))
    precondition(!ModelPickerLabels.matches("未知", model: "未知"))
    precondition(ModelPickerLabels.canonicalName("GPT-6.3 Astra Ultra") == nil)
    let fixture = Data(#"{"fetched_at":"1970-01-01T00:00:00.100000Z","models":[{"slug":"gpt-6.3-astra","visibility":"list"},{"slug":"gpt-5.6-terra","visibility":"hide"},{"slug":"gpt-6.2-sol","display_name":"GPT-6.1-Sol","visibility":"list"},{"slug":"codex-auto-review","visibility":"hide"}]}"#.utf8)
    precondition(ModelPickerLabels.visibleModels(in: fixture, at: Date(timeIntervalSince1970: 60)) == ["GPT-6.3 Astra"])
    precondition(ModelPickerLabels.visibleModels(in: fixture, at: Date(timeIntervalSince1970: 3601)) == nil)
    precondition(ModelPickerLabels.visibleModels(in: Data(), at: Date()) == nil)
    precondition(ModelPickerLabels.selectedModel(in: "GPT-6.1 Sol 极高") == "GPT-6.1 Sol")
    precondition(ModelPickerLabels.matches("GPT-6 Sol 高", model: "GPT-6 Sol"))
    precondition(!ModelPickerLabels.matches("GPT-6.1 Sol 极高", model: "GPT-6 Sol"))
    precondition(!ModelPickerLabels.matches("GPT-6 Solvent", model: "GPT-6 Sol"))
    precondition(ModelPickerLabels.matches("  GPT‑6.1   Terra  Max ", model: "GPT-6.1 Terra"))
    precondition(ModelPickerLabels.matches("GPT-6.2 Astra Max", model: "GPT-6.2 Astra"))
    precondition(ModelPickerLabels.matches("GPT-6.2 Sol 中", model: "GPT-6.2 Sol"))
    precondition(ModelPickerLabels.selectedModel(in: "默认 推荐模型集") == nil)
    print("PASS: model identity, desktop catalog freshness, visibility, version boundaries, Unicode and Ultra/Persistent labels")
}
