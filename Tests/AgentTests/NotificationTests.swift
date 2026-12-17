import Foundation
import Testing

/// The notifications dropdown's rules (NotificationList).
@Suite struct NotificationListTests {
    let a = UUID(), b = UUID(), c = UUID()
    let t0 = Date(timeIntervalSinceReferenceDate: 1000)

    @Test func aPaneYouArentLookingAtIsListedWithASound() {
        var list = NotificationList()
        let r1 = list.report(.done, pane: a, focused: false, now: t0)
        #expect(r1)
        #expect(list.items == [.init(pane: a, kind: .done, date: t0)])
    }

    @Test func aPaneYouAreLookingAtMakesItsSoundButIsNotListed() {
        var list = NotificationList()
        let r2 = list.report(.done, pane: a, focused: true, now: t0)
        #expect(r2)
        #expect(list.items.isEmpty)
    }

    @Test func lookingAtThePaneClearsIt() {
        var list = NotificationList()
        _ = list.report(.attention, pane: a, focused: false, now: t0)
        _ = list.report(.done, pane: b, focused: false, now: t0 + 5)
        list.seen(a)
        #expect(list.items.map(\.pane) == [b])
    }

    @Test func aPaneHasOneNotificationTheLatest() {
        var list = NotificationList()
        _ = list.report(.attention, pane: a, focused: false, now: t0)
        _ = list.report(.done, pane: a, focused: false, now: t0 + 5)
        #expect(list.items == [.init(pane: a, kind: .done, date: t0 + 5)])
    }

    @Test func newsWhileLookingDropsOlderNews() {
        var list = NotificationList()
        _ = list.report(.attention, pane: a, focused: false, now: t0)
        _ = list.report(.done, pane: a, focused: true, now: t0 + 5)
        #expect(list.items.isEmpty)
    }

    @Test func severalAtOncePlayOneSound() {
        var list = NotificationList()
        let r3 = list.report(.done, pane: a, focused: false, now: t0)
        #expect(r3)
        let r4 = list.report(.error, pane: b, focused: false, now: t0 + 0.2)
        #expect(!r4)
        let r5 = list.report(.done, pane: c, focused: false, now: t0 + 1)
        #expect(r5)
        #expect(list.items.count == 3)
    }

    @Test func groupedAttentionThenErrorThenDoneNewestFirst() {
        var list = NotificationList()
        _ = list.report(.done, pane: a, focused: false, now: t0)
        _ = list.report(.attention, pane: b, focused: false, now: t0 + 1)
        _ = list.report(.done, pane: c, focused: false, now: t0 + 2)
        let groups = list.grouped()
        #expect(groups.map(\.kind) == [.attention, .done])
        #expect(groups[1].items.map(\.pane) == [c, a])
    }

    @Test func closedPanesAreForgotten() {
        var list = NotificationList()
        _ = list.report(.done, pane: a, focused: false, now: t0)
        _ = list.report(.done, pane: b, focused: false, now: t0 + 1)
        list.keep([b])
        #expect(list.items.map(\.pane) == [b])
    }
}
