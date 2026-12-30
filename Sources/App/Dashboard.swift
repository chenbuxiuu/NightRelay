import SwiftUI
import AppKit

enum Sheet: Identifiable {
    case settings, start, choose, watch(Session), bridge, stop
    var id: String {
        switch self {
        case .settings: return "settings"
        case .start: return "start"
        case .choose: return "choose"
        case .watch(let s): return s.id
        case .bridge: return "bridge"
        case .stop: return "stop"
        }
    }
}
private enum Tab: String, CaseIterable {
    case tasks, all, log
}

struct Dashboard: View {
    @ObservedObject var model: Controller
    private var ui: Localizer { model.ui }
    @Environment(\.colorScheme) var scheme
    @State private var sheet: Sheet?
    @State private var tab = Tab.tasks
    @State private var search = ""
    var body: some View {
        VStack(spacing: 15) {
            header
            if !model.providers.resumes.isEmpty || model.watching { hero }
            if let message = notice {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(message).font(.callout).lineLimit(2)
                    Spacer()
                    if model.warning != nil { Button(ui("common.dismiss")) { model.warning = nil }.buttonStyle(.link) }
                    else if model.fatal == nil && model.deadlineWarning != nil {
                        Button(ui("action.extend")) { model.extend() }.buttonStyle(.link)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8).background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            content
            footer
        }
        .padding(.horizontal, 22).padding(.top, 9).padding(.bottom, 14)
        .frame(minWidth: 790, idealWidth: 860, minHeight: 635, idealHeight: 710)
        .background(scheme == .light ? Color(red: 0.962, green: 0.969, blue: 0.986) : Color(nsColor: .windowBackgroundColor))
        .tint(scheme == .light ? .ink : Color(red: 0.61, green: 0.7, blue: 1))
        .sheet(item: $sheet) { current in
            switch current {
            case .settings, .start:
                SettingsPanel(model: model, opening: current.id == "start", settings: model.ledger.settings)
            case .choose: ChoosePanel(model: model)
            case .watch(let s): WatchPanel(model: model, session: s)
            case .bridge: BridgePanel(model: model)
            case .stop: StopPanel(model: model)
            }
        }
        .environment(\.locale, ui.locale)
        .environment(\.layoutDirection, ui.rightToLeft ? .rightToLeft : .leftToRight)
    }
    private var usageCards: some View {
        ForEach(model.providers.usages, id: \.id) { provider in
            UsageCard(model: model, provider: provider) { sheet = .bridge }
        }
    }
    @ViewBuilder private var content: some View {
        if model.providers.resumes.isEmpty && model.providers.usages.isEmpty {
            Pane { logList }
        } else if model.providers.resumes.isEmpty {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 14)], spacing: 14) {
                    usageCards
                }.padding(4)
            }
        } else {
            HStack(alignment: .top, spacing: 14) {
                if !model.providers.usages.isEmpty {
                    ScrollView {
                        VStack(spacing: 14) { usageCards }.padding(4)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(width: 208).padding(-4)
                }
                Pane {
                    VStack(spacing: 0) {
                        tabs
                        Divider().opacity(0.72)
                        if tab == .log { logList } else { sessions }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
    }
    private var notice: String? {
        if let message = model.fatal ?? model.warning { return ui.render(message) }
        return model.deadlineWarning ?? issue
    }
    private var issue: String? {
        if model.watching && model.ledger.settings.stayAwake && !model.awake { return ui("status.wakeFailed") }
        if let (host, message) = model.inventory.issues.first {
            return model.providers.displayName(for: host) + " · " + ui.render(message)
        }
        return nil
    }
    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "moon.stars.fill").font(.system(size: 18)).foregroundStyle(Color.accentColor)
            Text(ui("app.name")).font(.system(size: 19, weight: .bold))
            Divider().frame(height: 16).padding(.horizontal, 2)
            Text(ui("app.subtitle")).foregroundStyle(.secondary).font(.callout)
            Spacer()
            if model.scanning || !model.fetching.isEmpty {
                ProgressView().controlSize(.small)
                Text(ui("status.scanning")).font(.caption).foregroundStyle(.secondary)
            } else if !model.providers.resumes.isEmpty, let date = model.inventory.lastRead {
                Text(ui("status.checked", ["time":ui.time(date, withSeconds: true)]))
                    .monospacedDigit().font(.caption).foregroundStyle(.secondary)
            }
            Button { model.refresh() } label: { Image(systemName: "arrow.clockwise").frame(width: 25, height: 24) }
                .keyboardShortcut("r").help(ui("action.refresh")).disabled(model.scanning || !model.fetching.isEmpty)
            Button { sheet = .settings } label: { Image(systemName: "gearshape").frame(width: 25, height: 24) }
                .keyboardShortcut(",").help(ui(model.providers.resumes.isEmpty ? "language.title" : "action.settings"))
        }.buttonStyle(.plain)
    }
    private var hero: some View {
        ZStack(alignment: .leading) {
            NightSky()
            VStack(alignment: .leading, spacing: 9) {
                Text(model.watching || !model.codexOwners.isEmpty ? model.autoTitle : ui("hero.title"))
                    .font(.system(size: 26, weight: .bold)).foregroundStyle(.white)
                Text(heroLine).lineLimit(2).font(.system(size: 13)).foregroundStyle(.white.opacity(0.84))
                    .padding(.trailing, 158)
                HStack(spacing: 10) {
                    Button { sheet = model.watching ? .stop : .start } label: {
                        Label(model.watching ? ui("action.stop") : ui("action.start"), systemImage: model.watching ? "stop.fill" : "power")
                    }.buttonStyle(FilledButton(white: true)).disabled(model.fatal != nil)
                    if !model.providers.resumes.isEmpty {
                        Button { sheet = .choose } label: { Label(ui("action.choose"), systemImage: "plus") }
                            .buttonStyle(FilledButton(white: true, secondary: true)).disabled(model.fatal != nil)
                    }
                }.padding(.top, 6)
            }.padding(.horizontal, 24)
        }.frame(height: 148).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
    private var heroLine: String {
        if !model.codexOwners.isEmpty {
            return ui("hero.managed")
        }
        if model.watching, let end = model.ledger.end {
            let automatic = model.providers.resumes.contains { model.ledger.settings.automatic.contains($0.id) }
            return ui(automatic ? "hero.automatic" : "hero.manual",
                      ["time":ui.time(end, relativeTo: model.now)])
        }
        if !model.inflight.isEmpty { return ui("hero.pending") }
        return ui("hero.summary")
    }
    private var tabs: some View {
        HStack(spacing: 14) {
            ForEach(Tab.allCases, id: \.self) { t in
                Button {
                    tab = t
                    search = ""
                } label: {
                    HStack(spacing: 5) {
                        Text(ui("tab." + t.rawValue))
                        if t == .tasks {
                            Text("\(activeCount)").font(.caption.weight(.medium))
                                .padding(.horizontal, 6).padding(.vertical, 1).background(.primary.opacity(0.08), in: Capsule())
                        }
                    }.font(.system(size: 13, weight: tab == t ? .semibold : .regular))
                        .lineLimit(1).minimumScaleFactor(0.85)
                        .foregroundStyle(tab == t ? Color.accentColor : Color.secondary)
                        .frame(height: 47).contentShape(Rectangle())
                        .overlay(alignment: .bottom) {
                            if tab == t { Capsule().fill(Color.accentColor).frame(height: 2) }
                        }
                }.buttonStyle(.plain).layoutPriority(1)
            }
            Spacer(minLength: 0)
            if tab != .log {
                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(ui("search.placeholder"), text: $search).textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .accessibilityLabel(ui("action.clear")).buttonStyle(.plain)
                    }
                }.padding(.horizontal, 8).frame(minWidth: 105, maxWidth: 172).frame(height: 27)
                    .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            }
        }.padding(.horizontal, 18)
    }
    private var activeCount: Int {
        model.inventory.sessions.filter { relevant($0) }.count
    }
    private func relevant(_ s: Session) -> Bool {
        model.ledger.watches[s.id] != nil || model.inflight[s.id] != nil || s.phase == .active || s.phase == .quota || s.manualEligible
    }
    private var list: [Session] {
        let sessions = model.inventory.sessions.filter { s in
            (tab == .all || relevant(s)) && (search.isEmpty || s.matches(search, providers: model.providers))
        }
        return sessions.sorted { a,b in
            let wa = model.ledger.watches[a.id] != nil, wb = model.ledger.watches[b.id] != nil
            return wa == wb ? a.time > b.time : wa
        }
    }
    @ViewBuilder private var sessions: some View {
        if list.isEmpty {
            EmptyRows(icon: search.isEmpty ? "checkmark.circle" : "magnifyingglass",
                      title: search.isEmpty ? (model.scanning ? ui("empty.scanning") : ui("empty.tasks")) : ui("empty.noMatch"),
                      hint: search.isEmpty ? ui("empty.hint") : ui("search.hint"))
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list) { s in
                        HStack(spacing: 11) {
                            ServiceIcon(host: s.host, providers: model.providers, size: 29)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(s.safeTitle(ui)).font(.system(size: 13, weight: .medium)).lineLimit(1)
                                Text(detail(s)).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
                            }
                            Spacer(minLength: 2)
                            if model.inflight[s.id] == .codex && !model.codexOwners.contains(s.id) {
                                Tag(name: ui("session.connecting"), color: .secondary)
                            } else if model.inflight[s.id] != nil {
                                Tag(name: ui("session.resuming"), color: .ocean)
                            } else if model.ledger.watches[s.id] != nil {
                                Tag(name: ui("session.monitored"), color: .ocean)
                            } else { Tag(name: s.phase.label(ui), color: s.phase.color) }
                            action(s).frame(minWidth: 90, alignment: .trailing).fixedSize(horizontal:true,vertical:false)
                        }
                        .padding(.horizontal, 18).frame(height: 70)
                        .contentShape(Rectangle()).help([s.safeTitle(ui), detail(s), s.uuid].joined(separator: "\n"))
                        .contextMenu {
                            Button(ui("action.copyID")) { copy(s.uuid) }
                            if !s.folder.isEmpty { Button(ui("action.copyPath")) { copy(s.folder) } }
                        }
                        Divider().padding(.leading, 58).padding(.trailing, 18).opacity(0.6)
                    }
                }
            }
        }
    }
    private func copy(_ str: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(str, forType: .string)
    }
    private func detail(_ s: Session) -> String {
        let info: String
        if model.codexOwners.contains(s.id) {
            info = ui("session.managed")
        }
        else if model.inflight[s.id] == .codex && model.ledger.settings.usesDesktop {
            info = ui("session.handoff")
        }
        else if let w = model.ledger.watches[s.id] { info = ui.render(model.gate(w).text) }
        else if model.ledger.receipts[s.event]?.state == "uncertain" { info = ui("session.unknownReceipt") }
        else { info = s.location(ui) + "  ·  " + ui.time(s.time) }
        return model.providers.displayName(for: s.host) + "  ·  " + info
    }
    @ViewBuilder private func action(_ s: Session) -> some View {
        if model.inflight[s.id] != nil { ProgressView().controlSize(.small) }
        else if model.ledger.watches[s.id] != nil {
            Button(ui("action.remove")) { model.exclude(s.id) }.buttonStyle(FilledButton(secondary: true, compact: true))
        } else if model.ledger.receipts[s.event] != nil {
            Text(ui("session.handled")).font(.caption).foregroundStyle(.secondary)
        } else if s.phase == .active || s.phase == .quota || s.manualEligible {
            Button(ui("action.watch")) { sheet = .watch(s) }.buttonStyle(FilledButton(secondary: true, compact: true))
        } else {
            Text(s.phase == .complete ? ui("session.noAction") : ui("session.skipped")).font(.caption).foregroundStyle(.secondary)
        }
    }
    @ViewBuilder private var logList: some View {
        if model.ledger.log.isEmpty {
            EmptyRows(icon: "clock.arrow.circlepath", title: ui("empty.log"), hint: ui("empty.logHint"))
        } else {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(model.ledger.log) { entry in
                        HStack(spacing: 12) {
                            Image(systemName: entry.problem ? "exclamationmark.circle" : "checkmark.circle")
                                .foregroundStyle(entry.problem ? Color.orange : Color.ocean)
                            Text(ui.time(entry.date, withSeconds: true)).monospacedDigit().font(.caption).foregroundStyle(.secondary)
                            Text(entry.displayTitle(ui)).font(.callout).fixedSize(horizontal:false, vertical:true).padding(.vertical,6)
                            Spacer()
                            if let key = entry.key {
                                Text(model.inventory.find(key)?.safeTitle(ui) ?? String(key.prefix(16)))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 175, alignment: .trailing)
                            }
                        }.padding(.horizontal, 18).frame(minHeight: 44)
                        Divider().padding(.leading, 44)
                    }
                }
            }
        }
    }
    private var footer: some View {
        HStack {
            Label(model.awake ? ui("footer.awake") : ui("footer.menu"),
                  systemImage: model.awake ? "display" : "menubar.rectangle")
            Spacer()
            Text(ui("footer.privacy"))
        }.font(.system(size: 11.5)).foregroundStyle(.secondary).padding(.horizontal, 2)
    }
}

extension Session {
    func matches(_ query: String, providers: ProviderRegistry) -> Bool {
        [uuid, title, folder, providers.displayName(for: host)].contains { $0.localizedCaseInsensitiveContains(query) }
    }
}
extension Phase {
    var color: Color {
        switch self {
        case .quota, .failed, .waiting: return .statusGold
        case .active: return .accentColor
        default: return .secondary
        }
    }
}
struct EmptyRows: View {
    let icon: String, title: String, hint: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon).font(.system(size: 23)).foregroundStyle(.secondary)
            Text(title).font(.body.weight(.medium))
            Text(hint).font(.callout).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
