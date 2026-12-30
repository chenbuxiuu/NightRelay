import AppKit
import SwiftUI
import IOKit.pwr_mgt

final class WakeGuard {
    private var assertion: IOPMAssertionID = 0
    var active: Bool { assertion != 0 }
    func apply(_ on: Bool, reason: String = "NightRelay") {
        if on && !active {
            var id: IOPMAssertionID = 0
            let rc = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                                                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                reason as CFString, &id)
            if rc == kIOReturnSuccess { assertion = id }
        } else if !on && active {
            IOPMAssertionRelease(assertion)
            assertion = 0
        }
    }
    deinit { apply(false) }
}

@MainActor
final class Controller: ObservableObject {
    let paths: Paths
    let providers: ProviderRegistry
    private let store: Store
    private var lock: SingleInstance?
    private var wake = WakeGuard()
    private var timer: Timer?
    @Published private(set) var ledger = Ledger()
    @Published private(set) var languages: LanguageCatalog
    var ui: Localizer { languages.selected(ledger.settings.language) }
    @Published private(set) var inventory = Inventory()
    @Published private(set) var quotas = [Service: Quota]()
    @Published private(set) var fetching = Set<Service>()
    private var lastFetch = [Service: Date]()
    @Published private var dispatch: DispatchState
    var inflight: [String: Host] { dispatch.inflight }
    var codexOwners: Set<String> { dispatch.codexOwners }
    @Published private(set) var scanning = false
    @Published var now = Date()
    @Published var fatal: Message?
    @Published var warning: Message?
    @Published var connectorInstalled = false
    var onState: (() -> Void)?
    var awake: Bool { wake.active }
    var bridgeOnline: Bool {
        providers.resume(for: .desktop) != nil && inventory.lastRead != nil && inventory.blockers[.desktop] == nil
    }
    var watching: Bool { ledger.running(now) && fatal == nil }
    var total: Int { ledger.watches.count }
    var access: [Session] { inventory.sessions.filter { $0.phase == .quota || $0.phase == .active || $0.manualEligible } }
    var autoTitle: String {
        if !codexOwners.isEmpty {
            return ui(codexOwners.count == 1 ? "status.managed.one" : "status.managed.other", ["count":String(codexOwners.count)])
        }
        if !watching { return ui("status.off") }
        if total > 0 { return ui(total == 1 ? "status.watching.one" : "status.watching.other", ["count":String(total)]) }
        return ui("status.listening")
    }
    var handoffs = Set<String>()
    var deadlineWarning: String? {
        guard watching, let end = ledger.end else { return nil }
        let later = ledger.watches.values.compactMap { item -> Date? in
            guard let s = inventory.find(item.id) else { return nil }
            return ledger.beyondEnd(item, session: s, quota: quota(for: item), providers: providers)
        }
        guard let first = later.min() else { return nil }
        return ui(later.count == 1 ? "status.deadline.one" : "status.deadline.other",
                  ["end":ui.time(end,relativeTo:now), "count":String(later.count), "next":ui.time(first,relativeTo:now)])
    }
    private var lastClock: Date?
    init(paths: Paths = Paths(), providers: ProviderRegistry = .builtIn) {
        self.paths = paths
        self.providers = providers
        self.dispatch = DispatchState(providers: providers)
        self.store = Store(paths: paths)
        self.languages = LanguageCatalog.bundled.addingFiles(in: paths.languages)
        connectorInstalled = Connector.installed(paths)
        do {
            lock = try SingleInstance(paths: paths)
            var saved = try store.read(providers: providers)
            let previous = saved
            saved.recover(now: Date())
            if saved.armed && !saved.running(Date()) { saved.stop(at: Date(), timedOut: true) }
            if previous != saved { try store.write(saved) }
            ledger = saved
            keepAwake()
        } catch {
            fatal = (error as? RelayError)?.message ?? "error.readState"
        }
    }
    func launch() {
        guard fatal == nil, timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    private func keepAwake() {
        wake.apply(ledger.settings.stayAwake && (watching || !handoffs.isEmpty), reason: ui("app.awake"))
    }
    func reloadLanguages() {
        let updated = LanguageCatalog.bundled.addingFiles(in: paths.languages)
        if updated != languages {
            languages = updated
            onState?()
        }
    }
    func openLanguagesFolder() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.languages, withIntermediateDirectories: true)
        let example = paths.languages.appendingPathComponent("en.json.example")
        if !fm.fileExists(atPath: example.path) {
            try fm.copyItem(at: LanguageCatalog.bundledDirectory.appendingPathComponent("en.json"), to: example)
        }
        guard NSWorkspace.shared.open(paths.languages) else { throw RelayError("language.openError") }
    }
    @discardableResult private func commit(_ next: Ledger) -> Bool {
        guard fatal == nil else { return false }
        if next == ledger { return true }
        do {
            try store.write(next)
            ledger = next
            keepAwake()
            onState?()
            return true
        } catch {
            fatal = "error.writeState"
            wake.apply(false)
            return false
        }
    }
    func begin(_ prefs: Preferences) {
        now = Date()
        var next = ledger
        next.begin(prefs, now: now)
        if commit(next) { refresh() }
    }
    func end() {
        var next = ledger
        next.stop(at: Date())
        _ = commit(next)
    }
    func extend() {
        var next = ledger
        next.extend(now: Date())
        if commit(next) { scan() }
    }
    func save(_ settings: Preferences) {
        var next = ledger
        var previous = ledger.settings
        previous.language = settings.language
        if previous == settings {
            // Switching the interface language does not rescan tasks, alter
            // the monitoring deadline or refresh either provider's quota.
            next.settings = settings
            commit(next)
            return
        }
        if watching {
            let disabled = next.settings.automatic.subtracting(settings.automatic)
            for item in next.watches.values where item.automatic && disabled.contains(item.host) {
                next.dismiss(item.id, now: Date())
            }
            if settings.hours != next.settings.hours {
                next.end = Date().addingTimeInterval(TimeInterval(settings.hours * 3600))
            }
        }
        next.settings = settings
        if commit(next) { scan() }
    }
    func exclude(_ id: String) {
        var next = ledger
        next.dismiss(id, now: Date())
        _ = commit(next)
    }
    func watch(_ session: Session, at earliest: Date?, offline: Bool, confirmed: Bool, hours: Int) {
        now = Date()
        guard let current = inventory.find(session.id), current.input == session.input,
              current.phase == session.phase, current.event == session.event else {
            warning = "error.reselect"
            return
        }
        var next = ledger
        if !watching {
            var prefs = next.settings
            prefs.automatic = []
            prefs.hours = hours
            next.begin(prefs, now: now)
        }
        if let earliest, let end = next.end, earliest >= end {
            warning = "error.afterEnd"
            return
        }
        next.enroll(session, auto: false, notBefore: earliest, offline: offline, confirmed: confirmed, now: now)
        guard next.watches[session.id] != nil else {
            warning = "error.handled"
            return
        }
        if commit(next) { refresh() }
    }
    private func quota(for watch: Watch) -> Quota? {
        guard let service = providers.resume(for: watch.host)?.usage else { return nil }
        return quotas[service]
    }
    func gate(_ w: Watch) -> Gate {
        ledger.gate(w, inventory: inventory, quota: quota(for: w), now: now, providers: providers)
    }
    @discardableResult func installConnector() -> Bool {
        do {
            guard let base = Bundle.main.executableURL?.deletingLastPathComponent().deletingLastPathComponent() else {
                throw RelayError("error.useBundle")
            }
            try Connector.install(paths, from: base.appendingPathComponent("Helpers/RelayBridge"), ui:ui)
            connectorInstalled = true
            scan()
            return true
        } catch {
            warning = (error as? RelayError)?.message ?? .literal(error.localizedDescription)
            return false
        }
    }
    func refresh() {
        now = Date()
        scan()
        for provider in providers.usages { fetch(provider.id) }
    }
    func tick() {
        now = Date()
        if let lastClock, lastClock.timeIntervalSince(now) > 120 {
            quotas = [:]
            lastFetch = [:]
        }
        lastClock = now
        if ledger.armed && !watching && fatal == nil {
            var next = ledger
            next.stop(at: now, timedOut: true)
            commit(next)
        }
        guard fatal == nil, watching || !inflight.isEmpty || NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) else { return }
        scan()
        for provider in providers.usages where shouldFetch(provider.id) { fetch(provider.id) }
    }
    private func shouldFetch(_ service: Service) -> Bool {
        guard let q = quotas[service] else { return true }
        let age = now.timeIntervalSince(q.checked)
        if q.error != nil { return age >= (watching ? 120 : 300) }
        if q.buckets.flatMap(\.windows).compactMap(\.reset).contains(where: { $0 > q.checked && $0 <= now }) { return true }
        return age >= (watching ? 300 : 600)
    }
    private func scan() {
        guard !scanning, fatal == nil else { return }
        scanning = true
        let paths = paths, providers = providers
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let result = Scanner(paths: paths, providers: providers).load()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.inventory = result
                self.connectorInstalled = Connector.installed(paths)
                self.scanning = false
                self.evaluate()
            }
        }
    }
    func fetch(_ service: Service) {
        guard providers.usage(for: service) != nil, !fetching.contains(service), fatal == nil else { return }
        fetching.insert(service)
        let reader = UsageReader(paths: paths, providers: providers)
        Task(priority: .utility) { [weak self] in
            let quota = await reader.fetch(service)
            guard let self else { return }
            self.quotas[service] = quota
            self.lastFetch[service] = Date()
            self.fetching.remove(service)
            if self.watching { self.scan() }
        }
    }
    private func evaluate() {
        now = Date()
        guard ledger.armed, fatal == nil else { return }
        var next = ledger
        next.reconcile(inventory, now: now, providers: providers)
        guard commit(next), watching else { return }
        for w in ledger.watches.values.sorted(by: { $0.enrolled < $1.enrolled }) {
            guard dispatch.canSubmit(w, now: now) else { continue }
            let service = providers.resume(for: w.host)?.usage
            if let service, fetching.contains(service) { continue }
            switch gate(w) {
            case .refresh:
                // If a provider returns a cached reading, wait for a later
                // scan instead of immediately repeating fetch → scan → fetch.
                if let service, now.timeIntervalSince(lastFetch[service] ?? .distantPast) >= 5 {
                    fetch(service)
                }
            case .holding: continue
            case .ready:
                var reserved = ledger
                guard let job = reserved.reserve(w, inventory: inventory, quota: quota(for: w), now: now, providers: providers),
                      commit(reserved) else { continue }
                run(job)
            }
        }
    }
    private func run(_ job: Job) {
        let key = job.session.id
        dispatch.start(key, host: job.session.host, now: now)
        if providers.resume(for: job.session.host)?.keepsAwakeDuringResume == true { handoffs.insert(key) }
        keepAwake()
        let runner = Runner(paths: paths, providers: providers)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            runner.execute(job) { outcome in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.dispatch.received(key, outcome: outcome)
                    var next = self.ledger
                    next.finish(job, outcome, now: Date())
                    self.commit(next)
                    self.scan()
                }
            } done: { issue in
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let owned = self.dispatch.finished(key)
                    self.handoffs.remove(key)
                    self.keepAwake()
                    if let issue {
                        var next = self.ledger
                        next.record(issue, key, problem: true, now: Date())
                        self.commit(next)
                    } else if owned {
                        var next = self.ledger
                        next.record("log.released", key, now: Date())
                        self.commit(next)
                    }
                    self.scan()
                }
            }
        }
    }
}


#if RENDER_TEST
extension Controller {
    func exampleRunning() {
        let key = inventory.sessions[0].id
        var active = Ledger()
        active.begin(Preferences(stayAwake: false, codexInApp: false, language:ledger.settings.language), now: now)
        ledger = active
        dispatch.start(key,host:.codex,now:now)
        dispatch.received(key,outcome:.accepted)
    }
    func exampleDeadline() {
        var active = Ledger()
        active.begin(Preferences(stayAwake: false, hours:24, language:ledger.settings.language), now:now.addingTimeInterval(360-86400))
        for i in inventory.sessions.indices {
            inventory.sessions[i].phase = .quota
            inventory.sessions[i].retryAt = now.addingTimeInterval(720)
        }
        active.reconcile(inventory, now:now, providers:providers)
        ledger = active
    }
    func exampleResetTimes(restricted: Bool) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9, minute: 26))!
        func windows(shortMinutes: Int, weeklyDays: Int, weeklyMinutes: Int = 0) -> [Window] {
            let offset = DateComponents(day: weeklyDays, minute: weeklyMinutes)
            return [Window(fraction: 1, reset: now.addingTimeInterval(Double(shortMinutes * 60)), short: true, name: "usage.short"),
                    Window(fraction: 1, reset: calendar.date(byAdding: offset, to: now), short: false, name: "usage.week")]
        }
        let codex = Bucket(id: "codex", title: "Codex", windows: windows(shortMinutes: 300, weeklyDays: 7))
        let gemini = Bucket(id: "0", title: "Gemini Models",
                            windows: windows(shortMinutes: 38, weeklyDays: 4, weeklyMinutes: 38), hardStop: restricted)
        let other = Bucket(id: "1", title: "Claude and GPT models", windows: codex.windows)
        quotas = [.codex: Quota(checked: now, buckets: [codex]),
                  .google: Quota(checked: restricted ? now.addingTimeInterval(-120) : now, buckets: [gemini, other])]
    }
    enum QuotaExample { case standard, shortAndError, unlimited }
    func example(_ scenario: QuotaExample = .standard) {
        let english = ui.id == "en"
        let a = Session(host:.codex,uuid:UUID().uuidString,title:english ? "Update project docs and build scripts" : "整理项目文档和构建脚本",folder:"/tmp/Studio",time:now,phase:.active,revision:"0",input:"0")
        let b = Session(host:.desktop,uuid:UUID().uuidString,title:english ? "Improve chart layout on mobile" : "优化图表的移动端布局",folder:"/tmp/Atlas",time:now,phase:scenario == .unlimited ? .quota : .active,revision:"1",input:"1")
        inventory = Inventory(sessions:[a,b],lastRead:now)
        let short = Window(fraction:0.68,reset:now.addingTimeInterval(9700),short:true,name:"usage.short")
        let week = Window(fraction:0.82,reset:now.addingTimeInterval(93000),short:false,name:"usage.week")
        switch scenario {
        case .standard:
            let gemini = Window(fraction:0.97,reset:week.reset,short:false,name:"usage.week")
            quotas = [.codex:Quota(checked:now,buckets:[Bucket(id:"codex",title:"Codex",windows:[short,week])]),
                      .google:Quota(checked:now,buckets:[Bucket(id:"0",title:"Gemini Models",windows:[gemini]),
                                                        Bucket(id:"1",title:"Claude and GPT models",windows:[short,week])])]
        case .shortAndError:
            let full = Window(fraction:1,reset:nil,short:true,name:"usage.short")
            quotas = [.codex:Quota(checked:now,buckets:[Bucket(id:"codex",title:"Codex",windows:[full])]),
                      .google:.unavailable("error.agUsage",at:now)]
        case .unlimited:
            let low = Window(fraction:0.06,reset:short.reset,short:true,name:"usage.short")
            let empty = Window(fraction:0,reset:now.addingTimeInterval(5 * 86400),short:false,name:"usage.week")
            quotas = [.codex:Quota(checked:now,buckets:[Bucket(id:"codex",title:"Codex",windows:[],reportsUnlimited:true)]),
                      .google:Quota(checked:now,buckets:[Bucket(id:"1",title:"Claude and GPT extended context",windows:[empty,low]),
                                                        Bucket(id:"0",title:"Gemini Models",windows:[week])])]
        }
    }
}
#endif
