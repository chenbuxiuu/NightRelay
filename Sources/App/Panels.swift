import SwiftUI
import AppKit

private struct Hours: View {
    let ui: Localizer
    @Binding var selected: Int
    var body: some View {
        HStack {
            Text(ui("settings.duration"))
            Spacer()
            Picker(ui("settings.duration"), selection: $selected) {
                ForEach([6, 8, 12, 24, 48, 72], id: \.self) { Text(ui("settings.hours", ["count":String($0)])).tag($0) }
            }.labelsHidden().frame(minWidth: 125, idealWidth: 145, maxWidth: 185, alignment:.trailing)
        }
    }
}
private struct PanelTitle: View {
    let title: String
    let hint: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title2.bold())
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
struct SettingsPanel: View {
    @ObservedObject var model: Controller
    let opening: Bool
    @State var settings: Preferences
    @Environment(\.dismiss) var dismiss
    @State private var bridge = false
    @State private var folderError = false
    private var ui: Localizer { model.languages.selected(settings.language) }
    private var languageSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Label(ui("language.title"), systemImage: "globe").font(.headline)
                Spacer()
                Picker(ui("language.title"), selection: Binding(get: { ui.id }, set: { settings.language = $0 })) {
                    ForEach(model.languages.languages) { language in
                        Text(verbatim: language.name).tag(language.id)
                    }
                }.labelsHidden().frame(width: 175, alignment:.trailing)
                Button {
                    do { try model.openLanguagesFolder(); folderError = false }
                    catch { folderError = true }
                } label: { Image(systemName: "folder").frame(width: 20) }
                    .accessibilityLabel(ui("language.folder")).help(ui("language.folder"))
                Button { model.reloadLanguages() } label: { Image(systemName: "arrow.clockwise").frame(width: 20) }
                    .accessibilityLabel(ui("language.refresh")).help(ui("language.refresh"))
            }
            Text(ui("language.hint")).foregroundStyle(.secondary)
            if folderError { Text(ui("language.openError")).foregroundStyle(.orange) }
            if !model.languages.skipped.isEmpty {
                Text(ui("language.invalid")).foregroundStyle(.orange)
                    .help(model.languages.skipped.joined(separator: "\n"))
            }
            if let preferred = settings.language, preferred != ui.id {
                Text(ui("language.missing")).foregroundStyle(.orange)
            } else if ui.incomplete {
                Text(ui("language.partial")).foregroundStyle(.secondary)
            }
        }.font(.caption).fixedSize(horizontal:false,vertical:true)
    }
    private var hosts: Set<Host> { Set(model.providers.resumes.map(\.id)) }
    private var sourceRows: some View {
        ForEach(model.providers.resumes, id: \.id) { provider in
            let host = provider.id
            let blocker = model.inventory.blockers[host]
            HStack {
                Toggle(isOn: Binding(get: { settings.automatic.contains(host) }, set: { yes in
                    if yes { settings.automatic.insert(host) } else { settings.automatic.remove(host) }
                })) { Text(host == .desktop ? ui("settings.desktop") : provider.name).lineLimit(1) }
                Spacer()
                if host == .desktop && !model.bridgeOnline {
                    Button(ui("bridge.connect")) { bridge = true }.buttonStyle(.link)
                } else if let blocker {
                    Text(ui("settings.missing")).font(.caption).foregroundStyle(.secondary).help(ui.render(blocker))
                } else {
                    Text(ui("settings.found")).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
    @ViewBuilder private var monitoringSettings: some View {
        Divider()
        Text(ui("settings.automatic")).font(.headline)
        if hosts.count > 3 {
            ScrollView {
                VStack(spacing: 13) { sourceRows }
            }.frame(height: 110)
        } else { sourceRows }
        if hosts.contains(.desktop) && settings.automatic.contains(.desktop) && !model.bridgeOnline {
            Text(ui("settings.desktopHint"))
                .font(.caption).foregroundStyle(.orange)
        }
        Divider()
        if hosts.contains(.codex) {
            VStack(alignment: .leading, spacing: 6) {
                Picker(ui("settings.route"), selection: Binding(get: { settings.usesDesktop }, set: { settings.codexInApp = $0 })) {
                    Text(ui("settings.inApp")).tag(true)
                    Text(ui("settings.managed")).tag(false)
                }.pickerStyle(.segmented)
                Text(settings.usesDesktop
                     ? ui("settings.inAppHint")
                     : ui("settings.managedHint"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        Hours(ui:ui, selected: $settings.hours)
        HStack {
            Text(ui("settings.limit"))
            Spacer()
            Stepper(ui("settings.times", ["count":String(settings.dailyLimit)]), value: $settings.dailyLimit, in: 1...8).fixedSize()
        }
        Toggle(ui("settings.preventSleep"), isOn: $settings.stayAwake)
        Text(ui("settings.notice"))
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if !hosts.isEmpty {
                PanelTitle(title: opening ? ui("action.start") : ui("settings.title"),
                           hint: ui("settings.hint"))
            }
            languageSection
            if !hosts.isEmpty { monitoringSettings }
            HStack {
                Spacer()
                Button(ui("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(opening ? ui("action.start") : ui("common.save")) {
                    if opening { model.begin(settings) } else { model.save(settings) }
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(opening && settings.automatic.isDisjoint(with: hosts))
            }
        }.padding(24).frame(width: 520)
            .onAppear {
                model.reloadLanguages()
                if opening && settings.automatic.isDisjoint(with: hosts) { settings.automatic = hosts }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.reloadLanguages()
            }
            .sheet(isPresented: $bridge) { BridgePanel(model: model, preview: ui) }
            .environment(\.locale, ui.locale)
            .environment(\.layoutDirection, ui.rightToLeft ? .rightToLeft : .leftToRight)
    }
}
struct ChoosePanel: View {
    @ObservedObject var model: Controller
    private var ui: Localizer { model.ui }
    @Environment(\.dismiss) var dismiss
    @State private var query = ""
    @State private var selected: Session?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let selected {
                WatchPanel(model: model, session: selected)
            } else {
                PanelTitle(title: ui("action.choose"), hint: ui("choose.hint"))
                TextField(ui("choose.search"), text: $query).textFieldStyle(.roundedBorder)
                let items = model.inventory.sessions.filter { query.isEmpty || $0.matches(query, providers: model.providers) }
                if items.isEmpty {
                    EmptyRows(icon: "magnifyingglass", title: ui("empty.noMatch"), hint: ui("choose.checkLocal")).frame(height: 285)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { s in
                                let available = (s.phase == .active || s.phase == .quota || s.manualEligible) &&
                                    model.ledger.watches[s.id] == nil && model.ledger.receipts[s.event] == nil
                                Button { self.selected = s } label: {
                                    HStack(spacing: 10) {
                                        ServiceIcon(host: s.host, providers: model.providers, size: 26)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(s.safeTitle(ui)).fontWeight(.medium).lineLimit(1)
                                            Text(model.providers.displayName(for: s.host) + " · " + s.shortID + " · " + ui.time(s.time))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Tag(name: model.ledger.watches[s.id] == nil ? s.phase.label(ui) : ui("session.monitored"), color: s.phase.color)
                                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                    }.padding(.vertical, 10).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(!available).opacity(available ? 1 : 0.52)
                                Divider()
                            }
                        }
                    }.frame(height: 285)
                }
                HStack {
                    Text(ui("choose.unavailable")).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button(ui("common.close")) { dismiss() }.keyboardShortcut(.cancelAction)
                }
            }
        }.padding(selected == nil ? 24 : 0).frame(width: 535)
    }
}
struct WatchPanel: View {
    @ObservedObject var model: Controller
    private var ui: Localizer { model.ui }
    let session: Session
    @Environment(\.dismiss) var dismiss
    @State private var custom = false
    @State private var earliest = Date().addingTimeInterval(5 * 3600)
    @State private var fallback = false
    @State private var confirmed = false
    @State private var hours = 12
    @State private var bridge = false
    private var provider: (any ResumeProvider)? { model.providers.resume(for: session.host) }
    private var end: Date { model.watching ? (model.ledger.end ?? Date()) : Date().addingTimeInterval(Double(hours * 3600)) }
    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            PanelTitle(title: model.watching ? ui("watch.add") : ui("watch.only"), hint: ui("watch.hint"))
            HStack(spacing: 10) {
                ServiceIcon(host: session.host, providers: model.providers, size: 32)
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.safeTitle(ui)).fontWeight(.semibold).lineLimit(2)
                    Text("\(model.providers.displayName(for: session.host))  ·  \(session.shortID)  ·  \(session.phase.label(ui))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            if !model.watching { Hours(ui:ui, selected: $hours) }
            if session.manualEligible {
                Toggle(ui("watch.confirm"), isOn: $confirmed)
            }
            Toggle(ui("watch.setTime"), isOn: $custom)
            if custom {
                DatePicker(ui("watch.localTime"), selection: $earliest, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                if provider?.allowsOffline == true && provider?.usage != nil {
                    Toggle(ui("watch.offline"), isOn: $fallback)
                }
                if earliest >= end { Text(ui("watch.beforeEnd")).foregroundStyle(.orange) }
            }
            Text(ui(provider?.usage == nil ? "menu.until" : "watch.end", ["time":ui.time(end)]))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if session.host == .desktop && !model.bridgeOnline {
                Button(ui("watch.connect")) { bridge = true }.buttonStyle(.link)
            }
            HStack {
                Spacer()
                Button(ui("common.cancel")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(model.watching ? ui("watch.add") : ui("watch.start")) {
                    model.watch(session, at: custom ? earliest : nil, offline: custom && fallback, confirmed: confirmed, hours: hours)
                    dismiss()
                }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(provider == nil || (session.manualEligible && !confirmed) || (custom && earliest >= end))
            }
        }.padding(25).frame(width: 470)
            .onAppear {
                hours = model.ledger.settings.hours
                if let target = session.retryAt, target > Date() { earliest = target }
            }
            .sheet(isPresented: $bridge) { BridgePanel(model: model) }
    }
}
struct StopPanel: View {
    @ObservedObject var model: Controller
    private var ui: Localizer { model.ui }
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(spacing: 20) {
            PanelTitle(title: ui("stop.title"), hint: ui("stop.hint"))
            HStack {
                Spacer()
                Button(ui("stop.keep")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(ui("action.stop"), role: .destructive) { model.end(); dismiss() }
            }
        }.padding(24).frame(width: 390)
    }
}
struct BridgePanel: View {
    @ObservedObject var model: Controller
    var preview: Localizer? = nil
    @State private var updated = false
    private var ui: Localizer { preview ?? model.ui }
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PanelTitle(title: ui("bridge.title"),
                       hint: ui("bridge.hint"))
            Divider()
            HStack {
                Label(ui("bridge.stepInstall"), systemImage: model.connectorInstalled ? "checkmark.circle.fill" : "1.circle")
                Spacer()
                if !model.connectorInstalled {
                    Button(ui("bridge.install")) { model.installConnector() }
                } else {
                    Text(ui("bridge.installed")).foregroundStyle(Color.ocean)
                    Button(ui("bridge.update")) { updated = model.installConnector() }.disabled(updated)
                }
            }
            if updated { Text(ui("bridge.updated")).font(.callout).fixedSize(horizontal: false, vertical: true) }
            Label(ui("bridge.stepEnable"), systemImage: model.bridgeOnline ? "checkmark.circle.fill" : "2.circle")
                .fixedSize(horizontal: false, vertical: true)
            Text(ui("bridge.help"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if let warning = model.warning { Text(ui.render(warning)).font(.caption).foregroundStyle(.orange) }
            HStack {
                Tag(name: model.bridgeOnline ? ui("bridge.online") : ui("bridge.pending"), color: model.bridgeOnline ? .ocean : .statusGold)
                Spacer()
                Button(ui("bridge.open")) {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.antigravity")
                    if let url { NSWorkspace.shared.open(url) }
                }
                Button(ui("common.recheck")) { model.refresh() }
                Button(ui("common.done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }.padding(25).frame(width: 485)
    }
}

