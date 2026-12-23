import Foundation
import RapSessionContract

/// Rap's own values in the session contract's wire form ("rap-session/1", the package in
/// Packages/RapSessionContract), and back. A trusted device on the other end of the link
/// (docs/LINK.md) follows a conversation as these.
///
/// What doesn't cross in version 1: a prompt's images (their count does), and a tool result's
/// `raw` when it isn't JSON (none is today: Claude Code's is, the others give none) or isn't
/// small (`WireRaw`).

extension Conversation.Phase {
    var wire: WirePhase {
        switch self {
        case .idle: .idle
        case .starting: .starting
        case .working: .working
        }
    }
}

extension Conversation {
    /// How it stands, apart from its transcript. Before the agent says which model it's on:
    /// the one this tab will start with (chosen here, else the list's default).
    var wireState: WireState {
        WireState(phase: phase.wire, title: displayTitle, model: model ?? currentModel?.value ?? pickedModel, mode: permissionMode,
                  turnStarted: turnStarted?.timeIntervalSince1970, modelLabel: modelLabel)
    }

    /// The models and modes a device may choose: the ones this conversation's own menus offer.
    var wireModels: [WireModel] {
        provider.capabilities.contains(.modelSwitch) ? models.map { WireModel(value: $0.value, name: $0.name) } : []
    }

    var wireModes: [WireMode] {
        provider.capabilities.contains(.modes) ? menuModes.map { WireMode(id: $0.id, name: $0.name, detail: $0.detail) } : []
    }
}
