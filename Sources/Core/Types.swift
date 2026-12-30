import Foundation

typealias JSON = [String: Any]

struct RelayError: LocalizedError, CustomStringConvertible {
    let message: Message
    init(_ message: Message) { self.message = message }
    var description: String { message.description }
    var errorDescription: String? { description }
}

// Preserve the single-string representation in watch.json even when a
// provider is no longer installed. Host and service IDs are separate domains.
struct Host: RawRepresentable, Hashable, Codable, Identifiable, ExpressibleByStringLiteral {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    var id: String { rawValue }
    static let codex: Self = "codex"
    static let desktop: Self = "desktop"
    static let cli: Self = "cli"
}
struct Service: RawRepresentable, Hashable, Codable, ExpressibleByStringLiteral {
    let rawValue: String
    init(rawValue: String) { self.rawValue = rawValue }
    init(stringLiteral value: String) { rawValue = value }
    static let codex: Self = "codex"
    static let google: Self = "google"
}
enum Phase: String, Codable {
    case active, quota, complete, stopped, waiting, failed, unknown
    func label(_ ui: Localizer) -> String { ui("phase." + rawValue) }
}

struct Session: Identifiable, Equatable {
    let host: Host
    let uuid: String
    var title: String
    var folder: String
    var time: Date
    var phase: Phase
    // revision identifies exactly one terminal event. input identifies its user turn.
    var revision: String
    var input: String
    var retryAt: Date?
    var account: String?
    var model: String?
    var manualEligible = false
    var id: String { host.rawValue + "/" + uuid }
    var event: String { id + "/" + revision }
    var shortID: String { String(uuid.prefix(8)) }
    func location(_ ui: Localizer) -> String { folder.isEmpty ? ui("session.local") : URL(fileURLWithPath: folder).lastPathComponent }
    func safeTitle(_ ui: Localizer) -> String {
        let clean = title.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? ui("session.untitled", ["id":shortID]) : String(clean.prefix(96))
    }
}

struct Inventory {
    var sessions: [Session] = []
    var issues: [Host: Message] = [:]
    // A missing client can block delivery without hiding readable sessions.
    var blockers: [Host: Message] = [:]
    var lastRead: Date?
    func find(_ key: String) -> Session? { sessions.first { $0.id == key } }
}

enum TimeTools {
    static func parse(_ s: String?) -> Date? {
        guard var s, !s.isEmpty else { return nil }
        if let n = Double(s) { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
        if s.count > 10 && s[s.index(s.startIndex, offsetBy: 10)] == " " {
            s = String(s.prefix(10)) + "T" + s.dropFirst(11)
        }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = f.date(from: s) { return date }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
    static func capture(_ pattern: String, in text: String) -> String? {
        guard let r = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = r.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }
    static func retry(_ error: String, from date: Date) -> Date? {
        let raw = error.replacingOccurrences(of: #"(?<=\d)(st|nd|rd|th)\b"#, with: "", options: [.regularExpression, .caseInsensitive])
        if let input = capture(#"try again at\s+([a-z]+ \d{1,2}, \d{4} \d{1,2}:\d{2} [ap]m)"#, in: raw) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "MMM d, yyyy h:mm a"
            if let time = f.date(from: input), time > date { return time }
        }
        if let clock = capture(#"try again at\s+(\d{1,2}:\d{2}\s*[ap]m)"#, in: raw) {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "h:mma"
            if let parsed = f.date(from: clock.replacingOccurrences(of: " ", with: "")) {
                let cal = Calendar.current
                let parts = cal.dateComponents([.hour, .minute], from: parsed)
                if let match = cal.nextDate(after: date, matching: parts, matchingPolicy: .nextTime),
                   match.timeIntervalSince(date) < 12 * 3600 { return match }
            }
        }
        if let iso = capture(#"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d+)?Z)"#, in: raw),
           let time = parse(iso), time > date { return time }
        if let span = capture(#"(?:try again in|reset(?:s)? in|retry in|available in|请在)\s*((?:\d+\s*(?:hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s|小时|分钟|秒)\s*(?:,|and)?\s*)+)"#, in: raw) {
            let hours = Double(capture(#"(\d+)\s*(?:h|小时)"#, in: span) ?? "") ?? 0
            let mins = Double(capture(#"(\d+)\s*(?:m|分钟)"#, in: span) ?? "") ?? 0
            let secs = Double(capture(#"(\d+)\s*(?:s|秒)"#, in: span) ?? "") ?? 0
            let total = hours * 3600 + mins * 60 + secs
            if total > 0 && total <= 604800 { return date.addingTimeInterval(total) }
        }
        return nil
    }
}

let continuationPrompt = "上次执行因额度限制中断。请先检查原任务的最新进度和完成条件。如已完成，或用户已取消、暂停或需要确认，请停止，不重复执行。否则只继续原任务中尚未完成的部分，沿用原有要求和权限，避免重复提交、发送或其他不可逆操作，完成后简要说明结果。"
