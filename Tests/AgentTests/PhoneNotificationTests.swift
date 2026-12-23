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

    @Test func notificationsWhoseRequestsNoLongerWaitAreTakenDown() {
        let waiting = [AttentionNotice.Waiting(record: record, mac: mac, session: "ses_one")]
        #expect(AttentionNotice.stale(shown: [record, "att_host_x_00"], waiting: waiting) == ["att_host_x_00"])
        #expect(AttentionNotice.stale(shown: [record], waiting: waiting).isEmpty)
    }

    @Test func theSubscriptionIsRapsOwn() {
        // The link's test app's id: saving under it would replace that app's subscription.
        #expect(AttentionNotice.subscription != "maclink-attention-v2")
        #expect(AttentionNotice.subscribedKey.hasSuffix(AttentionNotice.subscription))
    }
}
