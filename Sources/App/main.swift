import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let model = Controller()
    private var ui: Localizer { model.ui }
    private var menuLanguage: Localizer?
    private var window: NSWindow!
    private var status: NSStatusItem!
    func applicationDidFinishLaunching(_ notification: Notification) {
        let root = Dashboard(model: model)
        let controller = NSHostingController(rootView: root)
        window = NSWindow(contentViewController: controller)
        window.title = ui("app.name")
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.setContentSize(NSSize(width: 880, height: 710))
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("NightRelayDashboard")
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.menu = NSMenu()
        status.menu?.delegate = self
        model.onState = { [weak self] in self?.refreshBadge() }
        refreshBadge()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh),
                                                         name: NSWorkspace.didWakeNotification, object: nil)
        show()
        model.launch()
    }
    private func refreshBadge() {
        if menuLanguage != ui {
            menuLanguage = ui
            window.title = ui("app.name")
            buildMenu()
        }
        let name = model.watching ? "moon.stars.fill" : "moon"
        status.button?.image = NSImage(systemSymbolName: name, accessibilityDescription: ui("app.name"))
        status.button?.title = model.total > 0 ? " \(model.total)" : ""
        status.button?.toolTip = ui("app.name") + " · " + model.autoTitle
    }
    private func buildMenu() {
        let main = NSMenu()
        func section(_ title: String, _ rows: [(String, Selector, String)]) {
            let item = NSMenuItem()
            let menu = NSMenu(title: title)
            for (label, action, key) in rows {
                let row = menu.addItem(withTitle: label, action: action, keyEquivalent: key)
                if action == #selector(about) { row.target = self }
            }
            item.submenu = menu
            main.addItem(item)
        }
        section(ui("app.name"), [(ui("menu.about"), #selector(about), ""),
                        (ui("menu.hide"), #selector(NSApplication.hide(_:)), "h"), (ui("menu.quit"), #selector(NSApplication.terminate(_:)), "q")])
        section(ui("menu.edit"), [(ui("menu.undo"), Selector(("undo:")), "z"), (ui("menu.cut"), #selector(NSText.cut(_:)), "x"),
                        (ui("menu.copy"), #selector(NSText.copy(_:)), "c"), (ui("menu.paste"), #selector(NSText.paste(_:)), "v"), (ui("menu.selectAll"), #selector(NSText.selectAll(_:)), "a")])
        section(ui("menu.window"), [(ui("menu.close"), #selector(NSWindow.performClose(_:)), "w"), (ui("menu.minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: model.autoTitle, action: nil, keyEquivalent: "")
        if let end = model.ledger.end, model.watching {
            menu.addItem(withTitle: ui("menu.until", ["time":ui.time(end)]), action: nil, keyEquivalent: "")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: ui("menu.show"), action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: ui("menu.refresh"), action: #selector(refresh), keyEquivalent: "r").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: ui("menu.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    @objc private func about() {
        NSApp.orderFrontStandardAboutPanel(options: [.applicationName: ui("app.name"),
            .credits: NSAttributedString(string: ui("app.subtitle"))])
    }
    @objc func refresh() { model.refresh() }
    @objc func show() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.watching || !model.inflight.isEmpty {
            let dialog = NSAlert()
            dialog.messageText = ui("quit.title")
            dialog.informativeText = ui("quit.hint")
            dialog.addButton(withTitle: ui("quit.keep"))
            dialog.addButton(withTitle: ui("quit.confirm"))
            if dialog.runModal() == .alertFirstButtonReturn { return .terminateCancel }
        }
        return .terminateNow
    }
}
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { application.run() }
}
