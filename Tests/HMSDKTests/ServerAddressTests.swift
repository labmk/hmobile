import Foundation
import Testing
@testable import HMSDK

struct ServerAddressTests {
    @Test func defaultsAndOverrides() {
        for (input, expected) in [
            ("hmc.example.test", "https://hmc.example.test"),
            ("  hmc.example.test/\n", "https://hmc.example.test"),
            ("localhost:8790", "https://localhost:8790"),
            ("hmc.example.test/base/", "https://hmc.example.test/base"),
            ("http://127.0.0.1:8790/", "http://127.0.0.1:8790"),
            ("HTTPS://hmc.example.test/", "https://hmc.example.test"),
            ("[::1]:8790", "https://[::1]:8790")
        ] { #expect(ServerAddress.url(input)?.absoluteString == expected) }
    }
    @Test func refusesAmbiguousOrCredentialBearingInputs() {
        for input in ["", " \n", "https://", "ftp://hmc.example.test", "javascript:alert(1)",
                      "https:hmc.example.test", "https://alice:secret@hmc.example.test",
                      "https://hmc.example.test?q=1", "https://hmc.example.test#settings",
                      "hmc example.test", "https://hmc%20example.test", "hmc.example.test:0", "hmc.example.test:65536"] {
            #expect(ServerAddress.url(input) == nil)
        }
    }
}
