import Foundation
import Testing
@testable import HMSDK

struct AttentionActionTests {
    private func decode(_ action: String?, app: String = "demo") throws -> AttentionItem.Update {
        var value: [String: Any] = ["app": app, "tag": "v0002", "busy": false]
        if let action { value["action"] = action }
        return try JSONDecoder().decode(AttentionItem.Update.self, from: JSONSerialization.data(withJSONObject: value))
    }
    @Test func declaredActionsRemainDistinct() throws {
        #expect(try decode("hmc", app: "hmc").action == .hmc)
        #expect(try decode("refresh").action == .refresh)
        #expect(try decode("update").action == .update)
    }
    @Test func missingLegacyActionKeepsCompatibility() throws {
        #expect(try decode(nil).action == .update)
        #expect(try decode(nil, app: "hmc").action == .hmc)
    }
    @Test func unknownActionCannotBecomeAManagedOperation() throws {
        let value = try decode("future-action")
        #expect(value.action == .other("future-action"))
        #expect(value.action.managedOperation == nil)
        #expect(AttentionItem.Update.Action.hmc.managedOperation == nil)
    }
    @Test func declaredDestinationRequiresTheFullOrigin() throws {
        let origin = URL(string: "https://hmc.example:8443/")!
        func item(_ href: String) throws -> AttentionItem {
            try JSONDecoder().decode(AttentionItem.self, from: JSONSerialization.data(withJSONObject:
                ["key": "test", "severity": "yellow", "text": "Test", "href": href]))
        }
        #expect(try item("/_hmc/audit?what=secret.read").destination(in: origin)?.query == "what=secret.read")
        #expect(try item("https://hmc.example:8443/_hmc/settings#rules").destination(in: origin)?.fragment == "rules")
        for href in ["", "  ", "https://hmc.example/_hmc/audit", "http://hmc.example:8443/", "https://foreign.example:8443/", "//foreign.example/audit", "https://user:pass@hmc.example:8443/", "javascript:alert(1)", "file:///etc/hosts"] {
            #expect(try item(href).destination(in: origin) == nil)
        }
        #expect(try item("https://hmc.example:443/_hmc/audit").destination(in: URL(string: "https://hmc.example/")!) != nil)
    }

}
