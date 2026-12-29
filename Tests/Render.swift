import AppKit
import SwiftUI

@main enum RenderTest {
    @MainActor static func main() throws {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("NightRelayUI-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at:dir) }
        let model = Controller(paths:Paths(home:dir,programs:[:]))
        model.example()
        let icons = [(Service.codex, false), (Service.codex, true), (Service.google, false)].compactMap {
            ServiceArtwork.icon(for: $0.0, dark: $0.1)?.tiffRepresentation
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
                        UsageCard(model: model, service: service) {}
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

