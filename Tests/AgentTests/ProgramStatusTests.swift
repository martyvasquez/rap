import Foundation
import Testing

/// A terminal's OSC 7501 records (ProgramStatus), by the rules in
/// libghostty-vt's header.
@Suite struct ProgramStatusTests {
    typealias R = ProgramStatus.Report

    @Test func aReportReplacesItsRecordWhole() {
        var s = ProgramStatus()
        s.apply(R(state: .working, progress: 40, app: "claude-code", message: "Reading files"))
        s.apply(R(state: .working))
        #expect(s.records[""]?.report == R(state: .working))
    }

    @Test func clearRemovesARecordAndThoseBeneathIt() {
        var s = ProgramStatus()
        s.apply(R(state: .working, id: "build"))
        s.apply(R(state: .working, id: "build/test"))
        s.apply(R(state: .working, id: "builder"))
        s.apply(R(state: nil, id: "build"))
        #expect(Set(s.records.keys) == ["builder"])
        s.apply(R(state: nil))
        #expect(s.records.isEmpty)
    }

    @Test func theSummaryIsTheMostUrgent() {
        var s = ProgramStatus()
        s.apply(R(state: .working, id: "a"))
        s.apply(R(state: .done, id: "b"))
        #expect(s.summary == .done)
        s.apply(R(state: .error, id: "c"))
        #expect(s.summary == .error)
        s.apply(R(state: .blocked, kind: .permission, id: "d"))
        #expect(s.summary == .blocked)
        var idle = ProgramStatus()
        idle.apply(R(state: .idle))
        #expect(idle.summary == nil)
    }

    @Test func whenTheProgramEndsOnlyDoneAndErrorStay() {
        var s = ProgramStatus()
        s.apply(R(state: .working, id: "a"))
        s.apply(R(state: .blocked, id: "b"))
        s.apply(R(state: .idle, id: "c"))
        s.apply(R(state: .done, id: "d"))
        s.apply(R(state: .error, id: "e"))
        s.programEnded()
        #expect(Set(s.records.keys) == ["d", "e"])
    }

    @Test func seeingItClearsDoneAndError() {
        var s = ProgramStatus()
        s.apply(R(state: .working, id: "a"))
        s.apply(R(state: .done, id: "d"))
        s.seen()
        #expect(Set(s.records.keys) == ["a"])
    }

    @Test func atMost256TheOldestGoesFirst() {
        var s = ProgramStatus()
        let t0 = Date(timeIntervalSinceReferenceDate: 0)
        for i in 0...256 { s.apply(R(state: .working, id: "r\(i)"), now: t0 + Double(i)) }
        #expect(s.records.count == 256)
        #expect(s.records["r0"] == nil)
        #expect(s.records["r256"] != nil)
    }

    @Test func alertsOnEnteringBlockedErrorOrDone() {
        var s = ProgramStatus()
        var old = s
        s.apply(R(state: .working))
        #expect(s.alert(after: old) == nil)
        old = s; s.apply(R(state: .blocked, kind: .permission))
        #expect(s.alert(after: old) == .attention)
        old = s; s.apply(R(state: .working))
        old = s; s.apply(R(state: .done))
        #expect(s.alert(after: old) == .done)
        old = s; s.apply(R(state: .done, message: "again"))
        #expect(s.alert(after: old) == nil)  // no change of state
        old = s; s.apply(R(state: .error))
        #expect(s.alert(after: old) == .error)
    }

    @Test func untrustedTextLosesInvisibleFormatting() {
        // A right-to-left override would make "txt.exe" read as "exe.txt".
        #expect(UntrustedText.clean("build \u{202E}txt.exe\u{200B} done") == "build txt.exe done")
        #expect(UntrustedText.clean(String(repeating: "x", count: 300), max: 10).count == 10)
    }
}
