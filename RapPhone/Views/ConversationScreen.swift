import RapSessionContract
import SwiftUI

/// A conversation on the Mac, followed while this screen is up: its transcript as the Mac
/// shows it, moving as the Mac works, the working line under it, and the composer
/// or, while the agent waits on its person, the request's card (docs/IPHONE-MILESTONE-1.md,
/// steps D to F).
struct ConversationScreen: View {
    let mac: PhoneMac
    let id: String
    @State private var conversation: PhoneConversation?

    var body: some View {
        ZStack {
            PhoneTheme.page.ignoresSafeArea()
            if let conversation { Followed(conversation: conversation, mac: mac) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(PhoneTheme.chrome, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // Followed from when it's opened until it's left: only what's on screen is attached.
        .onAppear { conversation = mac.sessions.open(id) }
        .onDisappear {
            mac.sessions.close(id)
            conversation = nil
        }
        .preferredColorScheme(.dark)
    }
}

private struct Followed: View {
    let conversation: PhoneConversation
    let mac: PhoneMac

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if conversation.incomplete {
                    Text("Earlier messages aren't available here: this conversation is longer than your Mac keeps for a device.")
                        .font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
                }
                PhoneTranscriptView(transcript: conversation.transcript, cwd: conversation.cwd)
                StatusLine(conversation: conversation, activity: conversation.transcript.activity)
            }
            .padding(.horizontal, 14).padding(.vertical, 14)
        }
        // Starts at the end and stays there as the transcript grows, unless scrolled away.
        .defaultScrollAnchor(.bottom)
        // Dimmed while the Mac can't be reached: it isn't moving, and can't be answered.
        .opacity(mac.trouble == nil ? 1 : 0.55)
        .scrollDismissesKeyboard(.interactively)
        .overlay { overlay }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            // A request takes the composer's place until it's answered, here or on the Mac.
            if let request = conversation.requests.first {
                PhoneRequestCard(conversation: conversation, request: request, more: conversation.requests.count - 1, trouble: mac.trouble)
                    .id(request.id)
            } else {
                PhoneComposer(conversation: conversation, trouble: mac.trouble)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) { banner }
        .navigationTitle(conversation.title.isEmpty ? "Conversation" : conversation.title)
    }

    /// Why what's shown may be out of date.
    @ViewBuilder private var banner: some View {
        let words: String? = switch conversation.following {
        case .gone: "This conversation was closed on your Mac."
        case .failed(let why): why
        // What's on screen was the Mac's a moment ago and may no longer be.
        case .following: mac.trouble.map { _ in mac.lost }
        case .opening: mac.trouble
        }
        if let words {
            Label(words, systemImage: "wifi.exclamationmark").font(.footnote.weight(.medium))
                .foregroundStyle(PhoneTheme.attention)
                .frame(maxWidth: .infinity).padding(.vertical, 8).padding(.horizontal, 14)
                .background(PhoneTheme.field)
        }
    }

    @ViewBuilder private var overlay: some View {
        if conversation.following == .opening, mac.trouble == nil {
            ProgressView().controlSize(.large)
        } else if conversation.following == .following, conversation.phase == .idle {
            EmptyTranscriptNote(transcript: conversation.transcript)
        }
    }
}

/// Under the transcript while the agent works, as the Mac's: "✻ Thinking… · 23s · ↓ 1.4k tokens".
private struct StatusLine: View {
    let conversation: PhoneConversation
    @ObservedObject var activity: TurnActivity

    var body: some View {
        if conversation.phase != .idle || conversation.status != nil || !conversation.backgroundTasks.isEmpty {
            HStack(spacing: 6) {
                if conversation.phase != .idle {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        HStack(spacing: 6) {
                            Text("✻").foregroundStyle(PhoneTheme.attention)
                            Text(words)
                            if let started = conversation.turnStarted {
                                Text("· \(max(0, Int(context.date.timeIntervalSince(started))))s")
                            }
                            if activity.outputTokens > 0 { Text("· ↓ \(TranscriptWording.tokens(activity.outputTokens))") }
                        }
                    }
                } else if let status = conversation.status {
                    Text(status)
                }
                Spacer(minLength: 0)
                if !conversation.backgroundTasks.isEmpty { Text("\(conversation.backgroundTasks.count) in background") }
            }
            .font(PhoneTheme.contentSmall)
            .foregroundStyle(PhoneTheme.faint)
            .lineLimit(1)
        }
    }

    private var words: String {
        if conversation.phase == .starting { return "Starting \(conversation.summary?.agentName ?? "the agent")…" }
        if !conversation.requests.isEmpty { return "Waiting for you" }
        if let s = conversation.status { return s }
        return TranscriptWording.working(activity.step)
    }
}
