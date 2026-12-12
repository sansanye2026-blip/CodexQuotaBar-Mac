import Foundation

struct QuotaWindow: Equatable {
    let usedPercent: Double?
    let minutes: Int?
    let resetsAt: Date?

    init?(_ object: Any?) {
        guard let json = object as? [String: Any] else { return nil }
        if let number = json["usedPercent"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite {
            usedPercent = min(100, max(0, number.doubleValue))
        } else { usedPercent = nil }
        if let number = json["windowDurationMins"] as? NSNumber,
           CFGetTypeID(number) != CFBooleanGetTypeID(), number.intValue > 0 {
            minutes = number.intValue
        } else { minutes = nil }
        if let number = json["resetsAt"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
           number.doubleValue > 0, number.doubleValue < 10_000_000_000_000 {
            let timestamp = number.doubleValue
            resetsAt = Date(timeIntervalSince1970: timestamp > 1_000_000_000_000 ? timestamp / 1000 : timestamp)
        } else { resetsAt = nil }
    }

    var remaining: Double? { usedPercent.map { 100 - $0 } }
    func expired(at now: Date = Date()) -> Bool { resetsAt.map { $0 <= now } ?? false }
    var label: String {
        guard let minutes = minutes else { return "额度" }
        if minutes == 10080 { return "周" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)天" }
        if minutes % 60 == 0 { return "\(minutes / 60)小时" }
        return "\(minutes)分钟"
    }
    var percentage: String {
        guard let remaining = remaining else { return "未知" }
        // Floor avoids showing 100% while some quota is already consumed.
        return "\(Int(floor(remaining)))%"
    }
    func countdown(at now: Date = Date()) -> String {
        guard let reset = resetsAt else { return "重置时间未知" }
        let interval = reset.timeIntervalSince(now)
        if interval <= 0 { return "等待更新" }
        let total = Int(ceil(interval / 60))
        let days = total / 1440, hours = total % 1440 / 60, mins = total % 60
        if days > 0 { return "\(days)天\(hours)小时" }
        if hours > 0 { return "\(hours)小时\(mins)分" }
        return "\(max(1, mins))分钟"
    }
    private static let resetFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "MM/dd HH:mm"
        return formatter
    }()
    var resetText: String {
        guard let date = resetsAt else { return "—" }
        return Self.resetFormatter.string(from: date)
    }
}

struct QuotaSnapshot: Equatable {
    let windows: [QuotaWindow]
    let fetchedAt: Date
    var preferred: QuotaWindow? {
        windows.first(where: { $0.minutes == 10080 }) ?? windows.max(by: { ($0.minutes ?? 0) < ($1.minutes ?? 0) })
    }
    func stale(at now: Date = Date()) -> Bool {
        let age = now.timeIntervalSince(fetchedAt)
        return age < -5 || age > 150 || preferred?.remaining == nil || preferred?.expired(at: now) == true
    }
    /// Never promote a shorter bucket when a stale weekly bucket was returned.
    /// Conversely, a spent short window does not invalidate a current week.
    func validated(at now: Date = Date()) -> QuotaSnapshot? {
        guard !stale(at: now) else { return nil }
        return QuotaSnapshot(windows: windows.filter { $0.remaining != nil && !$0.expired(at: now) }, fetchedAt: fetchedAt)
    }
    static func parse(_ result: [String: Any], now: Date = Date()) -> QuotaSnapshot? {
        let bucket: [String: Any]?
        if let buckets = result["rateLimitsByLimitId"] as? [String: Any], !buckets.isEmpty {
            // Other model/review buckets must never silently become the Codex total.
            bucket = buckets["codex"] as? [String: Any]
        } else if let legacy = result["rateLimits"] as? [String: Any],
                  legacy["limitId"] == nil || legacy["limitId"] is NSNull || legacy["limitId"] as? String == "codex" {
            bucket = legacy
        } else { bucket = nil }
        guard let bucket = bucket else { return nil }
        let windows = [QuotaWindow(bucket["primary"]), QuotaWindow(bucket["secondary"])].compactMap { $0 }
        guard !windows.isEmpty else { return nil }
        return QuotaSnapshot(windows: windows, fetchedAt: now)
    }
}

import CoreFoundation

func quotaSelfTests() {
    let now = Date(timeIntervalSince1970: 1000)
    func window(_ used: Any, _ minutes: Int, _ reset: Int = 2000) -> [String: Any] {
        ["usedPercent": used, "windowDurationMins": minutes, "resetsAt": reset]
    }
    func snapshot(_ primary: Any, _ secondary: Any = NSNull()) -> QuotaSnapshot? {
        QuotaSnapshot.parse(["rateLimits": ["primary": primary, "secondary": secondary]], now: now)
    }
    let weeklyPrimary = snapshot(window(36, 10080))!
    precondition(weeklyPrimary.preferred!.percentage == "64%")
    let weeklySecondary = snapshot(window(10, 300), window(42, 10080))!
    precondition(weeklySecondary.preferred!.percentage == "58%")
    precondition(weeklySecondary.preferred!.label == "周")
    precondition(snapshot(window(101, 10080))!.preferred!.percentage == "0%")
    precondition(snapshot(window(-5, 10080))!.preferred!.percentage == "100%")
    precondition(snapshot(window(NSNull(), 10080))!.preferred!.percentage == "未知")
    precondition(snapshot(window(true, 10080))!.preferred!.percentage == "未知")
    precondition(QuotaSnapshot.parse(["rateLimits": NSNull()], now: now) == nil)
    let multi: [String: Any] = ["rateLimitsByLimitId": [
        "codex": ["primary": window(36, 10080)], "codex_review": ["primary": window(99, 10080)]
    ], "rateLimits": ["primary": window(99, 10080)]]
    precondition(QuotaSnapshot.parse(multi, now: now)!.preferred!.percentage == "64%")
    precondition(QuotaSnapshot.parse(["rateLimitsByLimitId": ["codex_review": ["primary": window(99, 10080)]]], now: now) == nil)
    let nullable: [String: Any] = ["limitId": NSNull(), "primary": window(45, 10080)]
    precondition(QuotaSnapshot.parse(["rateLimits": nullable], now: now)?.preferred?.percentage == "55%")
    precondition(QuotaSnapshot.parse(["rateLimits": nullable, "rateLimitsByLimitId": ["codex_review": nullable]], now: now) == nil)
    precondition(QuotaSnapshot.parse(["rateLimits": ["limitId": "codex_review", "primary": window(99, 10080)]], now: now) == nil)
    let fractional = snapshot(window(36.5, 10080))!
    precondition(fractional.preferred!.percentage == "63%")
    precondition(weeklyPrimary.stale(at: now.addingTimeInterval(151)))
    precondition(!weeklyPrimary.stale(at: now.addingTimeInterval(149)))
    precondition(snapshot(window(20, 10080, 900))!.stale(at: now))
    precondition(weeklyPrimary.preferred!.countdown(at: Date(timeIntervalSince1970: 2001)) == "等待更新")
    precondition(weeklyPrimary.preferred!.countdown(at: Date(timeIntervalSince1970: 1999)) == "1分钟")
    precondition(snapshot(["usedPercent": 20])!.preferred!.resetText == "—")
    precondition(snapshot(window(50, 300, 999), window(23, 10080))?.validated(at: now)?.windows.count == 1)
    precondition(snapshot(window(50, 300), window(23, 10080, 1000))?.validated(at: now) == nil)
    precondition(snapshot(window(true, 10080))?.validated(at: now) == nil)
    precondition(snapshot(window(10, 300))?.validated(at: now)?.preferred?.label == "5小时")
    precondition(weeklyPrimary.stale(at: now.addingTimeInterval(-30)))
    precondition(snapshot(window(1, 10080, 1_797_670_588_000))?.preferred?.resetsAt?.timeIntervalSince1970 == 1_797_670_588)
    print("PASS: quota selection, current periods, invalid values, clamping, expiry, stale data")
}
