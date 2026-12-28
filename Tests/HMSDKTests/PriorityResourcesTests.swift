import Testing
@testable import HMSDK

private actor ResourceGate {
    var starts: [String] = []
    var active = 0, maximum = 0
    var pending: [String: CheckedContinuation<Int?, Never>] = [:]
    func fetch(_ key: String) async -> Int? {
        starts.append(key); active += 1; maximum = max(maximum, active)
        let result = await withCheckedContinuation { pending[key] = $0 }
        active -= 1
        return result
    }
    func release(_ key: String) { pending.removeValue(forKey: key)?.resume(returning: 1) }
    func began(_ key: String) -> Bool { starts.contains(key) }
    func count(_ key: String) -> Int { starts.filter { $0 == key }.count }
}
private func eventually(_ predicate: () async -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await predicate() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return false
}

@Suite struct PriorityResourceChecks {
    @Test func visibleOvertakesQueuedBackground() async {
        let pool = PriorityResources<Int>(limit: 1), gate = ResourceGate()
        let first = Task { await pool.value(for: "first", priority: .background) { await gate.fetch("first") } }
        #expect(await eventually { await gate.began("first") })
        let background = Task { await pool.value(for: "background", priority: .background) { await gate.fetch("background") } }
        let visible = Task { await pool.value(for: "visible") { await gate.fetch("visible") } }
        try? await Task.sleep(for: .milliseconds(30))
        await gate.release("first")
        #expect(await eventually { await gate.began("visible") })
        #expect(await gate.began("background") == false)
        await gate.release("visible")
        #expect(await eventually { await gate.began("background") })
        await gate.release("background")
        #expect(await first.value == 1)
        #expect(await visible.value == 1)
        #expect(await background.value == 1)
        #expect(await gate.maximum == 1)
    }
    @Test func speculativeReadsLeaveSlotsForViewport() async {
        let pool = PriorityResources<Int>(limit: 3, backgroundLimit: 1), gate = ResourceGate()
        let tasks = (0..<5).map { i in Task { await pool.value(for: "b\(i)", priority: .background) { await gate.fetch("b\(i)") } } }
        #expect(await eventually { await gate.active == 1 })
        let visible = Task { await pool.value(for: "visible") { await gate.fetch("visible") } }
        #expect(await eventually { await gate.began("visible") })
        #expect(await gate.maximum <= 2)
        tasks.forEach { $0.cancel() }
        // Non-cooperative transport cannot free its slot until it actually finishes.
        let active = await gate.starts
        for key in active { await gate.release(key) }
        await gate.release("visible")
        #expect(await visible.value == 1)
        for task in tasks { #expect(await task.value == nil) }
    }
    @Test func coalescedReaderSurvivesOtherReadersCancellation() async {
        let pool = PriorityResources<Int>(limit: 1), gate = ResourceGate()
        let background = Task { await pool.value(for: "same", priority: .background) { await gate.fetch("same") } }
        #expect(await eventually { await gate.began("same") })
        let visible = Task { await pool.value(for: "same") { await gate.fetch("same") } }
        try? await Task.sleep(for: .milliseconds(30))
        background.cancel()
        #expect(await background.value == nil)
        await gate.release("same")
        #expect(await visible.value == 1)
        #expect(await gate.count("same") == 1)
    }
    @Test func cancelledQueuedReadNeverStartsAndFailedReadCanRetry() async {
        let pool = PriorityResources<Int>(limit: 1), gate = ResourceGate()
        let running = Task { await pool.value(for: "first") { await gate.fetch("first") } }
        #expect(await eventually { await gate.began("first") })
        let gone = Task { await pool.value(for: "gone") { await gate.fetch("gone") } }
        gone.cancel()
        #expect(await gone.value == nil)
        await gate.release("first")
        #expect(await running.value == 1)
        #expect(await gate.began("gone") == false)
        #expect(await pool.value(for: "failed", operation: { nil }) == nil)
        #expect(await pool.value(for: "failed", operation: { 7 }) == 7)
    }
    @Test func cancellationKeepsSlotUntilTransportStopsThenRestartsNewConsumer() async {
        let pool = PriorityResources<Int>(limit: 1), gate = ResourceGate()
        let old = Task { await pool.value(for: "same") { await gate.fetch("same") } }
        #expect(await eventually { await gate.began("same") })
        old.cancel(); #expect(await old.value == nil)
        let fresh = Task { await pool.value(for: "same") { await gate.fetch("same") } }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await gate.count("same") == 1)
        await gate.release("same")
        #expect(await eventually { await gate.count("same") == 2 })
        await gate.release("same")
        #expect(await fresh.value == 1)
        #expect(await gate.maximum == 1)
    }
}
