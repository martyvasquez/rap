import RapLinkDiscovery
import RapSessionContract
import SwiftUI

/// The first screen: every conversation on the owner's Macs, by project. Plain system
/// controls for now; the phone's look is the owner's to decide (docs/IPHONE-MILESTONE-1.md).
struct MacListView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.shown) { mac in
                    MacSections(mac: mac, named: model.shown.count > 1)
                }
            }
            .overlay { if model.shown.isEmpty { empty } }
            .refreshable { await model.refresh() }
            .navigationTitle("Rap")
        }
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
            } header: { Text(mac.name) }
        } else if let problem = mac.sessions.problem {
            Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) } header: { Text(mac.name) }
        } else if mac.sessions.listed, mac.sessions.conversations.isEmpty {
            Section { Text("No conversations open").foregroundStyle(.secondary) } header: { Text(mac.name) }
        }
        ForEach(mac.sessions.projects) { project in
            Section {
                ForEach(project.conversations) { ConversationRow(summary: $0) }
            } header: {
                Text(named ? "\(mac.name) · \(project.name)" : project.name)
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
                Text(summary.title).lineLimit(2)
                Text("\(summary.agentName) · \(summary.folder)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if summary.waiting {
                Text("Needs you").font(.caption.weight(.semibold)).foregroundStyle(.orange)
            } else if summary.phase == .working {
                ProgressView().accessibilityLabel("Working")
            }
        }
        .accessibilityElement(children: .combine)
    }
}
