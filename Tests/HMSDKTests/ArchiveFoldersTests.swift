import Foundation
import Testing
@testable import HMSDK

@Suite struct ArchiveFoldersTests {
    private let folder = #"""
    {"path":"Home","name":"Home","about":null,"total":5,"folders":[{"path":"Home/Bills","name":"Bills","total":3}],
     "lost":{"path":"_Unsorted","name":"_Unsorted","total":2,"asks":2},
     "documents":[{"id":"7","title":"Floor plan","sender":null,"date":"2025-03-14","kind":"plan","person":null,"summary":"","folder":"Home","name":"plan.pdf",
                   "state":"filed","problem":null,"via":"upload","added":"2025-03-15T08:00:00Z","file":{"path":"x","mime":"application/pdf","name":"plan.pdf","bytes":9},
                   "picture":"items/7/first-page"}],
     "next":"1","persons":["alice"],"kinds":["plan"],"asks":4,"send":true}
    """#

    @Test func aFolderIsKeptAndReadBackTheSame() throws {
        let f = try JSONDecoder().decode(ArchiveFolder.self, from: Data(folder.utf8))
        #expect(f.folders.first?.total == 3 && f.lost?.asks == 2 && f.documents.first?.picture == "items/7/first-page" && f.send)
        #expect(Item.keeping(f)?.decoded(ArchiveFolder.self) == f)
    }

    @Test func aPathReadsAsItsParts() {
        #expect(ArchivePath.words("Home/Bills") == "Home / Bills" && ArchivePath.parent("Home/Bills") == "Home" && ArchivePath.parent("Home").isEmpty)
        #expect(ArchivePath.holds("", "Home") && !ArchivePath.holds("", "Home/Bills") && ArchivePath.holds("Home", "Home/Bills"))
        #expect(!ArchivePath.holds("Home", "Homework/Alice") && !ArchivePath.holds("", ""))
    }

    @Test func aFolderIsFoundByItsNameBeforeItsPlace() throws {
        let c = try JSONDecoder().decode(ArchiveChoices.self, from: Data(#"""
        {"folders":[{"path":"Bills","name":"Bills","total":1},{"path":"Bills/Old","name":"Old","total":0},{"path":"Home/Bills","name":"Bills","total":2}],"recent":[],"likely":null}
        """#.utf8))
        #expect(c.named("bill").map(\.path) == ["Bills", "Home/Bills", "Bills/Old"])
        #expect(c.named(" ").isEmpty && c.inside("Bills").map(\.path) == ["Bills/Old"])
    }

    @Test func onlyWhatNarrowsIsAsked() {
        var look = ArchiveLook()
        #expect(look.query("Home", after: nil) == ["path": "Home"] && !look.narrowed)
        look.byDate = true; look.person = "alice"
        #expect(look.query("", after: "60") == ["order": "date", "person": "alice", "after": "60"] && look.narrowed)
    }

    @Test func aRefusalReadsInWords() {
        guard case .http(409, let words) = HTTP.error(409, Data(#"{"error":"conflict","message":"A folder of this name is there."}"#.utf8)) else { Issue.record("kind"); return }
        #expect(words == "A folder of this name is there.")
        guard case .http(400, let code) = HTTP.error(400, Data(#"{"error":"invalid","message":null}"#.utf8)) else { Issue.record("kind"); return }
        #expect(code == "invalid")
    }
}
