import Foundation
import Testing
@testable import HMSDK

struct SettingControlsTests {
    let origin = URL(string: "https://home.example.test:8443")!

    @Test func substitutesEachValueWithoutAddingQueryItems() throws {
        let url = try HMCClient.settingsURL("/_hmc/api/geo/{kind}?country={code}&repeat={code}", origin: origin,
                                            inputs: ["kind": .string("cities"), "code": .string("A+B& C#/%{other}")])
        #expect(url.absoluteString == "https://home.example.test:8443/_hmc/api/geo/cities?country=A%2BB%26%20C%23%2F%25%7Bother%7D&repeat=A%2BB%26%20C%23%2F%25%7Bother%7D")
    }

    @Test(arguments: ["https://other.test/path", "//other.test/path", "/a/../b", "/a/%2e%2E/b",
                      "/%5cother.test", "/a#fragment", "/a?key={unknown}", "/a?key={bad-key}"])
    func invalidRouteIsRefused(_ template: String) {
        #expect(throws: HMError.self) {
            try HMCClient.settingsURL(template, origin: origin, inputs: [:])
        }
    }

}
