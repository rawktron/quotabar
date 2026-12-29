import Foundation
import Testing
@testable import QuotaBar

// Response shapes captured from the live services, with values changed to cover
// states the test accounts are not in: saved resets, active credits, model limits.

private let now = parseDate("2026-12-29T00:00:00Z")!

private func claude(resets: String = "null", extra: String = "null") throws -> Usage {
    try parseClaude(Data("""
    {"five_hour": {"utilization": 38.0, "resets_at": "2026-12-29T02:30:00.123456+00:00"},
     "seven_day": {"utilization": 19.0, "resets_at": "2027-01-01T12:00:00+00:00"},
     "limits": [
       {"kind": "weekly_all", "percent": 19, "resets_at": "2027-01-01T12:00:00+00:00", "scope": null},
       {"kind": "weekly_scoped", "percent": 91, "resets_at": null, "scope": {"model": {"display_name": "Fable"}}}],
     "cedar_ember": \(resets), "extra_usage": \(extra)}
    """.utf8), plan: "pro", now: now)
}

@Test func claudeWindowsAndPace() throws {
    let usage = try claude()
    #expect(usage.windows.map(\.label) == ["5-hour", "Weekly", "Fable"])
    #expect(usage.windows.map(\.leftPercent) == [62, 81, 9])
    #expect(usage.leastLeft == 9)
    #expect(rows(for: usage, now: now).compactMap(\.bar) == [62, 81, 9])
    #expect(usage.windows[0].elapsedPercent(now: now).map { $0.rounded() } == 50)
    #expect(usage.windows[1].elapsedPercent(now: now) == 50)
    #expect(rows(for: usage, now: now).contains(Row(label: "", value: "19% used, 50% through the week")))
}

@Test func claudeResets() throws {
    let grants = """
    {"eligible": true, "grants": [
      {"resets_left": 2, "paused": false, "ends_at": "2027-01-10T12:00:00Z"},
      {"resets_left": 1, "paused": false, "ends_at": "2027-01-04T12:00:00Z"},
      {"resets_left": 5, "paused": true, "ends_at": null},
      {"resets_left": 5, "paused": false, "ends_at": "2026-12-01T00:00:00Z"},
      {"resets_left": 5, "paused": false, "starts_at": "2027-01-02T00:00:00Z"}]}
    """
    let text = try claude(resets: grants).resets
    #expect(text.hasPrefix("3 available, first expires "))
    #expect(text.contains("4"))
    #expect(try claude(resets: #"{"eligible": false, "ineligible_reason": "no_grant"}"#).resets == "none")
    // Anything but a definite "no grant" must not read as "none".
    #expect(try claude(resets: #"{"eligible": false, "ineligible_reason": "cli_version"}"#).resets
        == "unavailable (cli version)")
    #expect(try claude().resets == "unknown")
}

@Test func claudeExtraUsage() throws {
    let on = #"{"is_enabled": true, "monthly_limit": 2000, "used_credits": 410.0, "currency": "USD", "decimal_places": 2}"#
    let text = try claude(extra: on).credits
    #expect(text.contains("4.10") && text.contains("20.00") && text.hasSuffix("used"))
    #expect(try claude(extra: #"{"is_enabled": false, "disabled_reason": "out_of_credits"}"#).credits
        == "off (out of credits)")
}

private func codex(resets: Int = 0, credits: String, details: String? = nil) throws -> Usage {
    try parseCodex(Data("""
    {"plan_type": "plus",
     "rate_limit": {
       "primary_window": {"used_percent": 15, "limit_window_seconds": 18000, "reset_at": 1798529559},
       "secondary_window": {"used_percent": 40, "limit_window_seconds": 604800, "reset_at": 1799116359}},
     "additional_rate_limits": [{"limit_name": "Spark", "rate_limit": {
       "primary_window": {"used_percent": 70, "limit_window_seconds": 18000, "reset_at": 1798529559},
       "secondary_window": null}}],
     "credits": \(credits), "rate_limit_reset_credits": {"available_count": \(resets)}}
    """.utf8), resetDetails: details.map { Data($0.utf8) })
}

@Test func codexUsage() throws {
    let usage = try codex(resets: 1, credits: #"{"has_credits": true, "unlimited": false, "balance": "12.5"}"#,
        details: #"{"credits": [{"status": "available", "expires_at": "2027-01-04T12:00:00.731630Z"}]}"#)
    #expect(usage.windows.map(\.label) == ["5-hour", "Weekly", "Spark 5-hour"])
    #expect(usage.windows.map(\.leftPercent) == [85, 60, 30])
    #expect(usage.windows[0].resetsAt == Date(timeIntervalSince1970: 1_798_529_559))
    #expect(usage.resets.hasPrefix("1 available, expires "))
    #expect(usage.credits.hasSuffix("left") && usage.credits.contains("12"))
}

@Test func codexCreditStates() throws {
    #expect(try codex(credits: #"{"has_credits": false, "unlimited": false, "balance": "0"}"#).credits == "none")
    #expect(try codex(credits: #"{"has_credits": true, "unlimited": true, "balance": null}"#).credits == "unlimited")
    #expect(try codex(credits: #"{"has_credits": true, "unlimited": false, "balance": null}"#).credits == "unknown")
    #expect(try codex(credits: "null").resets == "none")
}

@Test func unrecognizedResponsesAreErrors() {
    #expect(throws: (any Error).self) { try parseClaude(Data("{}".utf8), plan: "pro") }
    #expect(throws: (any Error).self) { try parseCodex(Data("{}".utf8)) }
}

@Test func aResetOneWeekOutIsNotMistakenForToday() {
    let weekday = now.formatted(.dateTime.weekday())
    #expect(resetTime(now.addingTimeInterval(2 * 86400), now: now).contains(now.addingTimeInterval(2 * 86400).formatted(.dateTime.weekday())))
    #expect(!resetTime(now.addingTimeInterval(7 * 86400), now: now).contains(weekday))
}
