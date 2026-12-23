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
                // Macs on the account with nothing for this phone to connect with: said once,
                // quietly, and not as a connection being made.
                if !model.shown.isEmpty, !model.unapproved.isEmpty {
                    Section {
                    } footer: {
                        Text(unapprovedWords)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(PhoneTheme.page)
            .overlay { if model.shown.isEmpty { empty } }
            .refreshable { await model.refresh() }
            .safeAreaInset(edge: .bottom) {
                // Said only when it's wrong: a phone that can't be told is a phone that isn't asked.
                if let trouble = notificationTrouble {
                    Text(trouble).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .padding(.horizontal, 20).padding(.vertical, 8).frame(maxWidth: .infinity).background(PhoneTheme.chrome)
                }
            }
            .navigationTitle("Rap")
            .toolbarBackground(PhoneTheme.chrome, for: .navigationBar)
            .navigationDestination(for: Route.self) { route in
                if let mac = model.macs.first(where: { $0.id == route.mac }) {
                    // Its own identity: a path replaced by another conversation's (a tapped
                    // notification while one is open) is then a new screen, so the old one
                    // disappears and closes its own conversation and the new one opens its.
                    // Without it the screen was kept, still showing the first conversation.
                    ConversationScreen(mac: mac, id: route.session).id(route)
                }
            }
        }
        .tint(PhoneTheme.accent)
        .preferredColorScheme(.dark)
        // A tapped notification: its conversation, once its Mac is known here (right after a
        // launch the Macs come a moment later).
        .onChange(of: model.opening) { follow() }
        .onChange(of: model.macs.map(\.id)) { follow() }
        .onAppear { follow() }
#if DEBUG
        .onChange(of: model.shown.first?.sessions.conversations.first?.id) { _, first in
            if SampleMac.openFirst, path.isEmpty, let first, let mac = model.shown.first {
                path = [Route(mac: mac.id, session: first)]
                // (`-RapSampleSwitch YES`: then, as a tapped notification does, to another.)
                if SampleMac.switches, let other = mac.sessions.conversations.dropFirst(2).first?.id {
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        model.opening = AttentionTarget(mac: mac.id, session: other)
                    }
                }
            }
        }
#endif
    }

    private func follow() {
        guard let target = model.opening, model.macs.contains(where: { $0.id == target.mac }) else { return }
        model.opening = nil
        let wanted = target.session.map { [Route(mac: target.mac, session: $0)] } ?? []
        if path != wanted { path = wanted }
    }

    private var notificationTrouble: String? { model.notifications.trouble }

    private var unapprovedWords: String {
        let names = model.unapproved.map(\.name).formatted(.list(type: .and))
        return model.unapproved.count == 1
            ? "\(names) is on your iCloud account but isn't sharing Rap with this iPhone. If it runs Rap, turn on Settings ▸ Devices there."
            : "\(names) are on your iCloud account but aren't sharing Rap with this iPhone. If one runs Rap, turn on Settings ▸ Devices there."
    }

    @ViewBuilder private var empty: some View {
        if let account = model.account, account != .available {
            ContentUnavailableView("iCloud isn't available", systemImage: "icloud.slash",
                                   description: Text("Rap finds your Mac through your iCloud account (\(account.label)). Sign in to iCloud in Settings, with the account your Mac uses."))
        } else if !model.looked {
            ProgressView("Looking for your Mac…")
        } else {
            ContentUnavailableView("No Mac found", systemImage: "desktopcomputer",
                                   description: Text(model.problem ?? (model.unapproved.isEmpty
                                       ? "On your Mac, open Rap and turn on Settings ▸ Devices. It must be signed in to the same iCloud account."
                                       : unapprovedWords)))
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
