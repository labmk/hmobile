import Foundation
import Testing
@testable import HMSDK

struct PushTests {
    /// A signed profile is a plist inside a binary envelope.
    private func profile(_ entitlements: String) -> Data {
        Data([0x30, 0x82, 0xff, 0x00]) + Data("""
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>\(entitlements)</dict></dict></plist>
        """.utf8) + Data([0x00, 0xfe, 0x31])
    }

    @Test func buildSaysWhichServiceItsTokensBelongTo() {
        #expect(PushEnvironment(profile: profile("<key>aps-environment</key><string>development</string>")) == .development)
        #expect(PushEnvironment(profile: profile("<key>aps-environment</key><string>production</string>")) == .production)
        // TestFlight and the App Store ship no profile.
        #expect(PushEnvironment(profile: nil) == .production)
        #expect(PushEnvironment(profile: Data("not a profile".utf8)) == .production)
    }

    @Test func messageGivesOnlyAnAttentionKey() {
        #expect(PushMessage.attentionKey(["aps": [:], "hm": ["kind": "attention", "key": "health:demo"]]) == "health:demo")
        #expect(PushMessage.attentionKey(["hm": ["kind": "later", "key": "health:demo"]]) == nil)
        #expect(PushMessage.attentionKey(["hm": ["kind": "attention", "key": ""]]) == nil)
        #expect(PushMessage.attentionKey(["hm": "attention"]) == nil)
        #expect(PushMessage.attentionKey([:]) == nil)
    }
}
