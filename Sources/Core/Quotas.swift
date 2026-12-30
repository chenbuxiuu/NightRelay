import Foundation

struct Window: Equatable {
    var fraction: Double
    var reset: Date?
    var short: Bool
    var name: Message
    var exhausted: Bool { fraction <= 0 }
    var percent: Int { fraction > 0 ? max(1, min(100, Int((fraction * 100).rounded()))) : 0 }
}
struct Bucket: Equatable, Identifiable {
    let id: String
    var title: String
    var windows: [Window]
    var hardStop = false
    // Display only. An unlimited credit balance or spend cap says nothing about time windows.
    var reportsUnlimited = false
    var isUnlimited: Bool { reportsUnlimited && windows.isEmpty && !hardStop }
    func displayTitle(_ ui: Localizer) -> String {
        title.isEmpty ? ui("usage.group", ["count":String((Int(id) ?? 0) + 1)]) : title.replacingOccurrences(of: " Models", with: "")
    }
    var isAvailable: Bool { !hardStop && !windows.isEmpty && !windows.contains { $0.exhausted } }
    var nextReset: Date? { windows.filter(\.exhausted).compactMap(\.reset).max() }
    var primary: Window? { windows.first(where: \.short) ?? windows.first }
    var secondary: Window? {
        guard let primary else { return nil }
        return windows.first { !$0.short && $0 != primary } ?? windows.first { $0 != primary }
    }
    var displayWindows: [Window] { [primary, secondary].compactMap { $0 } }
}
struct Quota: Equatable {
    var checked: Date
    var buckets: [Bucket]
    var account: String?
    var error: Message?
    static func unavailable(_ text: Message, at now: Date = Date()) -> Quota {
        Quota(checked: now, buckets: [], error: text)
    }
}

struct UsageReader {
    let paths: Paths
    var providers: ProviderRegistry = .builtIn
    func fetch(_ service: Service) async -> Quota {
        guard let provider = providers.usage(for: service) else { return .unavailable("error.usage") }
        do {
            let quota = try await provider.fetchUsage(paths: paths)
            if let error = quota.error { return .unavailable(error) }
            guard quota.checked.timeIntervalSince1970.isFinite, quota.checked.timeIntervalSinceNow <= 5,
                  !quota.buckets.isEmpty, Set(quota.buckets.map(\.id)).count == quota.buckets.count,
                  quota.buckets.allSatisfy({ $0.windows.allSatisfy { (0...1).contains($0.fraction) } }) else {
                return .unavailable("error.usageFormat")
            }
            return quota
        } catch let e as RelayError { return .unavailable(e.message) }
        catch { return .unavailable("error.usage") }
    }
}

/// Process pipes may block for tens of seconds, even for a small response.
private func queryCLI(_ operation: @escaping @Sendable () throws -> Quota) async throws -> Quota {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
            continuation.resume(with: Result { try operation() })
        }
    }
}

struct CodexUsage: UsageProvider {
    let id: Service = .codex
    let name = "Codex"
    let icon = ProviderIcon(light: "icon-codex-light.png", dark: "icon-codex-dark-color.png",
                            app: "ChatGPT", bundleID: "com.openai.codex")
    let accent: UsageAccent = .neutral
    func fetchUsage(paths: Paths) async throws -> Quota {
        try await queryCLI {
            guard let program = paths.codex else { throw RelayError("error.missingCodex") }
            return try CodexRPC(program, home: paths.home).readLimits()
        }
    }
    func applicableBuckets(in quota: Quota, for session: Session) -> [Bucket] {
        let specific = quota.buckets.filter { $0.id != "codex" && session.model?.lowercased() == $0.id.lowercased() }
        return specific.isEmpty ? quota.buckets : specific
    }
}

struct AntigravityUsage: UsageProvider {
    let id: Service = .google
    let name = "Antigravity"
    let icon = ProviderIcon(light: "icon.icns", app: "Antigravity", bundleID: "com.google.antigravity")
    let accent: UsageAccent = .ocean
    func fetchUsage(paths: Paths) async throws -> Quota {
        try await queryCLI {
            guard let program = paths.agy else { throw RelayError("error.missingAgy") }
            let child = try Child(program, ["usage", "--json"], at: paths.home)
            let (status, bytes) = try child.collect(timeout: 40)
            guard status == 0, let obj = try JSONSerialization.jsonObject(with: bytes) as? JSON else {
                throw RelayError("error.agNetwork")
            }
            return try Quotas.google(obj)
        }
    }
    func applicableBuckets(in quota: Quota, for session: Session) -> [Bucket] {
        let model = session.model?.lowercased() ?? ""
        let relevant = quota.buckets.filter { b in
            let key = (b.id + " " + b.title).lowercased()
            return model.contains("gemini") ? key.contains("gemini") :
                   (model.contains("claude") || model.contains("gpt")) && (key.contains("claude") || key.contains("gpt"))
        }
        return relevant.isEmpty ? quota.buckets : relevant
    }
}

enum Quotas {
    static func codex(_ json: JSON, now: Date = Date()) throws -> Quota {
        var byID = json["rateLimitsByLimitId"] as? [String: JSON] ?? [:]
        if byID.isEmpty, let old = json["rateLimits"] as? JSON { byID["codex"] = old }
        let ordered = byID.keys.sorted { $0 == "codex" || ($1 != "codex" && $0 < $1) }
        let buckets = try ordered.map { key -> Bucket in
            let obj = byID[key]!
            var windows = [Window]()
            for field in ["primary", "secondary"] {
                guard let raw = obj[field] as? JSON else { continue }
                guard let used = (raw["usedPercent"] as? NSNumber)?.doubleValue, used >= 0 else { throw RelayError("error.usageFormat") }
                let duration = (raw["windowDurationMins"] as? Int) ?? 0
                let reset = (raw["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
                let name: Message = duration == 10080 ? "usage.week" : (duration == 300 ? "usage.short" :
                    (duration > 0 ? Message("usage.minutes", ["count":.literal(String(duration))]) : "usage.current"))
                windows.append(Window(fraction: max(0, 1 - used / 100), reset: reset,
                                      short: duration == 300 || (duration == 0 && field == "primary"), name: name))
            }
            let hard = json["ordinaryUsageAllowed"] as? Bool == false ||
                obj["rateLimitReachedType"] is String || obj["spendControlReached"] as? Bool == true ||
                ((obj["individualLimit"] as? JSON)?["remainingPercent"] as? Double).map { $0 <= 0 } == true
            return Bucket(id: key, title: obj["limitName"] as? String ?? "Codex", windows: windows, hardStop: hard)
        }
        guard buckets.contains(where: { !$0.windows.isEmpty }) else { throw RelayError("error.codexUsage") }
        return Quota(checked: now, buckets: buckets, account: json["accountId"] as? String)
    }
    static func google(_ json: JSON, now: Date = Date()) throws -> Quota {
        guard json["status"] as? String == "SUCCESS",
              let cmd = json["command"] as? JSON, cmd["name"] as? String == "usage",
              let groups = (cmd["data"] as? JSON)?["groups"] as? [JSON], !groups.isEmpty else {
            throw RelayError("error.agUsage")
        }
        let buckets = try groups.enumerated().map { i, group -> Bucket in
            let title = group["name"] as? String ?? ""
            let items = (group["buckets"] as? [JSON]) ?? []
            let windows = try items.map { raw -> Window in
                guard let remain = (raw["remaining_fraction"] as? NSNumber)?.doubleValue, (0...1).contains(remain) else {
                    // JSON encoders may omit a zero fraction. Never convert a missing value to available.
                    throw RelayError("error.unknownGroup")
                }
                let span = raw["window"] as? String ?? ""
                return Window(fraction: remain, reset: TimeTools.parse(raw["reset_time"] as? String),
                              short: span == "5h", name: span == "weekly" ? "usage.week" : (span == "5h" ? "usage.short" : "usage.current"))
            }
            guard !windows.isEmpty else { throw RelayError("error.noGroup") }
            return Bucket(id: title + "\(i)", title: title, windows: windows)
        }
        return Quota(checked: now, buckets: buckets)
    }
}
