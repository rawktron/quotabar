import Foundation

/// One rate-limit window, e.g. "5-hour" or "Weekly".
struct Window: Equatable {
    var label: String
    var usedPercent: Double
    var resetsAt: Date?
    var length: TimeInterval?

    var leftPercent: Double { min(100, max(0, 100 - usedPercent)) }

    /// How far through the window we are, 0–100.
    func elapsedPercent(now: Date) -> Double? {
        guard let resetsAt, let length, length > 0 else { return nil }
        return min(100, max(0, 100 * (1 - resetsAt.timeIntervalSince(now) / length)))
    }
}

/// Everything shown for one provider.
struct Usage: Equatable {
    var plan: String
    var windows: [Window]
    var resets: String
    var creditsLabel: String
    var credits: String

    var leastLeft: Double? { windows.map(\.leftPercent).min() }
}

struct BadResponse: Error {}

typealias JSON = [String: Any]

func parseObject(_ data: Data) throws -> JSON {
    guard let json = try JSONSerialization.jsonObject(with: data) as? JSON else { throw BadResponse() }
    return json
}

/// Accepts the ISO strings and Unix seconds the two services use.
func parseDate(_ value: Any?) -> Date? {
    if let seconds = value as? Double { return Date(timeIntervalSince1970: seconds) }
    guard let text = value as? String else { return nil }
    return (try? Date(text, strategy: .iso8601))
        ?? (try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)))
}

// MARK: - Claude

func parseClaude(_ data: Data, plan: String, now: Date = Date()) throws -> Usage {
    let json = try parseObject(data)

    func window(_ key: String, _ label: String, hours: Double) -> Window? {
        guard let raw = json[key] as? JSON, let used = raw["utilization"] as? Double else { return nil }
        return Window(label: label, usedPercent: used, resetsAt: parseDate(raw["resets_at"]), length: hours * 3600)
    }
    var windows = [
        window("five_hour", "5-hour", hours: 5),
        window("seven_day", "Weekly", hours: 168),
    ].compactMap { $0 }

    // Weekly limits that apply to a single model.
    for limit in json["limits"] as? [JSON] ?? [] {
        guard let model = (limit["scope"] as? JSON)?["model"] as? JSON,
              let name = model["display_name"] as? String,
              let used = limit["percent"] as? Double else { continue }
        windows.append(Window(label: name, usedPercent: used, resetsAt: parseDate(limit["resets_at"]), length: nil))
    }
    guard !windows.isEmpty else { throw BadResponse() }

    return Usage(
        plan: plan, windows: windows,
        resets: claudeResets(json["cedar_ember"] as? JSON, now: now),
        creditsLabel: "Extra usage", credits: claudeExtraUsage(json["extra_usage"] as? JSON))
}

private func claudeResets(_ block: JSON?, now: Date) -> String {
    guard let block else { return "unknown" }
    guard block["eligible"] as? Bool == true else {
        let reason = block["ineligible_reason"] as? String ?? "no reason given"
        return reason == "no_grant" ? "none" : "unavailable (\(plain(reason)))"
    }
    var count = 0
    var expiries: [Date] = []
    for grant in block["grants"] as? [JSON] ?? [] {
        let left = grant["resets_left"] as? Int ?? 0
        let ends = parseDate(grant["ends_at"])
        let starts = parseDate(grant["starts_at"])
        guard left > 0, grant["paused"] as? Bool == false,
              starts.map({ $0 <= now }) ?? true, ends.map({ $0 > now }) ?? true else { continue }
        count += left
        if let ends { expiries.append(ends) }
    }
    return resetText(count: count, firstExpiry: expiries.min())
}

private func claudeExtraUsage(_ block: JSON?) -> String {
    guard let block else { return "none" }
    guard block["is_enabled"] as? Bool == true else {
        return (block["disabled_reason"] as? String).map { "off (\(plain($0)))" } ?? "off"
    }
    let scale = pow(10, block["decimal_places"] as? Double ?? 2)
    let currency = block["currency"] as? String ?? "USD"
    func money(_ key: String) -> String? {
        (block[key] as? Double).map { ($0 / scale).formatted(.currency(code: currency)) }
    }
    let used = money("used_credits") ?? "unknown"
    return money("monthly_limit").map { "\(used) of \($0) used" } ?? "\(used) used, no limit"
}

// MARK: - Codex

func codexResetCount(_ data: Data) throws -> Int? {
    (try parseObject(data)["rate_limit_reset_credits"] as? JSON)?["available_count"] as? Int
}

/// `resetDetails` is the separate reset list, fetched only when there is at least one reset.
func parseCodex(_ data: Data, resetDetails: Data? = nil) throws -> Usage {
    let json = try parseObject(data)
    var windows = codexWindows(json["rate_limit"] as? JSON, prefix: nil)
    guard !windows.isEmpty else { throw BadResponse() }
    for extra in json["additional_rate_limits"] as? [JSON] ?? [] {
        windows += codexWindows(extra["rate_limit"] as? JSON, prefix: extra["limit_name"] as? String ?? "Other")
    }

    let details = resetDetails.flatMap { try? parseObject($0) }?["credits"] as? [JSON] ?? []
    let expiries = details
        .filter { ($0["status"] as? String ?? "available") == "available" }
        .compactMap { parseDate($0["expires_at"]) }

    return Usage(
        plan: json["plan_type"] as? String ?? "", windows: windows,
        resets: try codexResetCount(data).map { resetText(count: $0, firstExpiry: expiries.min()) } ?? "unknown",
        creditsLabel: "Credits", credits: codexCredits(json["credits"] as? JSON))
}

private func codexWindows(_ limits: JSON?, prefix: String?) -> [Window] {
    ["primary_window", "secondary_window"].compactMap { key in
        guard let raw = limits?[key] as? JSON, let used = raw["used_percent"] as? Double else { return nil }
        let length = raw["limit_window_seconds"] as? Double
        let label = [prefix, windowName(length)].compactMap { $0 }.joined(separator: " ")
        return Window(label: label, usedPercent: used, resetsAt: parseDate(raw["reset_at"]), length: length)
    }
}

private func windowName(_ seconds: Double?) -> String {
    guard let seconds else { return "Window" }
    if seconds == 604_800 { return "Weekly" }
    return seconds >= 86400 ? "\(Int(seconds / 86400))-day" : "\(Int((seconds / 3600).rounded()))-hour"
}

private func codexCredits(_ block: JSON?) -> String {
    guard let block else { return "unknown" }
    if block["unlimited"] as? Bool == true { return "unlimited" }
    let balance = block["balance"] as? Double ?? (block["balance"] as? String).flatMap(Double.init)
    guard let balance else { return block["has_credits"] as? Bool == false ? "none" : "unknown" }
    return balance > 0 ? "\(balance.formatted(.number.precision(.fractionLength(0...2)))) left" : "none"
}

// MARK: - Wording

private func plain(_ code: String) -> String { code.replacingOccurrences(of: "_", with: " ") }

private func resetText(count: Int, firstExpiry: Date?) -> String {
    guard count > 0 else { return "none" }
    let expiry = firstExpiry.map { ", \(count == 1 ? "expires" : "first expires") \($0.formatted(.dateTime.month().day()))" }
    return "\(count) available\(expiry ?? "")"
}

func percent(_ value: Double) -> String { "\(Int(value.rounded()))%" }

func resetTime(_ date: Date, now: Date) -> String {
    let time = Date.FormatStyle.dateTime.hour().minute()
    if Calendar.current.isDate(date, inSameDayAs: now) { return date.formatted(time) }
    // A weekday alone would be ambiguous a week out.
    let soon = date.timeIntervalSince(now) < 6 * 86400
    return date.formatted(soon ? time.weekday() : time.month().day())
}

/// One menu row. An empty label continues the row above.
struct Row: Equatable {
    var label: String
    var value: String
    /// Percent left, drawn as a bar.
    var bar: Double?
}

func rows(for usage: Usage, now: Date = Date()) -> [Row] {
    var rows: [Row] = []
    for window in usage.windows {
        let resets = window.resetsAt.map { "   resets \(resetTime($0, now: now))" } ?? ""
        rows.append(Row(label: window.label, value: "\(percent(window.leftPercent)) left\(resets)", bar: window.leftPercent))
        if window.label == "Weekly", let elapsed = window.elapsedPercent(now: now) {
            rows.append(Row(label: "", value: "\(percent(window.usedPercent)) used, \(percent(elapsed)) through the week"))
        }
    }
    rows.append(Row(label: "Resets", value: usage.resets))
    rows.append(Row(label: usage.creditsLabel, value: usage.credits))
    return rows
}
