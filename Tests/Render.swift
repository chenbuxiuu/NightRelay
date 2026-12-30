import AppKit
import SwiftUI

private struct PreviewUsage: UsageProvider {
    let id: Service
    let name: String
    var icon = ProviderIcon()
    var restricted = false
    func fetchUsage(paths: Paths) async throws -> Quota {
        let window = Window(fraction: 0.42, short: true, name: "usage.current")
        let bucket = Bucket(id: "demo", title: name, windows: [window], hardStop: restricted)
        return Quota(checked: Date(), buckets: [bucket])
    }
}

private struct PreviewResume: ResumeProvider {
    let id: Host
    let name: String
    var usage: Service?
    let interrupted = Date().addingTimeInterval(-120)
    func sessions(paths: Paths, only: String?) throws -> [Session] {
        guard only == nil || only == "sample" else { return [] }
        return [Session(host: id, uuid: "sample", title: "离线演示", folder: "", time: interrupted,
                        phase: .quota, revision: "r1", input: "i1", retryAt: interrupted.addingTimeInterval(90))]
    }
    func readyWithoutUsage(_ session: Session, now: Date) -> Bool {
        (session.retryAt ?? .distantFuture) <= now
    }
    func resume(_ job: Job, context: ResumeContext) throws -> Message? {
        // Exercise the real handoff checks, then simulate the acknowledgement locally.
        try context.beginSubmission()
        context.report(.accepted)
        return nil
    }
}

@main enum RenderTest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NightRelayUI-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:dir) }
        let model = Controller(paths:Paths(home:dir,programs:[:]))
        model.example()
        let icons = [(Service.codex, false), (Service.codex, true), (Service.google, false)].compactMap { service, dark in
            model.providers.usage(for: service).flatMap {
                ServiceArtwork.icon(for: $0.icon, dark: dark)?.tiffRepresentation
            }
        }
        guard icons.count == 3 && Set(icons).count == 3 else {
            throw RelayError("Codex 明暗图标或 Antigravity 图标缺失")
        }
        print("服务图标已加载，三个图像资源彼此不同")
        func save<V:View>(_ view: V, file: String, size: NSSize?, dark: Bool = false) throws {
            let root = NSHostingView(rootView:view.background(dark ? Color.black : Color.white).environment(\.locale, model.ui.locale).environment(\.colorScheme, dark ? .dark : .light))
            let window = NSWindow(contentRect:NSRect(origin:.zero,size:size ?? root.fittingSize),styleMask:[.borderless],backing:.buffered,defer:false)
            window.appearance = NSAppearance(named:dark ? .darkAqua : .aqua)
            window.contentView = root
            if let size { window.setContentSize(size) }
            window.displayIfNeeded()
            root.layoutSubtreeIfNeeded()
            if let size, root.bounds.size != size {
                throw RelayError(.literal("\(file) 布局尺寸超出预期，要求 \(size)，实际 \(root.bounds.size)"))
            }
            let bitmap = root.bitmapImageRepForCachingDisplay(in:root.bounds)!
            root.cacheDisplay(in:root.bounds,to:bitmap)
            try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:".build/\(file).png"))
            print(file,Int(root.bounds.width),Int(root.bounds.height))
        }
        func saveQuotaExamples(_ model: Controller) throws {
            let size = NSSize(width:790,height:635)
            model.example(.shortAndError)
            try save(Dashboard(model:model),file:"quota-short-error-\(model.ui.id)",size:size)
            model.example(.unlimited)
            try save(Dashboard(model:model),file:"quota-unlimited-\(model.ui.id)",size:size)
            let previousTime = model.now
            for restricted in [false, true] {
                model.exampleResetTimes(restricted: restricted)
                let cards = VStack(spacing: 14) {
                    ForEach([Service.codex, .google], id: \.self) { service in
                        if let provider = model.providers.usage(for: service) {
                            UsageCard(model: model, provider: provider) {}
                        }
                    }
                }
                .frame(width: 200).padding(15)
                .background(Color(red: 0.962, green: 0.969, blue: 0.986))
                .environment(\.locale, model.ui.locale)
                let variant = restricted ? "restricted" : "resets"
                try save(cards, file: "quota-\(variant)-\(model.ui.id)", size: NSSize(width: 230, height: 328))
            }
            model.now = previousTime
            model.example()
        }
        func preview(_ providers: ProviderRegistry, file: String, restore: Bool = false) throws -> Controller {
            let paths = Paths(home: dir.appendingPathComponent(file), programs: [:])
            if restore {
                var plan = Ledger()
                plan.begin(Preferences(automatic: Set(providers.resumes.map(\.id)), stayAwake: false),
                           now: Date().addingTimeInterval(-300))
                plan.reconcile(Scanner(paths: paths, providers: providers).load(),
                               now: Date().addingTimeInterval(-60), providers: providers)
                try Store(paths: paths).write(plan)
            }
            let preview = Controller(paths: paths, providers: providers)
            preview.refresh()
            let deadline = Date().addingTimeInterval(5)
            while preview.scanning || !preview.fetching.isEmpty || !preview.inflight.isEmpty {
                guard Date() < deadline else { throw RelayError("Preview refresh timed out") }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            guard preview.fatal == nil, preview.inventory.issues.isEmpty,
                  Set(preview.quotas.keys) == Set(providers.usages.map(\.id)),
                  preview.quotas.values.allSatisfy({ $0.error == nil }),
                  Set(preview.inventory.sessions.map(\.host)) == Set(providers.resumes.map(\.id)) else {
                throw RelayError("Preview did not refresh the registered providers")
            }
            try save(Dashboard(model: preview), file: file, size: NSSize(width: 790, height: 635))
            return preview
        }
        let usageOnly = try ProviderRegistry(usages: [
            PreviewUsage(id: "sample-a", name: "Sample", icon: ProviderIcon(symbol: "cloud")),
            PreviewUsage(id: "sample-b", name: "Extra usage service with a long name", restricted: true)
        ])
        _ = try preview(usageOnly, file: "usage-only")
        let resumeOnly = try ProviderRegistry(resumes: (1...4).map {
            PreviewResume(id: Host(rawValue: "source-\($0)"), name: "Client \($0)")
        })
        let clients = try preview(resumeOnly, file: "resume-only")
        guard let session = clients.inventory.sessions.first,
              session.matches("client", providers: resumeOnly),
              resumeOnly.displayName(for: "removed") == "removed" else {
            throw RelayError("Provider labels unavailable")
        }
        try save(SettingsPanel(model: clients, opening: true, settings: clients.ledger.settings),
                 file: "resume-only-settings", size: nil)
        try save(WatchPanel(model: clients, session: session), file: "resume-only-watch", size: nil)
        _ = try preview(ProviderRegistry(), file: "no-providers")
        let mixed = try ProviderRegistry(usages: usageOnly.usages, resumes: [
            PreviewResume(id: "bound", name: "Bound", usage: "sample-a"),
            PreviewResume(id: "standalone", name: "Standalone")
        ])
        let restored = try preview(mixed, file: "mixed-providers", restore: true)
        guard restored.ledger.watches.isEmpty, restored.ledger.receipts.count == 2,
              restored.ledger.receipts.values.allSatisfy({ $0.state == "sent" }) else {
            throw RelayError("Restored custom hosts did not receive both simulated acknowledgements")
        }
        print("PASS custom provider refresh, restore, dispatch and receipts")
        try save(Dashboard(model:model),file:"dashboard",size:NSSize(width:880,height:710))
        try save(Dashboard(model:model),file:"dark",size:NSSize(width:790,height:635),dark:true)
        try save(SettingsPanel(model:model,opening:true,settings:Preferences()),file:"settings",size:nil)
        try save(WatchPanel(model:model,session:model.inventory.sessions[0]),file:"watch",size:nil)
        try save(ChoosePanel(model:model),file:"choose",size:nil)
        try saveQuotaExamples(model)
        model.exampleDeadline()
        guard model.deadlineWarning != nil else { throw RelayError("缺少到期提醒") }
        try save(Dashboard(model:model),file:"deadline",size:NSSize(width:790,height:635))
        model.example()
        model.exampleRunning()
        try save(Dashboard(model:model),file:"codex-running",size:NSSize(width:790,height:635))

        let another = dir.appendingPathComponent("language-test")
        let demo = Controller(paths: Paths(home:another,programs:[:]))
        var settings = demo.ledger.settings
        settings.language = "en"
        demo.save(settings)
        guard demo.ui.id == "en", try Store(paths:demo.paths).read().settings.language == "en",
              !demo.scanning, demo.fetching.isEmpty else { throw RelayError("Language change failed") }
        demo.example()
        try save(Dashboard(model:demo),file:"dashboard-en",size:NSSize(width:790,height:635))
        try save(SettingsPanel(model:demo,opening:false,settings:settings),file:"settings-en",size:nil)
        try save(ChoosePanel(model:demo),file:"choose-en",size:nil)
        try save(WatchPanel(model:demo,session:demo.inventory.sessions[0]),file:"watch-en",size:nil)
        try save(BridgePanel(model:demo),file:"bridge-en",size:nil)
        try save(StopPanel(model:demo),file:"stop-en",size:nil)
        try saveQuotaExamples(demo)
        demo.exampleDeadline()
        try save(Dashboard(model:demo),file:"deadline-en",size:NSSize(width:790,height:635),dark:true)
        let before = demo.ledger
        try FileManager.default.createDirectory(at:demo.paths.languages,withIntermediateDirectories:true)
        let sample = demo.paths.languages.appendingPathComponent("fr.json")
        try Data(#"{"name":"Français","strings":{"settings.title":"Réglages","language.title":"Langue"}}"#.utf8).write(to: sample)
        demo.reloadLanguages()
        var translated = before.settings
        translated.language = "fr"
        demo.save(translated)
        guard demo.ui("settings.title") == "Réglages", demo.ledger.watches == before.watches,
              demo.ledger.end == before.end, demo.ledger.log == before.log else { throw RelayError("Live language reload failed") }
        try save(SettingsPanel(model:demo,opening:false,settings:translated),file:"settings-extra",size:nil)
        try FileManager.default.removeItem(at:sample)
        demo.reloadLanguages()
        guard demo.ui.id == "zh-Hans" && demo.ledger.end == before.end else { throw RelayError("Missing file fallback failed") }
        print("PASS switch, persist, discover and remove language without changing active watches")
    }
}

