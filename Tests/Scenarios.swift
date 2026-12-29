import Foundation
import SQLite3
import Darwin

enum TestFailure: Error { case failed(String) }

struct Suite {
    var count = 0
    let now = Date()
    let thread = "11111111-1111-4111-8111-111111111111"
    let turn = "22222222-2222-4222-8222-222222222222"
    var codexSession: Session {
        Session(host: .codex, uuid: thread, title: "演示任务", folder: "/tmp", time: now.addingTimeInterval(-90),
                phase: .quota, revision: turn, input: turn, account: "sample")
    }
    func inv(_ session: Session) -> Inventory {
        Inventory(sessions: [session], bridgeOnline: true, agyInstalled: true, codexInstalled: true, lastRead: now)
    }
    func allowance(_ short: Double = 1, _ week: Double = 1, checked: Date? = nil) -> Quota {
        let a = Window(fraction: short, reset: now.addingTimeInterval(500), short: true, name: "5 小时")
        let b = Window(fraction: week, reset: now.addingTimeInterval(6000), short: false, name: "本周")
        return Quota(checked: checked ?? now, buckets: [Bucket(id:"codex",title:"Codex",windows:[a,b])],account:"sample")
    }
    func startedArray(_ s: Session) -> Ledger {
        var ledger = Ledger()
        ledger.begin(Preferences(), now: now.addingTimeInterval(-1000))
        ledger.reconcile(inv(s), now: now.addingTimeInterval(-60))
        return ledger
    }
    mutating func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw TestFailure.failed(message) }
        count += 1
    }
    mutating func scheduling() throws {
        try simultaneousInterruptions()
        let session = codexSession, sample = inv(session)
        var l = startedArray(session)
        let entry = l.watches[session.id]!
        try expect(l.watches.count == 1, "automatic match")
        try expect(l.gate(entry, inventory: sample, quota: allowance(), now: now) == .ready, "fresh allowance")
        for q in [allowance(0,1), allowance(1,0), allowance(0,0), Quota.unavailable("offline", at: now)] {
            try expect(l.gate(entry, inventory: sample, quota: q, now: now) != .ready, "no use while blocked")
        }
        var wrong = allowance()
        wrong.account = "different"
        try expect(l.gate(entry, inventory: sample, quota: wrong, now: now) != .ready, "different account")
        var stop = allowance()
        stop.buckets[0].hardStop = true
        try expect(l.gate(entry, inventory: sample, quota: stop, now: now) != .ready, "hard quota")
        try expect(l.gate(entry, inventory: sample, quota: nil, now: now) == .refresh, "must fetch")
        try expect(l.gate(entry, inventory: sample, quota: allowance(1,1,checked:now.addingTimeInterval(-100)), now:now) == .refresh, "stale")
        var old = session
        old.time = now.addingTimeInterval(-6000)
        try expect(startedArray(old).watches.isEmpty, "skip historical block")
        for p in [Phase.complete,.active,.stopped,.unknown,.failed,.waiting] {
            var changed = session
            changed.phase = p
            try expect(startedArray(changed).watches.isEmpty, "do not auto-watch \(p)")
            var queued = l
            queued.reconcile(inv(changed), now: now)
            try expect(queued.reserve(entry, inventory: inv(changed), quota: allowance(), now: now) == nil,
                       "late phase change \(p)")
        }
        var moved = session
        moved.input = "new"
        moved.revision = "new"
        moved.phase = .active
        var user = l
        user.reconcile(inv(moved), now:now)
        try expect(user.watches.isEmpty, "manual takeover")
        var manual = Ledger()
        var prefs = Preferences()
        prefs.automatic = []
        manual.begin(prefs, now:now.addingTimeInterval(-500))
        manual.reconcile(sample, now:now)
        try expect(manual.watches.isEmpty, "auto disabled")
        manual.enroll(moved, auto:false, now:now)
        try expect(manual.watches.count == 1, "manual running selection")
        moved.phase = .complete
        manual.reconcile(inv(moved),now:now)
        try expect(manual.watches.isEmpty, "manual completes without a message")
        moved.phase = .active
        manual.enroll(moved, auto:false, now:now.addingTimeInterval(-100))
        moved.phase = .quota
        manual.reconcile(inv(moved),now:now)
        try expect(manual.watches[moved.id]?.event == moved.event, "track same input into quota state")
        var delayed = Ledger()
        delayed.begin(prefs, now:now.addingTimeInterval(-300))
        delayed.enroll(session, auto:false, notBefore:now.addingTimeInterval(200),now:now.addingTimeInterval(-80))
        let planned = delayed.watches[session.id]!
        try expect(delayed.gate(planned,inventory:sample,quota:allowance(),now:now) != .ready,"scheduled waiting")
        let then = now.addingTimeInterval(201)
        try expect(delayed.gate(planned,inventory:sample,quota:allowance(checked:then),now:then) == .ready,"scheduled wake")
        var d = l
        d.dismiss(session.id,now:now)
        d.reconcile(sample,now:now)
        try expect(d.watches.isEmpty,"no re-adding a removed watch")
        let job = l.reserve(entry,inventory:sample,quota:allowance(),now:now)!
        try expect(l.reserve(entry,inventory:sample,quota:allowance(),now:now) == nil, "double reservation blocked")
        var interrupted = try JSONDecoder().decode(Ledger.self,from:JSONEncoder().encode(l))
        interrupted.recover(now:now)
        interrupted.reconcile(sample,now:now)
        try expect(interrupted.watches.isEmpty && interrupted.receipts[session.event]?.state == "uncertain", "restart mid-delivery")
        var safe = l
        safe.finish(job,.notSent("busy"),now:now)
        try expect(safe.watches[session.id]?.retryAfter != nil && safe.receipts.isEmpty, "known no send retry")
        var unsure = l
        unsure.finish(job,.uncertain("timeout"),now:now)
        unsure.reconcile(sample,now:now)
        try expect(unsure.watches.isEmpty && unsure.receipts.count == 1, "ambiguous not retried")
        l.finish(job,.accepted,now:now)
        l.reconcile(sample,now:now)
        try expect(l.watches.isEmpty && l.receipts[session.event]?.state == "sent", "accepted once only")
        var quota2 = session
        quota2.revision = "next"
        quota2.input = "next"
        l.reconcile(inv(quota2),now:now)
        let next = l.watches[quota2.id]!
        try expect(l.gate(next,inventory:inv(quota2),quota:allowance(),now:now.addingTimeInterval(50)) != .ready, "cooldown")
        l.settings.dailyLimit = 1
        let future = now.addingTimeInterval(3600)
        try expect(l.gate(next,inventory:inv(quota2),quota:allowance(checked:future),now:future) != .ready, "daily limit")
        l.reconcile(sample,now:now.addingTimeInterval(86400))
        try expect(!l.armed && l.watches.isEmpty,"expiry")
        var g = Session(host: .desktop, uuid: session.uuid, title: "测试", folder: "",
                        time:session.time, phase:.quota, revision:"12-15", input:"12")
        var gi = inv(g)
        let gl = startedArray(g)
        gi.bridgeOnline = false
        try expect(gl.gate(gl.watches[g.id]!,inventory:gi,quota:allowance(),now:now) != .ready,"bridge missing")
        g.phase = .failed
        g.manualEligible = true
        var review = startedArray(g)
        review.enroll(g,auto:false,confirmed:false,now:now)
        try expect(review.watches.isEmpty, "manual confirmation required")
        review.enroll(g,auto:false,notBefore:now.addingTimeInterval(-250),offline:true,confirmed:true,now:now.addingTimeInterval(-180))
        let w = review.watches[g.id]!
        try expect(review.gate(w,inventory:inv(g),quota:.unavailable("offline",at:now),now:now) == .ready,"explicit one-off")
        try expect(review.gate(w,inventory:inv(g),quota:allowance(0,1),now:now) != .ready,"manual does not override known limit")
    }

    mutating func simultaneousInterruptions() throws {
        var model = codexSession
        model.retryAt = now.addingTimeInterval(720)
        var script = Session(host:.codex, uuid:"33333333-3333-4333-8333-333333333333",
                             title:"Script", folder:"/tmp", time:now.addingTimeInterval(-360),
                             phase:.active, revision:"B", input:"B")
        var plan = Ledger()
        plan.begin(Preferences(hours:24), now:now.addingTimeInterval(-86400 + 360))
        plan.enroll(script, auto:false, now:now.addingTimeInterval(-300))
        script.phase = .quota
        script.retryAt = model.retryAt
        var snapshot = inv(model)
        snapshot.sessions.append(script)
        plan.reconcile(snapshot,now:now)
        try expect(plan.watches.count == 2, "manual and automatic interruptions can wait together")
        let first = plan.watches[model.id]!, second = plan.watches[script.id]!
        try expect(plan.beyondEnd(first,session:model,quota:nil) == model.retryAt &&
                   plan.beyondEnd(second,session:script,quota:nil) == script.retryAt, "warn when 14:58 is past a 14:52 deadline")
        var expired = plan
        expired.reconcile(snapshot,now:now.addingTimeInterval(361))
        try expect(!expired.armed && expired.watches.isEmpty &&
                   Set(expired.log.filter(\.problem).compactMap(\.key)) == [model.id,script.id], "strict expiry records both unsent turns")
        expired.extend(now:now.addingTimeInterval(362))
        try expect(!expired.armed,"expired plan cannot reactivate by extending")
        plan.extend(now:now)
        try expect(plan.beyondEnd(first,session:model,quota:nil) == nil && plan.watches.count == 2, "manual extension keeps both watches")
        let reset = now.addingTimeInterval(730)
        let q = allowance(checked:reset)
        try expect(plan.gate(first,inventory:snapshot,quota:q,now:reset) == .ready &&
                   plan.gate(second,inventory:snapshot,quota:q,now:reset) == .ready, "both can proceed with a fresh quota")
        var lane = DispatchState()
        lane.start(first.id,host:.codex,now:reset)
        let later = reset.addingTimeInterval(40)
        try expect(!lane.canSubmit(second,now:later), "serialize unconfirmed submissions")
        lane.received(first.id,outcome:.accepted)
        try expect(!lane.canSubmit(first,now:later) && !lane.canSubmit(second,now:reset), "no duplicate or initial burst")
        try expect(lane.canSubmit(second,now:later), "long running first turn does not monopolize Codex")
        lane.start(second.id,host:.codex,now:later)
        lane.received(second.id,outcome:.notSent("busy"))
        lane.finished(second.id)
        try expect(lane.canSubmit(second,now:later.addingTimeInterval(60)), "second can retry before first completes")
        lane.start(second.id,host:.codex,now:later.addingTimeInterval(60))
        lane.received(second.id,outcome:.desktopStarted)
        try expect(!lane.finished(second.id) && lane.codexOwners == [model.id], "desktop receipt never claims ownership")
        try expect(lane.finished(first.id) && lane.codexOwners.isEmpty, "managed ownership clears separately")
    }

    mutating func parsing() throws {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        let t = f.date(from:"2026-12-26 10:40")!
        let d = TimeTools.retry("You’ve hit your usage limit. Please try again at 2:35 PM.",from:t)
        try expect(d == f.date(from:"2026-12-26 14:35"), "time only")
        try expect(TimeTools.retry("try again at Dec 27th, 2026 3:39 AM.",from:t) == f.date(from:"2026-12-27 03:39"), "dated")
        try expect(TimeTools.retry("try again at 12:30 AM",from:f.date(from:"2026-12-26 23:50")!) == f.date(from:"2026-12-27 00:30"), "midnight")
        try expect(TimeTools.retry("quota resets in 2 hours 14 minutes",from:t) == t.addingTimeInterval(8040), "duration")
        try expect(TimeTools.parse("2026-12-25 06:50:08.082123+00:00") != nil, "Antigravity SQLite time")
        try expect(Classification.codex(status:"completed",error:["codexErrorInfo":"usageLimitExceeded"]) == .complete, "completed wins")
        for err in ["rateLimitExceeded","apiKeySpendLimitExceeded","unauthorized","serverOverloaded","sessionBudgetExceeded"] {
            try expect(Classification.codex(status:"failed",error:["codexErrorInfo":err]) == .failed,"exclude \(err)")
        }
        try expect(Classification.googleError("RESOURCE_EXHAUSTED: Model quota limit reached") == .quota, "quota message")
        for error in ["429", "RESOURCE_EXHAUSTED", "permission denied. quota exceeded", "cancelled by user", "bad gateway"] {
            try expect(Classification.googleError(error) != .quota, "not a quota signal")
        }
        let a: JSON = ["primary": ["usedPercent":100, "windowDurationMins":300,"resetsAt":1800000000],
                       "secondary":["usedPercent":10, "windowDurationMins":10080]]
        let q = try Quotas.codex(["rateLimitsByLimitId":["codex":a], "accountId":"sample"])
        try expect(q.buckets.first?.primary?.exhausted == true && q.buckets[0].secondary?.percent == 90,"Codex dual windows")
        let b: JSON = ["window":"weekly", "remaining_fraction":0.98, "reset_time":"2026-12-29T02:04:48Z"]
        let c: JSON = ["window":"5h","remaining_fraction":0.0]
        let group: JSON = ["name":"Gemini Models","buckets":[b,c]]
        let g = try Quotas.google(["status":"SUCCESS","command":["name":"usage","data":["groups":[group]]] as JSON])
        try expect(g.buckets[0].primary?.exhausted == true && g.buckets[0].secondary?.percent == 98, "Google weekly and 5h")
        try expect(g.buckets[0].displayWindows.map(\.percent) == [0, 98], "5h sorts first even when exhausted")
        try expect((try? Quotas.google(["status":"SUCCESS"])) == nil, "unknown usage isn't zero")
        try quotaDisplay()
    }

    mutating func quotaDisplay() throws {
        let week: JSON = ["usedPercent":3, "windowDurationMins":10080]
        let short: JSON = ["usedPercent":0, "windowDurationMins":300]
        let day: JSON = ["usedPercent":30, "windowDurationMins":1440]
        let weekly = try Quotas.codex(["rateLimits":["secondary":week]]).buckets[0]
        try expect(weekly.displayWindows == weekly.windows && weekly.secondary == nil &&
                   weekly.primary?.name == "usage.week", "weekly-only quota displays a single weekly ring")
        let full = try Quotas.codex(["rateLimits":["primary":short]]).buckets[0]
        try expect(full.displayWindows.map(\.percent) == [100] && !full.isUnlimited, "100% is a full short window")
        let other = try Quotas.codex(["rateLimits":["primary":day, "secondary":week]]).buckets[0]
        try expect(other.displayWindows.map(\.percent) == [70, 97], "two non-5h windows remain distinct")
        var mixed = Bucket(id:"mixed",title:"Mixed",windows:full.windows + weekly.windows)
        let firstReset = now.addingTimeInterval(60)
        let secondReset = now.addingTimeInterval(120)
        mixed.windows[0].reset = firstReset
        mixed.windows[1].fraction = 0
        try expect(mixed.displayWindows.map(\.reset) == [firstReset, nil], "weekly reset stays unknown")
        try expect(mixed.nextReset == nil, "available window does not authorize the exhausted window")
        mixed.windows[1].reset = secondReset
        mixed.windows.reverse()
        try expect(mixed.displayWindows.map(\.reset) == [firstReset, secondReset], "sort rings with their own reset times")
        try expect(mixed.nextReset == secondReset, "scheduler waits for the exhausted week")
        mixed.windows[1].fraction = 0
        try expect(mixed.nextReset == secondReset, "scheduler uses the last exhausted reset")
        mixed.windows[1].reset = nil
        try expect(mixed.displayWindows.map(\.reset) == [nil, secondReset], "short window never borrows the weekly reset")
        let badGroup: JSON = ["name":"Gemini Models", "buckets":[["window":"weekly"]]]
        let invalid: JSON = ["status":"SUCCESS", "command":["name":"usage","data":["groups":[badGroup]]] as JSON]
        try expect((try? Quotas.google(invalid)) == nil, "missing fraction is a read error")
        let credits: JSON = ["credits":["unlimited":true], "individualLimit":["limit":"unlimited"]]
        try expect((try? Quotas.codex(["rateLimits":credits])) == nil, "unlimited spend cap is not unlimited usage")
        var empty = Bucket(id:"test",title:"Test",windows:[])
        try expect(empty.displayWindows.isEmpty && !empty.isUnlimited && !empty.isAvailable, "no windows means unknown")
        empty.reportsUnlimited = true
        try expect(empty.isUnlimited && !empty.isAvailable, "unlimited display alone cannot authorize a resume")
        empty.hardStop = true
        try expect(!empty.isUnlimited, "hard stop overrides unlimited display")
        empty.hardStop = false
        empty.windows = weekly.windows
        try expect(!empty.isUnlimited, "reported windows take precedence")
    }
}

