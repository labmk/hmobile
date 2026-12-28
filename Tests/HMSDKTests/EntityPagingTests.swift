import Testing
@testable import HMSDK

struct EntityPagingTests {
    private func row(_ id: String, title: String = "") -> Item {
        Item(id: id, values: ["title": .string(title)])
    }

    @Test func warmRevalidationRetainsTheSavedBoundaryAndRefreshesThePrefix() {
        var paging = EntityPaging()
        let kept = (items: [row("new"), row("middle"), row("old")], next: "opaque-tail")
        paging.restore(kept.items, next: kept.next)
        let updated = row("new", title: "updated")
        let keptPrefix = paging.receiveFirst([updated, updated, row("middle")], next: "opaque-first", keeping: kept)
        #expect(keptPrefix)
        #expect(paging.items == [updated, row("middle"), row("old")])
        let claimed = paging.claimNext()
        #expect(claimed == kept.next)
        let acceptedTail = paging.receiveNext([row("middle"), row("last"), row("last")], after: kept.next, next: nil)
        #expect(acceptedTail)
        #expect(paging.items.map(\.id) == ["new", "middle", "old", "last"])
        #expect(paging.next == nil)
    }

    @Test func terminalAndChangedQueriesReplaceTheWarmStructure() {
        var paging = EntityPaging()
        let kept = (items: [row("one"), row("two")], next: "tail")
        paging.restore(kept.items, next: kept.next)
        let terminalKept = paging.receiveFirst([row("one")], next: nil, keeping: kept)
        #expect(!terminalKept)
        #expect(paging.items == [row("one")])
        #expect(paging.next == nil)

        paging.begin()
        let changedKept = paging.receiveFirst([row("different")], next: "new-cursor", keeping: kept)
        #expect(!changedKept)
        #expect(paging.items == [row("different")])
        #expect(paging.next == "new-cursor")
    }

    @Test func replacementKeepsRowsWhileInvalidatingOldPagingAndDemand() {
        var paging = EntityPaging()
        let old = paging.begin()
        paging.receiveFirst([row("old")], next: "old-page")
        let oldClaim = paging.claimNext()
        #expect(oldClaim == "old-page")
        let busyClaim = paging.claimNext()
        #expect(busyClaim == nil)
        let raised = paging.raiseLimit(to: 200)
        #expect(raised)

        let current = paging.begin()
        #expect(current != old)
        #expect(paging.items == [row("old")])
        #expect(paging.metadataLimit == 150)
        let emptyClaim = paging.claimNext()
        #expect(emptyClaim == nil)
        paging.receiveFirst([row("new")], next: "new-page")
        let newClaim = paging.claimNext()
        #expect(newClaim == "new-page")
        paging.finishNext(generation: old)
        #expect(paging.loadingMore)
        paging.finishNext(generation: current)
        #expect(!paging.loadingMore)
        let retryClaim = paging.claimNext()
        #expect(retryClaim == "new-page")
    }

    @Test func cursorCycleStopsPagingWithTheUsableRowsStillAvailable() {
        var paging = EntityPaging()
        let generation = paging.begin()
        paging.receiveFirst([row("one")], next: "A")
        let claimA = paging.claimNext()
        #expect(claimA == "A")
        let acceptedPage = paging.receiveNext([row("two")], after: "A", next: "B")
        #expect(acceptedPage)
        paging.finishNext(generation: generation)
        let claimB = paging.claimNext()
        #expect(claimB == "B")
        let acceptedCycle = paging.receiveNext([row("three")], after: "B", next: "A")
        #expect(!acceptedCycle)
        paging.finishNext(generation: generation)
        let stoppedClaim = paging.claimNext()
        #expect(stoppedClaim == nil)
        #expect(paging.items.map(\.id) == ["one", "two", "three"])
    }
}
