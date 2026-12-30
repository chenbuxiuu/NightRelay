import SwiftUI

struct UsageCard: View {
    @ObservedObject var model: Controller
    let provider: any UsageProvider
    let connect: () -> Void
    @State private var group = ""
    @Environment(\.colorScheme) private var scheme

    private var ui: Localizer { model.ui }
    private var service: Service { provider.id }
    private var quota: Quota? { model.quotas[service] }
    private var selection: Bucket? { quota?.buckets.first { $0.id == group } ?? quota?.buckets.first }
    private var connectedColor: Color { scheme == .dark ? .mint : .ocean }
    private var accent: Color {
        switch provider.accent {
        case .neutral: return scheme == .dark ? Color(red: 0.61, green: 0.7, blue: 1) : .ink
        case .ocean: return connectedColor
        case .standard: return .accentColor
        }
    }

    var body: some View {
        Pane {
            VStack(spacing: 5) {
                header
                usage.frame(maxHeight: .infinity, alignment: .bottom)
            }
            .padding(.horizontal, 12).padding(.vertical, 11)
            .frame(maxWidth: .infinity).frame(height: 142)
        }
    }

    @ViewBuilder private var usage: some View {
        if let error = quota?.error {
            unavailable(error)
        } else if let bucket = selection, bucket.isUnlimited {
            VStack(spacing: 5) {
                Image(systemName: "infinity").font(.system(size: 28)).foregroundStyle(accent)
                Text(ui("usage.unlimited")).font(.callout)
            }.frame(maxHeight: .infinity)
        } else if let windows = selection?.displayWindows, !windows.isEmpty {
            HStack(spacing: 0) {
                ForEach(windows.indices, id: \.self) { index in
                    UsageRing(window: windows[index], accent: accent, ui: ui, now: model.now)
                }
            }
        } else if quota != nil || model.fatal != nil {
            unavailable(model.fatal ?? "error.noGroup")
        } else {
            loading
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            ServiceIcon(provider: provider, size: 26)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(provider.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .lineLimit(1).layoutPriority(1).help(provider.name)
                    Spacer(minLength: 0)
                    serviceStatus
                }
                .font(.system(size: 10.5, weight: .medium))
                if let quota, quota.error == nil, let bucket = selection {
                    refreshRow(quota, bucket)
                }
            }
        }
    }

    @ViewBuilder private var serviceStatus: some View {
        if model.providers.resume(for: .codex)?.usage == service {
            if let quota, quota.error == nil {
                let desktop = model.ledger.settings.usesDesktop
                status(ui(desktop ? "settings.inApp" : "settings.managed"),
                       symbol: desktop ? "macwindow" : "moon.stars")
                    .foregroundStyle(connectedColor)
                    .help(ui("usage.routeHelp"))
            }
        } else if model.providers.resume(for: .desktop)?.usage == service {
            let online = model.bridgeOnline
            Button(action: connect) {
                status(ui(online ? "usage.connected" : "usage.connect"),
                       symbol: online ? "checkmark.circle.fill" : "link")
                    .foregroundStyle(online ? connectedColor : .accentColor)
            }
            .buttonStyle(.plain)
            .help(ui(online ? "bridge.connected" : "bridge.connect"))
        } else {
            status()
        }
    }

    private func refreshRow(_ quota: Quota, _ bucket: Bucket) -> some View {
        let updated = ui.quotaRefresh(quota.checked, relativeTo: model.now)
        return HStack(spacing: 3) {
            Text(updated)
                .font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                .lineLimit(1).minimumScaleFactor(0.82).layoutPriority(1).help(updated)
            Spacer(minLength: 1)
            if quota.buckets.count > 1 {
                Menu {
                    ForEach(quota.buckets) { item in
                        Button(item.displayTitle(ui)) { group = item.id }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(bucket.displayTitle(ui)).font(.system(size: 11, weight: .medium))
                            .lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold))
                    }.foregroundStyle(.tint)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help(bucket.displayTitle(ui))
            }
        }.frame(height: 14)
    }

    @ViewBuilder private func status(_ title: String? = nil, symbol: String? = nil) -> some View {
        if let bucket = selection, bucket.hardStop, !bucket.windows.contains(where: \.exhausted) {
            compactLabel(ui("usage.restricted"), symbol: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.statusGold)
        } else if let title, let symbol {
            compactLabel(title, symbol: symbol)
        }
    }

    private func compactLabel(_ title: String, symbol: String) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                Image(systemName: symbol)
                Text(title)
            }.fixedSize()
            Text(title).fixedSize()
            Image(systemName: symbol).accessibilityLabel(title)
        }
    }

    private var loading: some View {
        Text(ui("usage.loading")).font(.callout).foregroundStyle(.secondary).frame(maxHeight: .infinity)
    }

    @ViewBuilder private func unavailable(_ error: Message) -> some View {
        if model.fetching.contains(service) {
            loading
        } else {
            VStack(spacing: 4) {
                Text(ui("usage.unavailable")).font(.callout.weight(.medium))
                Text(ui.render(error)).foregroundStyle(.secondary).lineLimit(2).help(ui.render(error))
                if model.fatal == nil {
                    Button(ui("common.recheck")) { model.fetch(service) }.buttonStyle(.link)
                }
            }.multilineTextAlignment(.center).font(.caption).frame(maxHeight: .infinity)
        }
    }
}

private struct UsageRing: View {
    let window: Window
    let accent: Color
    let ui: Localizer
    let now: Date

    var body: some View {
        let label = ui("usage.remaining", ["window":ui.render(window.name)])
        let resetText = ui.quotaReset(window.reset, relativeTo: now)
        let resetHelp = if let reset = window.reset, reset > now {
            ui("usage.windowReset", ["window": ui.render(window.name), "time": ui.time(reset, relativeTo: now)])
        } else {
            window.reset == nil ? ui("usage.noTime") : resetText
        }
        let fraction = min(1, max(0, window.fraction))
        let diameter: CGFloat = 45
        let stroke: CGFloat = 3.5
        // Allow for both rounded ends so a nearly full ring still has a visible gap.
        let cap = stroke / (2 * .pi * diameter)
        VStack(spacing: 5) {
            ZStack {
                Circle().stroke(.secondary.opacity(0.17), lineWidth: stroke)
                if fraction == 1 {
                    Circle().stroke(accent, lineWidth: stroke)
                } else if fraction > 0 {
                    Circle().trim(from: cap, to: max(cap + 0.0001, fraction - cap))
                        .stroke(fraction <= 0.1 ? Color.orange : accent,
                                style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Text(String(window.percent)).font(.system(size: window.percent == 100 ? 12.5 : 14,
                                                               weight: .semibold, design: .rounded))
                    Text("%").font(.system(size: 10, weight: .semibold, design: .rounded))
                }
                .monospacedDigit().foregroundStyle(window.exhausted ? Color.orange : Color.primary)
            }.frame(width: diameter, height: diameter)
            VStack(spacing: 3) {
                Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(resetText).font(.system(size: 10.5)).monospacedDigit()
                    .foregroundStyle(.primary.opacity(0.83))
            }.lineLimit(1).minimumScaleFactor(0.8)
        }.frame(maxWidth: .infinity)
        .help(resetHelp)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(window.percent)%")
        .accessibilityHint(resetHelp)
    }
}

