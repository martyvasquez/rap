import SwiftUI
import RapLinkDiscovery
import RapLinkHost

/// Settings ▸ Devices: one switch. On, the owner's other devices (signed in to the same
/// iCloud account) see this Mac's conversations; there is nothing to approve or manage.
struct DevicesPane: View {
    @ObservedObject var link = LinkController.shared

    var body: some View {
        SettingsPane {
            Section {
                Toggle(isOn: Binding(get: { link.isEnabled }, set: { link.setEnabled($0) })) {
                    Text("Use Rap from my other devices")
                    Text("Your other devices with Rap see this Mac’s conversations, and can send prompts and answer requests.")
                }
                if link.isEnabled {
                    LabeledContent("Status") {
                        Text(state.text).foregroundStyle(state.isProblem ? Color.red : Color.secondary)
                            .multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                if !link.isEnabled || link.connectedDevices.isEmpty { footer }
            }
            // Who is here now, a row each: an iPhone, an iPad or another Mac. Something to
            // read, not to manage (the switch is the control).
            if link.isEnabled, !link.connectedDevices.isEmpty {
                Section {
                    ForEach(link.connectedDevices) { device in
                        LabeledContent {
                            Text(device.away ? "In the background" : "Open")
                        } label: {
                            Label(device.name, systemImage: device.symbol)
                        }
                    }
                } header: {
                    Text("Connected now")
                } footer: {
                    footer
                }
            }
        }
    }

    private var footer: some View {
        Text("Any device signed in to your iCloud account connects by itself; there’s nothing to pair. This Mac has to be awake to be reached: Rap doesn’t keep it awake, and a sleeping Mac won’t answer.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var state: (text: String, isProblem: Bool) {
        if let problem = link.problem { return (problem, true) }
        guard let status = link.status else { return ("Starting…", false) }
        if case .failed(let why) = status.phase { return ("Couldn’t start: \(why)", true) }
        if let account = status.account, account != .available {
            return (account == .noAccount ? "Sign in to iCloud in System Settings to use this." : account.label, true)
        }
        guard status.phase == .listening else { return ("Starting…", false) }
        if let error = status.syncError { return ("iCloud isn’t answering: \(error)", true) }
        if link.connectedDevices.isEmpty { return (status.lastSync == nil ? "Starting…" : "On. No device is connected.", false) }
        return ("On", false)
    }
}
