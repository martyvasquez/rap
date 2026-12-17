import Foundation

/// What a program in a terminal says it's doing (OSC 7501, Rex's Program
/// Status Protocol, parsed by libghostty-vt): its records, kept by the
/// rules in libghostty-vt's header. A report replaces its record; `clear`
/// removes a record and those beneath it ("build" takes "build/test"), an
/// empty id all of them; at a new prompt or when the program exits,
/// working and blocked (and idle) records go, done and error stay until
/// seen; at most 256, the least recently updated dropped first.
/// Pure, so it can be tested.
nonisolated struct ProgramStatus: Equatable, Sendable {
    enum State: Equatable, Sendable { case idle, working, done, blocked, error }
    enum Kind: Equatable, Sendable { case none, permission, question, auth }

    struct Report: Equatable, Sendable {
        /// Nil: clear.
        var state: State?
        var kind: Kind = .none
        /// 0…100, nil when indeterminate.
        var progress: Int?
        /// Empty: the program itself (the root record).
        var id = ""
        var app = ""
        var title = ""
        var message = ""
    }

    struct Record: Equatable, Sendable {
        var report: Report
        var updated: Date
        var state: State { report.state ?? .idle }
    }

    static let limit = 256

    private(set) var records: [String: Record] = [:]

    mutating func apply(_ report: Report, now: Date = Date()) {
        guard report.state != nil else { clear(report.id); return }
        records[report.id] = Record(report: report, updated: now)
        if records.count > Self.limit, let oldest = records.min(by: { $0.value.updated < $1.value.updated })?.key {
            records[oldest] = nil
        }
    }

    private mutating func clear(_ id: String) {
        guard !id.isEmpty else { records = [:]; return }
        records = records.filter { $0.key != id && !$0.key.hasPrefix(id + "/") }
    }

    /// A new prompt, or the program exited: only done and error stay.
    mutating func programEnded() {
        records = records.filter { $0.value.state == .done || $0.value.state == .error }
    }

    /// You looked at the terminal: done and error have been seen.
    mutating func seen() {
        records = records.filter { $0.value.state != .done && $0.value.state != .error }
    }

    /// The terminal's state as one: blocked, then error, then done, then
    /// working; nil when nothing to show (idle, or no records).
    var summary: State? {
        let states = Set(records.values.map(\.state))
        for s in [State.blocked, .error, .done, .working] where states.contains(s) { return s }
        return nil
    }

    /// The record the summary comes from (the root's first), for its text.
    var leading: Record? {
        guard let s = summary else { return nil }
        return records[""].flatMap { $0.state == s ? $0 : nil }
            ?? records.values.filter { $0.state == s }.max { $0.updated < $1.updated }
    }

    /// The program's name (the root's app, else any).
    var app: String? {
        let a = records[""]?.report.app ?? ""
        return a.isEmpty ? records.values.map(\.report.app).first { !$0.isEmpty } : a
    }

    /// What the change from `old` to `self` is worth telling: entering
    /// blocked, error or done.
    func alert(after old: ProgramStatus) -> Conversation.Alert? {
        guard let s = summary, s != old.summary else { return nil }
        switch s {
        case .blocked: return .attention
        case .error: return .error
        case .done: return .done
        default: return nil
        }
    }
}

/// Text a program sent, for showing outside its terminal: without
/// invisible formatting characters (direction overrides, zero-width
/// joiners), so it can't disguise itself, and on one line.
enum UntrustedText {
    static func clean(_ s: String, max: Int = 200) -> String {
        let scalars = s.unicodeScalars.filter { $0.properties.generalCategory != .format && !CharacterSet.controlCharacters.contains($0) }
        let t = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        return t.count > max ? String(t.prefix(max - 1)) + "…" : t
    }
}
