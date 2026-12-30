import Foundation

private struct FixtureUsage: UsageProvider {
    let id: Service
    let name = "Fixture"
    let quota: Quota?
    func fetchUsage(paths: Paths) throws -> Quota {
        guard let quota else { throw RelayError("error.usageFormat") }
        return quota
    }
    func applicableBuckets(in quota: Quota, for session: Session) -> [Bucket] {
        quota.buckets.filter { $0.id == session.model }
    }
}

private struct FixtureResume: ResumeProvider {
    let session: Session
    let usage: Service?
    var issue: Message?
    var onLookup: (@Sendable (Paths) throws -> Void)?
    var id: Host { session.host }
    let name = "Fixture client"
    func blocker(paths: Paths) -> Message? { issue }
    func sessions(paths: Paths, only: String?) throws -> [Session] {
        if only != nil { try onLookup?(paths) }
        return only == nil || only == session.uuid ? [session] : []
    }
    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        try context.beginSubmission()
        context.report(.accepted)
        return nil
    }
}

private struct TimedResume: ResumeProvider {
    let session: Session
    let usage: Service? = nil
    var id: Host { session.host }
    let name = "Timed client"
    func readyWithoutUsage(_ session: Session, now: Date) -> Bool {
        guard let reset = session.retryAt else { return false }
        return reset <= now
    }
    func sessions(paths: Paths, only: String?) throws -> [Session] {
        only == nil || only == session.uuid ? [session] : []
    }
    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        try context.beginSubmission()
        throw RelayError("error.noReceipt")
    }
}

extension Suite {
    mutating func providers() async throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("NightRelayProviders-\(UUID())")
        defer { try? FileManager.default.removeItem(at: temp) }
        let paths = Paths(home: temp, programs: [:])
        let store = Store(paths: paths)
        try paths.prepare()
        let exe = Bundle.main.executableURL!
        let builtIn = UsageReader(paths: Paths(home: temp, programs: [.codex: exe, .google: exe]))
        let codex = await builtIn.fetch(.codex)
        let google = await builtIn.fetch(.google)
        try expect(codex.account == "sample" && codex.buckets.first?.primary?.percent == 95,
                   "registered Codex reader runs account/rateLimits/read")
        try expect(google.buckets.first?.primary?.percent == 33, "registered Antigravity reader runs usage --json")
        let start = now.addingTimeInterval(-300), scanned = now.addingTimeInterval(-30)
        let other = Window(fraction: 0, reset: now.addingTimeInterval(86400), short: false, name: "usage.week")
        let quota = Quota(checked: now, buckets: [
            Bucket(id: "other", title: "Other", windows: [other]),
            Bucket(id: "main", title: "Main", windows: [Window(fraction: 0.5, short: true, name: "usage.short")])
        ])
        let meter = FixtureUsage(id: "fixture", quota: quota)
        let broken = FixtureUsage(id: "broken", quota: nil)
        var invalid = quota
        invalid.buckets[1].windows[0].fraction = .nan
        let malformed = FixtureUsage(id: "invalid", quota: invalid)
        let usageOnly = try ProviderRegistry(usages: [meter, broken, malformed])
        let reader = UsageReader(paths: paths, providers: usageOnly)
        try expect(await reader.fetch(meter.id) == quota && usageOnly.resumes.isEmpty, "usage without a resume host")
        try expect(await reader.fetch(broken.id).error == "error.usageFormat", "preserve provider errors")
        try expect(await reader.fetch(malformed.id).error == "error.usageFormat", "invalid fraction is never available")
        try expect(await reader.fetch(.codex).error != nil && usageOnly.usage(for: .codex) == nil, "no implicit built-in fallback")
        try expect((try? ProviderRegistry(usages: [meter, meter])) == nil, "reject duplicate usage IDs")
        try expect((try? ProviderRegistry(usages: [FixtureUsage(id: "bad/key", quota: nil)])) == nil, "reject ambiguous IDs")

        func session(_ host: Host) -> Session {
            Session(host: host, uuid: "chat-17", title: "Fixture", folder: temp.path, time: start.addingTimeInterval(20),
                    phase: .quota, revision: "r1", input: "i1", retryAt: scanned, model: "main")
        }
        let a = FixtureResume(session: session("fixture-a"), usage: meter.id)
        let b = FixtureResume(session: session("fixture-b"), usage: meter.id)
        try expect((try? ProviderRegistry(resumes: [a])) == nil, "missing usage dependency fails closed")
        try expect((try? ProviderRegistry(usages: [meter], resumes: [a, a])) == nil, "reject duplicate hosts")
        let shared = try ProviderRegistry(usages: [meter], resumes: [a, b])
        try expect(try store.read(providers: shared).settings.automatic == [a.id, b.id], "defaults follow registered hosts")
        let inventory = Scanner(paths: paths, providers: shared).load()
        var plan = Ledger()
        plan.begin(Preferences(automatic: [a.id, b.id]), now: start)
        plan.reconcile(inventory, now: scanned, providers: shared)
        guard let first = plan.watches[a.session.id], let second = plan.watches[b.session.id] else {
            throw TestFailure.failed("discover distinct hosts with matching non-UUID session IDs")
        }
        var lane = DispatchState(providers: shared)
        lane.start(first.id, host: a.id, now: scanned)
        try expect(!lane.canSubmit(second, now: now), "serialize unconfirmed submissions across shared usage")
        try expect(plan.gate(first, inventory: inventory, quota: nil, now: now, providers: shared) == .refresh,
                   "bound provider requires fresh usage")
        try expect(plan.gate(first, inventory: inventory, quota: quota, now: now, providers: usageOnly) != .ready,
                   "removed host cannot run")
        var dormant = plan
        dormant.reconcile(Inventory(), now: now, providers: usageOnly)
        try expect(dormant.watches == plan.watches, "temporary removal keeps saved watches dormant")
        var blocked = a
        blocked.issue = "gate.connect"
        let offline = try ProviderRegistry(usages: [meter], resumes: [blocked])
        let blockedInventory = Scanner(paths: paths, providers: offline).load()
        try expect(plan.gate(first, inventory: blockedInventory, quota: quota, now: now, providers: offline)
                   == .holding("gate.connect"), "provider can block handoff without hiding its sessions")
        try expect(plan.beyondEnd(first, session: a.session, quota: quota, providers: shared) == nil,
                   "unrelated group does not delay the task")
        guard let job = plan.reserve(first, inventory: inventory, quota: quota, now: now, providers: shared) else {
            throw TestFailure.failed("custom model selection should permit the main group")
        }
        try store.write(plan)
        try expect(try store.read() == plan, "custom IDs survive persisted preferences, watches and receipts")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: paths.ledger)) as? JSON
        let records = saved?["watches"] as? [String: JSON]
        try expect(records?[first.id]?["host"] as? String == a.id.rawValue, "legacy sidecar sees string host IDs")
        func rejected(_ provider: FixtureResume) throws -> Bool {
            let changed = try ProviderRegistry(usages: [meter], resumes: [provider])
            var reply: Outcome?
            Runner(paths: paths, providers: changed).execute(job) { reply = $0 } done: { _ in }
            if case .notSent = reply { return true }
            return false
        }
        try expect(try rejected(blocked), "client availability rechecked before submission")
        var switched = a.session
        switched.model = "other"
        try expect(try rejected(FixtureResume(session: switched, usage: meter.id)), "model changed since reservation")
        var delayed = a.session
        delayed.retryAt = now.addingTimeInterval(600)
        try expect(try rejected(FixtureResume(session: delayed, usage: meter.id)), "reset postponed since reservation")
        var cancel = a
        cancel.onLookup = { paths in
            let storage = Store(paths: paths)
            var state = try storage.read()
            state.dismiss(first.id, now: Date())
            try storage.write(state)
        }
        let cancelRegistry = try ProviderRegistry(usages: [meter], resumes: [cancel])
        let checked = try? Check(paths: paths, providers: cancelRegistry).stillValid(job)
        try expect(checked == nil, "cancellation during a slow lookup invalidates the handoff")
        try store.write(plan)
        let runner = Runner(paths: paths, providers: shared)
        var outcomes: [Outcome] = []
        var completions: [Message?] = []
        runner.execute(job) { outcomes.append($0) } done: { completions.append($0) }
        guard case .accepted? = outcomes.first else { throw TestFailure.failed("dispatch custom resume host") }
        try expect(outcomes.count == 1 && completions == [nil], "single receipt and completion")
        plan.finish(job, .accepted, now: now)
        try store.write(plan)
        runner.execute(job) { outcomes.append($0) } done: { completions.append($0) }
        guard case .notSent? = outcomes.last else { throw TestFailure.failed("reject consumed custom job") }
        try expect(outcomes.count == 2 && completions.count == 2, "rejected replay completes once")

        let standalone = TimedResume(session: session("standalone"))
        let timed = try ProviderRegistry(resumes: [standalone])
        let passive = try ProviderRegistry(resumes: [FixtureResume(session: standalone.session, usage: nil)])
        let snapshot = Scanner(paths: paths, providers: timed).load()
        var independent = Ledger()
        independent.begin(Preferences(automatic: [standalone.id]), now: start)
        independent.reconcile(snapshot, now: scanned, providers: timed)
        guard let watch = independent.watches[standalone.session.id] else { throw TestFailure.failed("resume-only scan") }
        try expect(independent.gate(watch, inventory: snapshot, quota: nil, now: now, providers: passive) != .ready,
                   "a nil usage binding alone cannot authorize submission")
        guard let timedJob = independent.reserve(watch, inventory: snapshot, quota: nil, now: now, providers: timed) else {
            throw TestFailure.failed("explicit independent readiness")
        }
        try store.write(independent)
        var replies: [Outcome] = []
        Runner(paths: paths, providers: timed).execute(timedJob) { replies.append($0) } done: { _ in }
        guard case .uncertain? = replies.first else { throw TestFailure.failed("post-submission error is ambiguous") }
        independent.finish(timedJob, replies[0], now: now)
        independent.reconcile(snapshot, now: now, providers: timed)
        try expect(replies.count == 1 && independent.watches.isEmpty, "no replay of lost standalone receipt")
    }
}
