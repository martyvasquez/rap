import RapLinkDiscovery
import RapSessionContract
import SwiftUI

/// The first screen: every conversation on the owner's Macs, by project. Tapping one follows
/// it (ConversationScreen). The Mac's colours, with the system's controls and type for what
/// is the app's own and not the conversation's (PLAN.md ▸ Typography).
struct MacListView: View {
    @Environment(PhoneModel.self) private var model
    @State private var path: [Route] = []

    /// A conversation to show: which Mac's, and which.
    struct Route: Hashable {
        var mac: String
        var session: String
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(model.shown) { mac in
                    MacSections(mac: mac, named: model.shown.count > 1)
                }
            }
            .scrollContentBackground(.hidden)
            .background(PhoneTheme.page)
            .overlay { if model.shown.isEmpty { empty } }
            .refreshable { await model.refresh() }
            .navigationTitle("Rap")
            .toolbarBackground(PhoneTheme.chrome, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                if let mac = model.macs.first(where: { $0.id == route.mac }) {
                    ConversationScreen(mac: mac, id: route.session)
                }
            }
        }
        .tint(PhoneTheme.accent)
        .preferredColorScheme(.dark)
#if DEBUG
        .onChange(of: model.shown.first?.sessions.conversations.first?.id) { _, first in
            if SampleMac.openFirst, path.isEmpty, let first, let mac = model.shown.first { path = [Route(mac: mac.id, session: first)] }
        }
#endif
    }

    @ViewBuilder private var empty: some View {
        if let account = model.account, account != .available {
            ContentUnavailableView("iCloud isn't available", systemImage: "icloud.slash",
                                   description: Text("Rap finds your Mac through your iCloud account (\(account.label)). Sign in to iCloud in Settings, with the account your Mac uses."))
        } else if !model.looked {
            ProgressView("Looking for your Mac…")
        } else {
            ContentUnavailableView("No Mac found", systemImage: "desktopcomputer",
                                   description: Text(model.problem ?? "On your Mac, open Rap and turn on Settings ▸ Devices. It must be signed in to the same iCloud account."))
        }
    }
}

/// One Mac's conversations: a section for each project, in the Mac's order.
private struct MacSections: View {
    let mac: PhoneMac
    /// More than one Mac is listed, so each section says whose it is.
    let named: Bool

    var body: some View {
        if let trouble = mac.trouble {
            Section {
                Label(trouble, systemImage: "wifi.exclamationmark").foregroundStyle(.secondary)
                    .listRowBackground(PhoneTheme.field)
            } header: { Text(mac.name) }
        } else if let problem = mac.sessions.problem {
            Section {
                Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
                    .listRowBackground(PhoneTheme.field)
            } header: { Text(mac.name) }
        } else if mac.sessions.listed, mac.sessions.conversations.isEmpty {
            Section { Text("No conversations open").foregroundStyle(.secondary).listRowBackground(PhoneTheme.field) } header: { Text(mac.name) }
        }
        ForEach(mac.sessions.projects) { project in
            Section {
                ForEach(project.conversations) { summary in
                    NavigationLink(value: MacListView.Route(mac: mac.id, session: summary.id)) {
                        ConversationRow(summary: summary)
                    }
                    .listRowBackground(PhoneTheme.field)
                }
            } header: {
                Text(named ? "\(mac.name) · \(project.name)" : project.name)
                    .font(.footnote.weight(.semibold)).foregroundStyle(PhoneTheme.secondary).textCase(nil)
            }
            // A list from before the connection was lost is shown, dimmed.
            .opacity(mac.trouble == nil ? 1 : 0.5)
        }
    }
}

private struct ConversationRow: View {
    let summary: WireSummary

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(summary.title).foregroundStyle(PhoneTheme.text).lineLimit(2)
                // Code-like text in a control: SF Mono, small.
                Text("\(summary.agentName) · \(summary.folder)").font(.system(.caption, design: .monospaced))
                    .foregroundStyle(PhoneTheme.faint).lineLimit(1)
            }
            Spacer(minLength: 0)
            if summary.waiting {
                Text("Needs you").font(.caption.weight(.semibold)).foregroundStyle(PhoneTheme.attention)
            } else if summary.phase == .working {
                ProgressView().accessibilityLabel("Working")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
