import Foundation

struct Preferences: Codable, Equatable {
    var automatic = Set(ProviderRegistry.builtIn.resumes.map(\.id))
    var stayAwake = true
    var hours = 12
    var dailyLimit = 3
    // Older installations have no route choice. Keep their active watches
    // and use the desktop for their next Codex handoff.
    var codexInApp: Bool?
    var language: String?
    var usesDesktop: Bool { codexInApp ?? true }
}
struct Watch: Identifiable, Codable, Equatable {
    let id: String
    let host: Host
    let input: String
    let enrolled: Date
    let automatic: Bool
    let errorConfirmed: Bool
    var event: String?
    var notBefore: Date?
    var offlineOnce: Bool
    var retryAfter: Date?
    var failures = 0
    var lastProblem: String?
    var lastIssue: Message?
}
struct Record: Identifiable, Codable, Equatable {
    var id = UUID()
    var date: Date
    var key: String?
    var title: String
    var message: Message?
    var problem = false
    func displayTitle(_ ui: Localizer) -> String { ui.render(message ?? .legacy(title)) }
}
struct Receipt: Codable, Equatable {
    var token: UUID
    var key: String
    var at: Date
    var state: String
    var manualError: Bool
}
struct Job {
    var session: Session
    var token: UUID
    var allowManual: Bool
    var expires: Date
    var fallback: Bool
    var inApp = true
}
enum Gate: Equatable {
    case holding(Message)
    case refresh
    case ready
    var text: Message {
        switch self {
        case .holding(let reason): return reason
        case .refresh: return "gate.refresh"
        case .ready: return "gate.ready"
        }
    }
}
enum Outcome {
    case notSent(Message)  // proven no input was submitted
    case accepted
    case desktopStarted
    case uncertain(Message) // never retry an ambiguous submission
}

/// Serialize submissions for an account, not the entire lifetime of each
/// coding session. In particular a managed turn may run for many hours.
struct DispatchState {
    // A standalone host has its own lane even if its ID matches a service.
    private enum Lane: Hashable { case usage(Service), host(Host) }
    private let providers: ProviderRegistry
    init(providers: ProviderRegistry = .builtIn) { self.providers = providers }
    private func lane(_ host: Host) -> Lane {
        if let service = providers.resume(for: host)?.usage { return .usage(service) }
        return .host(host)
    }
    private(set) var inflight = [String: Host]()
    private(set) var codexOwners = Set<String>()
    private var submitting = Set<String>()
    private var lastDispatch = [Lane: Date]()
    func canSubmit(_ item: Watch, now: Date) -> Bool {
        let key = lane(item.host)
        return providers.resume(for: item.host) != nil && inflight[item.id] == nil &&
            !submitting.contains { inflight[$0].map(lane) == key } &&
            now.timeIntervalSince(lastDispatch[key] ?? .distantPast) >= 30
    }
    mutating func start(_ id: String, host: Host, now: Date) {
        inflight[id] = host
        submitting.insert(id)
        lastDispatch[lane(host)] = now
    }
    mutating func received(_ id: String, outcome: Outcome) {
        submitting.remove(id)
        if case .accepted = outcome, inflight[id] == .codex { codexOwners.insert(id) }
    }
    @discardableResult mutating func finished(_ id: String) -> Bool {
        submitting.remove(id)
        inflight[id] = nil
        return codexOwners.remove(id) != nil
    }
}

struct Ledger: Codable, Equatable {
    var settings = Preferences()
    var start: Date?
    var end: Date?
    var watches: [String: Watch] = [:]
    var receipts: [String: Receipt] = [:]
    var ignored: [String: Date] = [:]
    var log: [Record] = []
    var armed: Bool { start != nil && end != nil }
    func running(_ now: Date) -> Bool {
        guard let start, let end else { return false }
        return start <= now && end > now
    }
    mutating func record(_ text: Message, _ key: String? = nil, problem: Bool = false, now: Date) {
        log.insert(Record(date: now, key: key, title: text.description, message: text, problem: problem), at: 0)
        if log.count > 150 { log.removeLast(log.count - 150) }
    }
    mutating func begin(_ prefs: Preferences, now: Date) {
        settings = prefs
        start = now
        end = now.addingTimeInterval(TimeInterval(max(1, min(72, prefs.hours))) * 3600)
        record(Message("log.started", ["hours": .literal(String(prefs.hours))]), now: now)
    }
    mutating func stop(at now: Date, timedOut: Bool = false) {
        if timedOut {
            for item in watches.values {
                guard let event = item.event, receipts[event] == nil else { continue }
                record("log.expiredTask", item.id, problem: true, now: now)
            }
        }
        start = nil
        end = nil
        watches.removeAll()
        record(timedOut ? "log.expired" : "log.stopped", now: now)
    }
    mutating func extend(now: Date) {
        guard running(now), let end else { return }
        let until = end.addingTimeInterval(6 * 3600)
        self.end = until
        record(Message("log.extended", ["time":.time(until,relativeTo:now)]), now: now)
    }
    func beyondEnd(_ item: Watch, session: Session, quota: Quota?, providers: ProviderRegistry = .builtIn) -> Date? {
        guard let end, session.phase == .quota, item.event == session.event,
              receipts[session.event] == nil else { return nil }
        let usage = providers.resume(for: item.host)?.usage.flatMap(providers.usage)
        let reset = quota.flatMap { usage?.applicableBuckets(in: $0, for: session).compactMap(\.nextReset).max() }
        return [session.retryAt, reset, item.notBefore, item.retryAfter].compactMap { $0 }.filter { $0 >= end }.max()
    }
    mutating func enroll(_ s: Session, auto: Bool, notBefore: Date? = nil, offline: Bool = false,
                         confirmed: Bool = false, now: Date) {
        guard running(now), watches[s.id] == nil, receipts[s.event] == nil,
              s.phase == .quota || (!auto && s.phase == .active) ||
                (!auto && confirmed && s.phase == .failed && s.manualEligible) else { return }
        watches[s.id] = Watch(id: s.id, host: s.host, input: s.input, enrolled: now,
                              automatic: auto, errorConfirmed: confirmed && s.phase == .failed,
                              event: s.phase == .active ? nil : s.event, notBefore: notBefore,
                              offlineOnce: !auto && offline && notBefore != nil)
        ignored[s.id + "/" + s.input] = nil
        if s.phase == .quota {
            recordInterruption(s, now:now)
        } else { record("log.selected", s.id, now: now) }
    }
    private mutating func recordInterruption(_ session: Session, now: Date) {
        guard let reset = session.retryAt else { record("log.quota", session.id, now:now); return }
        let late = reset >= (end ?? .distantFuture)
        record(Message(late ? "log.late" : "log.reset", ["time": .time(reset,relativeTo:now)]), session.id, problem:late, now:now)
    }
    mutating func dismiss(_ id: String, now: Date) {
        guard let w = watches.removeValue(forKey: id) else { return }
        ignored[id + "/" + w.input] = now
        record("log.removed", id, now: now)
    }
    mutating func reconcile(_ inventory: Inventory, now: Date, providers: ProviderRegistry = .builtIn) {
        guard armed else { return }
        guard running(now), let start else { stop(at: now, timedOut: true); return }
        // Keep receipt history across relaunches and pauses. Only old events
        // outside every possible auto-enrolment window may be pruned.
        receipts = receipts.filter { now.timeIntervalSince($0.value.at) < 30 * 86400 }
        ignored = ignored.filter { now.timeIntervalSince($0.value) < 7 * 86400 }
        for (key, item) in watches {
            // The desktop may be showing our pending queue entry. The
            // submitter owns reconciliation until it has checked its receipt.
            if let event = item.event, receipts[event]?.state == "reserved" { continue }
            // Missing integrations can return in a later build. Keep their
            // watches dormant until then or until the monitoring period ends.
            guard providers.resume(for: item.host) != nil, inventory.issues[item.host] == nil else { continue }
            guard let session = inventory.find(key) else {
                watches[key] = nil
                record("log.missing", key, now: now)
                continue
            }
            let matches = item.input == session.input && (item.event == nil || item.event == session.event)
            if matches && session.phase == .active && item.event == nil { continue }
            if matches && (session.phase == .quota || (item.errorConfirmed && session.phase == .failed && session.manualEligible)) {
                if item.event == nil && session.phase == .quota { recordInterruption(session, now:now) }
                watches[key]?.event = session.event
                continue
            }
            if session.phase == .unknown { continue }
            watches[key] = nil
            ignored[key + "/" + item.input] = now
            let message: Message
            switch session.phase {
            case .complete: message = "log.completed"
            case .stopped: message = "log.userStopped"
            case .waiting: message = "log.waiting"
            case .failed: message = "log.noQuota"
            default: message = "log.changed"
            }
            record(message, key, now: now)
        }
        for s in inventory.sessions where s.phase == .quota && settings.automatic.contains(s.host) {
            guard providers.resume(for: s.host) != nil, inventory.issues[s.host] == nil, s.time >= start, s.time <= now,
                  ignored[s.id + "/" + s.input] == nil, receipts[s.event] == nil else { continue }
            enroll(s, auto: true, now: now)
        }
    }
    func gate(_ item: Watch, inventory: Inventory, quota: Quota?, now: Date, providers: ProviderRegistry = .builtIn) -> Gate {
        guard running(now) else { return .holding("gate.paused") }
        guard let host = providers.resume(for: item.host), inventory.issues[item.host] == nil,
              let s = inventory.find(item.id), s.host == item.host else { return .holding("gate.unreadable") }
        guard s.phase != .active else { return .holding("gate.active") }
        guard s.input == item.input, s.event == item.event,
              s.phase == .quota || (item.errorConfirmed && s.phase == .failed && s.manualEligible),
              receipts[s.event] == nil else { return .holding("gate.changed") }
        let past = receipts.values.filter { $0.key == s.id && now.timeIntervalSince($0.at) < 86400 }
        if past.count >= settings.dailyLimit { return .holding("gate.daily") }
        if let reason = inventory.blockers[item.host] { return .holding(reason) }
        if let next = beyondEnd(item, session: s, quota: quota, providers: providers) {
            return .holding(Message("gate.late", ["time":.time(next,relativeTo:now)]))
        }
        if let retry = item.retryAfter, retry > now {
            let problem = item.lastIssue ?? item.lastProblem.map(Message.legacy) ?? "gate.preparation"
            return .holding(Message("gate.retry", ["reason": problem, "time":.time(retry,relativeTo:now)]))
        }
        let coolDown = past.map(\.at).max()?.addingTimeInterval(900)
        let earliest = [s.retryAt, item.notBefore, coolDown, s.time.addingTimeInterval(40), item.enrolled.addingTimeInterval(5)]
            .compactMap { $0 }.max()!
        if earliest > now { return .holding(Message("gate.earliest", ["time":.time(earliest,relativeTo:now,seconds:true)])) }
        guard let service = host.usage else {
            return host.readyWithoutUsage(s, now: now) ? .ready : .holding("gate.limited")
        }
        guard let usage = providers.usage(for: service) else { return .holding("error.usage") }
        guard let quota, quota.checked >= item.enrolled, quota.checked >= s.time,
              quota.checked <= now.addingTimeInterval(5) else { return .refresh }
        if let issue = quota.error {
            if item.offlineOnce && item.notBefore != nil && host.allowsOffline && quota.checked >= earliest &&
                now.timeIntervalSince(quota.checked) <= 60 { return .ready }
            if now.timeIntervalSince(quota.checked) > 120 { return .refresh }
            return .holding(Message("gate.unavailable", ["reason":issue]))
        }
        if let required = s.account, required != quota.account {
            return .holding("gate.account")
        }
        let buckets = usage.applicableBuckets(in: quota, for: s)
        guard !buckets.isEmpty else { return .holding("gate.missingModel") }
        if buckets.contains(where: { !$0.isAvailable }) {
            let reset = buckets.compactMap(\.nextReset).max()
            if let reset, reset > now {
                return .holding(Message("gate.reset", ["time":.time(reset,relativeTo:now)]))
            }
            if let reset, reset > quota.checked && now >= reset { return .refresh }
            if now.timeIntervalSince(quota.checked) >= 120 { return .refresh }
            return .holding("gate.limited")
        }
        // A successful query before the hold time cannot authorize a send.
        guard quota.checked >= earliest, now.timeIntervalSince(quota.checked) < 60 else { return .refresh }
        return .ready
    }
    mutating func reserve(_ item: Watch, inventory: Inventory, quota: Quota?, now: Date,
                          providers: ProviderRegistry = .builtIn) -> Job? {
        guard watches[item.id] == item, gate(item, inventory: inventory, quota: quota, now: now, providers: providers) == .ready,
              let session = inventory.find(item.id), let end else { return nil }
        let token = UUID()
        receipts[session.event] = Receipt(token: token, key: session.id, at: now, state: "reserved", manualError: item.errorConfirmed)
        record("log.reserved", session.id, now: now)
        return Job(session: session, token: token, allowManual: item.errorConfirmed, expires: end,
                   fallback: quota?.error != nil, inApp: settings.usesDesktop)
    }
    mutating func finish(_ job: Job, _ outcome: Outcome, now: Date) {
        let id = job.session.id, event = job.session.event
        guard receipts[event]?.token == job.token else { return }
        let same = watches[id]?.event == event
        switch outcome {
        case .notSent(let why):
            receipts[event] = nil
            if same, var w = watches[id] {
                w.failures += 1
                w.lastProblem = why.description
                w.lastIssue = why
                w.retryAfter = now.addingTimeInterval(min(900, 30 * pow(2, Double(min(w.failures, 5)))))
                watches[id] = w
            }
            record(Message("log.notSent", ["reason":why]), id, problem: true, now: now)
        case .desktopStarted:
            receipts[event]?.state = "sent"
            if same { watches[id] = nil }
            record("log.inApp", id, now: now)
        case .accepted:
            receipts[event]?.state = "sent"
            if same { watches[id] = nil }
            record("log.accepted", id, now: now)
        case .uncertain(let reason):
            receipts[event]?.state = "uncertain"
            if same { watches[id] = nil }
            record(Message("log.uncertain", ["reason":reason]), id, problem: true, now: now)
        }
    }
    mutating func recover(now: Date) {
        for (event, receipt) in receipts where receipt.state == "reserved" {
            receipts[event]?.state = "uncertain"
            if watches[receipt.key]?.event == event { watches[receipt.key] = nil }
            record("log.recovered", receipt.key, problem: true, now: now)
        }
    }
}
