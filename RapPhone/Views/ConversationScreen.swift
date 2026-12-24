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
    /// How many of the transcript's rows are drawn, from the end; more as it's scrolled up.
    @State private var shown = PhoneTranscriptView.page
    @State private var position = ScrollPosition(edge: .bottom)
    /// Earlier rows were asked for and haven't been laid out yet.
    @State private var loading = false
    /// Where the transcript is scrolled to, kept out of the view's state: it changes with
    /// every point scrolled.
    private final class Seen { var now = Scrolled(offset: 0, height: 0, visible: 0, inset: 0) }
    @State private var seen = Seen()

    /// Where the transcript is scrolled to, how tall it is, and how much of it shows.
    private struct Scrolled: Equatable {
        var offset: CGFloat
        var height: CGFloat
        var visible: CGFloat
        /// What's above the transcript inside the scroll view (the bar and the banner): a
        /// place asked for with `scrollTo(y:)` is counted from under it.
        var inset: CGFloat
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if conversation.incomplete {
                    Text("Earlier messages aren't available here: this conversation is longer than your Mac keeps for a device.")
                        .font(PhoneTheme.contentSmall).foregroundStyle(PhoneTheme.faint)
                }
                PhoneTranscriptView(transcript: conversation.transcript, cwd: conversation.cwd, shown: shown)
                StatusLine(conversation: conversation, activity: conversation.transcript.activity)
            }
            .padding(.horizontal, 14).padding(.vertical, 14)
        }
        // Starts at the end and stays there as the transcript grows, unless scrolled away.
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Scrolled.self, of: { Scrolled(offset: $0.contentOffset.y, height: $0.contentSize.height, visible: $0.containerSize.height, inset: $0.contentInsets.top) }) { was, now in
            seen.now = now
            scrolled(from: was, to: now)
        }
#if DEBUG
        // (To see earlier rows load with nobody to scroll: `-RapSampleScrollUp YES`. Up a
        // screen at a time, as a steady scroll goes, saying where the view is.)
        .task {
            guard UserDefaults.standard.bool(forKey: "RapSampleScrollUp") else { return }
            try? await Task.sleep(for: .seconds(6))
            let seen = seen
            @MainActor func say(_ when: String) {
                PhoneLog.note("\(when): at \(Int(seen.now.offset)) of \(Int(seen.now.height)), \(Int(seen.now.height - seen.now.offset)) from the end, \(shown) rows drawn")
            }
            say("start")
            for step in 1...60 {
                position.scrollTo(y: max(0, seen.now.offset + seen.now.inset - 700))
                try? await Task.sleep(for: .milliseconds(300))
                if step % 4 == 0 { say("up \(step) screens") }
            }
            position.scrollTo(edge: .bottom)
            try? await Task.sleep(for: .seconds(1))
            say("end again")
        }
#endif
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

    /// Earlier rows are drawn by themselves as the top of what's drawn comes near, the way a
    /// chat does (the owner's decision, 2026-12-23: a button left the view on the button,
    /// with the new rows below it). They go in above, so the transcript grows by their
    /// height: the view is moved down by as much, and stays on the row being read.
    private func scrolled(from was: Scrolled, to now: Scrolled) {
        if loading, now.height > was.height {
            loading = false
            position.scrollTo(y: now.offset + now.inset + (now.height - was.height))
#if DEBUG
            PhoneLog.note("earlier rows in: \(shown) drawn, taller by \(Int(now.height - was.height))")
#endif
            return
        }
        // Scrolling up, within a few screens of the top, with earlier items there to draw.
        // (A row is at least one item, so no more items than rows drawn means no more rows.)
        guard !loading, now.offset < was.offset, now.offset < now.visible * 3, now.height > now.visible * 2,
              conversation.transcript.items.count > shown else { return }
        loading = true
        shown += PhoneTranscriptView.page
        // Nothing came of it (the rows drawn were all there are): ready to be asked again.
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            loading = false
        }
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
