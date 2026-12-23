import Foundation
import Testing
@testable import Rap

/// How the phone reads a notification (RapPhone/Logic/AttentionTarget.swift): which Mac and
/// conversation a tap leads to, and which notifications no longer have anything to answer.
@Suite struct PhoneNotificationTests {
    let mac = "host_3f9a_b2"
    var record: String { "att_\(mac)_0123456789abcdef0123456789abcdef" }

    @Test func aRecordNameSaysWhichMac() {
        #expect(AttentionNotice.mac(ofRecord: record) == mac)
        #expect(AttentionNotice.mac(ofRecord: "cmd_0123") == nil)
        #expect(AttentionNotice.mac(ofRecord: "att_\(mac)_notHex") == nil)
        #expect(AttentionNotice.mac(ofRecord: "att_") == nil)
    }

    @Test func aTapLeadsToTheConversationWhileTheRequestWaits() {
        let waiting = [AttentionNotice.Waiting(record: "att_host_x_00", mac: "host_x", session: "ses_other"),
                       AttentionNotice.Waiting(record: record, mac: mac, session: "ses_one")]
        #expect(AttentionNotice.target(record: record, waiting: waiting) == AttentionTarget(mac: mac, session: "ses_one"))
    }

    @Test func aTapLeadsToTheMacOnceTheRequestIsGone() {
        #expect(AttentionNotice.target(record: record, waiting: []) == AttentionTarget(mac: mac, session: nil))
        #expect(AttentionNotice.target(record: "something else", waiting: []) == nil)
    }

    @Test func aPushThatSaysItsConversationNeedsNothingElse() {
        #expect(AttentionNotice.target(record: record, session: "ses_one") == AttentionTarget(mac: mac, session: "ses_one"))
        // An older Mac's push doesn't say; something that isn't a session id isn't followed.
        #expect(AttentionNotice.target(record: record, session: nil) == nil)
        #expect(AttentionNotice.target(record: record, session: "elsewhere") == nil)
        #expect(AttentionNotice.target(record: "cmd_1", session: "ses_one") == nil)
    }

    @Test func aTapLeadsToTheConversationOfARequestSeenEarlier() {
        // Answered since: the record is gone, but this phone saw it waiting.
        #expect(AttentionNotice.target(record: record, waiting: [], seen: [record: "ses_one"]) == AttentionTarget(mac: mac, session: "ses_one"))
    }

    @Test func theRequestsSeenAreRememberedNewestKept() {
        func w(_ n: Int) -> AttentionNotice.Waiting { .init(record: "att_host_x_0\(n)", mac: "host_x", session: "ses_\(n)") }
        var kept = AttentionNotice.remember([w(1), w(2)], in: [:], order: [], limit: 3)
        #expect(kept.seen == ["att_host_x_01": "ses_1", "att_host_x_02": "ses_2"] && kept.order == ["att_host_x_01", "att_host_x_02"])
        // Seen again: nothing changes. More than the limit: the oldest go.
        kept = AttentionNotice.remember([w(2), w(3), w(4)], in: kept.seen, order: kept.order, limit: 3)
        #expect(kept.order == ["att_host_x_02", "att_host_x_03", "att_host_x_04"] && kept.seen["att_host_x_01"] == nil && kept.seen.count == 3)
    }

    @Test func whetherNotificationsAreAllowedIsUnknownUntilAsked() {
        #expect(AttentionNotice.allowed(authorized: true, denied: false) == true)
        #expect(AttentionNotice.allowed(authorized: false, denied: true) == false)
        #expect(AttentionNotice.allowed(authorized: false, denied: false) == nil)
    }

    @Test func notificationsWhoseRequestsNoLongerWaitAreTakenDown() {
        let waiting = [AttentionNotice.Waiting(record: record, mac: mac, session: "ses_one")]
        #expect(AttentionNotice.stale(shown: [record, "att_host_x_00"], waiting: waiting) == ["att_host_x_00"])
        #expect(AttentionNotice.stale(shown: [record], waiting: waiting).isEmpty)
    }

    @Test func aWithdrawnRequestsNotificationIsTheOnlyOneTakenDown() {
        let shown = [record: "n1", "att_host_x_00": "n2"]
        #expect(AttentionNotice.withdrawn(record: record, shown: shown) == ["n1"])
        #expect(AttentionNotice.withdrawn(record: "att_host_y_11", shown: shown).isEmpty)
        // A subscription of its own, remembered under its own key.
        #expect(AttentionNotice.withdrawal != AttentionNotice.subscription && AttentionNotice.withdrawalKey != AttentionNotice.subscribedKey)
    }

    @Test func subscriptionsAreForgottenOnlyWhenTheAccountIsAnother() {
        #expect(AttentionNotice.accountIsAnother(before: "_a", now: "_b"))
        // The same account (iOS says "changed" at most launches), one not read yet, one that can't be read now.
        #expect(!AttentionNotice.accountIsAnother(before: "_a", now: "_a"))
        #expect(!AttentionNotice.accountIsAnother(before: nil, now: "_a"))
        #expect(!AttentionNotice.accountIsAnother(before: "_a", now: nil))
    }

    @Test func theSubscriptionIsRapsOwn() {
        // The link's test app's id: saving under it would replace that app's subscription.
        #expect(AttentionNotice.subscription != "maclink-attention-v2")
        #expect(AttentionNotice.subscribedKey.hasSuffix(AttentionNotice.subscription))
        // The one before it is deleted when this one is saved, or there would be two.
        #expect(AttentionNotice.retired == ["rap-attention-v1"] && !AttentionNotice.retired.contains(AttentionNotice.subscription))
    }
}
