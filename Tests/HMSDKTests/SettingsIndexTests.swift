import Foundation
import Testing
@testable import HMSDK

/// The settings search reads HMC's own index (`/_hmc/search/index`), names and addresses only.
@Suite struct SettingsIndexTests {
    static let entries = [
        SettingsIndex.Entry(label: "Notifications", path: "Settings", href: "/_hmc/settings/alarms#hmc-find=Notifications"),
        SettingsIndex.Entry(label: "Quiet hours", path: "Settings › Notifications", href: "/_hmc/settings/alarms#hmc-find=Quiet%20hours",
                            hint: "Nothing is sent in these hours"),
        SettingsIndex.Entry(label: "Öffentlicher Name", path: "Apps › HMDemo", href: "/_hmc/registry/hmdemo/network"),
    ]

    @Test func decodesWithAndWithoutAHint() throws {
        let raw = #"{"entries":[{"label":"City","path":"Settings › Household","href":"/_hmc/settings/household"},{"label":"A","path":"","href":"/_hmc/a","hint":"b"}]}"#
        let index = try JSONDecoder().decode(SettingsIndex.self, from: Data(raw.utf8))
        #expect(index.entries.map(\.label) == ["City", "A"])
        #expect(index.entries[0].hint == nil && index.entries[1].hint == "b")
        #expect(index.entries[0].section == "Settings" && index.entries[1].section == "A")
    }

    @Test func everyWordMatchesAndANameComesFirst() {
        #expect(SettingsIndex.matching("quiet", in: Self.entries).map(\.label) == ["Quiet hours"])
        #expect(SettingsIndex.matching("notifications", in: Self.entries).map(\.label) == ["Notifications", "Quiet hours"])
        #expect(SettingsIndex.matching("hours settings", in: Self.entries).map(\.label) == ["Quiet hours"])
        #expect(SettingsIndex.matching("offentlicher", in: Self.entries).count == 1)
        #expect(SettingsIndex.matching("  ", in: Self.entries).isEmpty)
    }

    @Test func aResultOpensOnHMCOnly() {
        let origin = URL(string: "https://hmc.test")!
        #expect(Self.entries[1].url(in: origin)?.absoluteString == "https://hmc.test/_hmc/settings/alarms#hmc-find=Quiet%20hours")
        for href in ["https://elsewhere.test/x", "//elsewhere.test/x", "http://hmc.test/x", "javascript:alert(1)", ""] {
            #expect(SettingsIndex.Entry(label: "x", path: "", href: href).url(in: origin) == nil, "\(href)")
        }
    }
}
