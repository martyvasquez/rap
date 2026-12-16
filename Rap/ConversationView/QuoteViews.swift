import AppKit
import SwiftUI

// MARK: - In the composer

/// The quotes gathered for the next message, above the composer's text.
/// Closed, a card is the passage on one line (and its comment, if any);
/// open (clicked, or just quoted) it shows the whole passage and the comment
/// field, which has the keyboard. Return goes back to the message, so you
/// can select the next passage. × removes a quote. (From Toasty.)
struct ComposerQuotes: View {
    @ObservedObject var conversation: Conversation
    @FocusState private var focusedNote: UUID?
    @State private var openID: UUID?

    var body: some View {
        let list = VStack(alignment: .leading, spacing: 6) {
            ForEach(conversation.quotes) { quote in
                row(quote).id(quote.id)
            }
        }
        Group {
            // Past four, the list scrolls rather than pushing the composer up.
            if conversation.quotes.count > 4 {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) { list }
                        .frame(height: 4 * 52)
                        .onChange(of: openID) { _, id in
                            if let id { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(id) } }
                        }
                }
            } else {
                list
            }
        }
        .animation(.easeOut(duration: 0.15), value: openID)
        .onAppear(perform: takeComment)
        .onChange(of: conversation.quoteToComment) { _, _ in takeComment() }
        // The comment lost the keyboard: its card closes.
        .onChange(of: focusedNote) { _, id in if id != openID { openID = id } }
        // Back to the message: nothing stays open.
        .onChange(of: conversation.composerFocus) { _, _ in openID = nil }
    }

    /// A quote just added: its card opens, its comment takes the keyboard.
    private func takeComment() {
        guard let id = conversation.quoteToComment else { return }
        conversation.quoteToComment = nil
        open(id)
    }

    private func open(_ id: UUID) {
        openID = id
        // After the field is in the window; the caret at the comment's end
        // (focusing a field selects all of it, and a key would replace it).
        DispatchQueue.main.async {
            focusedNote = id
            DispatchQueue.main.async {
                guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
                editor.moveToEndOfDocument(nil)
            }
        }
    }

    private func row(_ quote: Quote) -> some View {
        let isOpen = openID == quote.id
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(isOpen ? quote.text : QuoteFormat.oneLine(quote.text))
                    .font(Theme.contentSmall).italic()
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(isOpen ? 12 : 1)
                    .truncationMode(.tail)
                    .fixedSize(horizontal: false, vertical: true)
                if !isOpen, !quote.note.isEmpty {
                    Text(QuoteFormat.oneLine(quote.note)).font(Theme.contentSmall).foregroundStyle(Theme.text)
                        .lineLimit(1).truncationMode(.tail)
                } else if isOpen {
                    TextField("", text: note(quote.id), prompt: Text("Add a comment").foregroundStyle(Theme.faint), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.contentSmall)
                        .foregroundStyle(Theme.text)
                        .focused($focusedNote, equals: quote.id)
                        // Return goes back to the message (sending is the
                        // message's, so a comment is never sent by accident);
                        // ⇧⏎ or ⌥⏎ starts a new line.
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.contains(.shift) || press.modifiers.contains(.option) else { return .ignored }
                            NSApp.sendAction(#selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)), to: nil, from: nil)
                            return .handled
                        }
                        .onSubmit { conversation.focusComposer() }
                        .onExitCommand { conversation.focusComposer() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                conversation.quotes.removeAll { $0.id == quote.id }
                conversation.focusComposer()
            } label: {
                Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.faint)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Remove Quote")
        }
        .padding(.vertical, 8).padding(.leading, 12).padding(.trailing, 8)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1).fill(Theme.accent.opacity(isOpen ? 0.9 : 0.5)).frame(width: 2).padding(.vertical, 6)
        }
        .contentShape(Rectangle())
        .onTapGesture { open(quote.id) }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func note(_ id: UUID) -> Binding<String> {
        Binding(
            get: { conversation.quotes.first { $0.id == id }?.note ?? "" },
            set: { v in
                if let i = conversation.quotes.firstIndex(where: { $0.id == id }) { conversation.quotes[i].note = v }
            })
    }
}

// MARK: - In a sent message

/// A sent message's quotes, inside its prompt row: each passage on a line
/// (click to see it in the conversation) with the comment under it.
struct SentQuotes: View {
    let quotes: [(text: String, note: String)]
    /// The message they were sent in (the passage is looked for before it).
    let messageID: String
    let conversation: Conversation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(quotes.enumerated()), id: \.offset) { _, q in
                VStack(alignment: .leading, spacing: 4) {
                    Text(QuoteFormat.oneLine(q.text)).font(Theme.contentSmall).italic()
                        .foregroundStyle(Theme.secondary).lineLimit(1).truncationMode(.tail)
                    if !q.note.isEmpty {
                        Text(q.note).foregroundStyle(.white).lineSpacing(Theme.contentLineSpacing)
                    }
                }
                .padding(.vertical, 8).padding(.leading, 12).padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 1).fill(Theme.accent.opacity(0.5)).frame(width: 2).padding(.vertical, 6)
                }
                .contentShape(Rectangle())
                .onTapGesture { conversation.revealQuote(q.text, before: messageID) }
                .help("Show in the conversation")
            }
        }
    }
}

// MARK: - The pill over a selection

/// Over selected reply text: quote it in the next message. It doesn't take
/// the keyboard, so the selection can still be copied.
struct QuotePill: View {
    let action: () -> Void
    @State private var hovering = false

    static let size = CGSize(width: 92, height: 28)

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "text.quote").font(.system(size: 12)).foregroundStyle(Theme.accent)
                Text("Quote").font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                Text("↩").font(.system(size: 11)).foregroundStyle(Theme.faint)
            }
            .padding(.horizontal, 12)
            .frame(height: Self.size.height)
            .background(Capsule().fill(hovering ? Theme.floating : Theme.field).shadow(color: .black.opacity(0.3), radius: 8, y: 2))
            .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .help("Quote in Your Reply (↩)")
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }
}
