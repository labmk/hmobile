import HMSDK
import Observation
import UIKit

/// Shared across deck replacement: a cancelled transport keeps its slot until it finishes.
@MainActor private final class PassSymbolSlots {
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if active < 3 { active += 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
    }
}

/// Selected-trip memory only. The app model owns this beyond lazy page lifetimes.
@MainActor @Observable final class TripPassDeck {
    private static let symbolSlots = PassSymbolSlots()
    let client: AppClient
    let entity: ViewEntity
    let trip: String
    let ids: [String]
    private(set) var cards: [String: TripPass] = [:]
    private(set) var cardErrors: [String: String] = [:]
    private(set) var images: [String: UIImage] = [:]
    private(set) var imageErrors: [String: String] = [:]
    @ObservationIgnored private var metadataDone = false
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var metadataTask: Task<Void, Never>?
    @ObservationIgnored private var warmingTask: Task<Void, Never>?
    @ObservationIgnored private var cardTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var imageTasks: [String: Task<Void, Never>] = [:]

    init(client: AppClient, entity: ViewEntity, trip: String, ids: [String]) {
        self.client = client; self.entity = entity; self.trip = trip; self.ids = ids
    }
    func cancel() {
        cancelled = true
        metadataTask?.cancel(); warmingTask?.cancel()
        for task in cardTasks.values { task.cancel() }
        for task in imageTasks.values { task.cancel() }
    }
    func prepare() async {
        await metadata()
        guard !cancelled else { return }
        if let warmingTask { await warmingTask.value; return }
        let task = Task { await self.warm() }; warmingTask = task
        await task.value; warmingTask = nil
    }
    private func metadata() async {
        guard !cancelled, !metadataDone else { return }
        if let metadataTask { await metadataTask.value; return }
        let task = Task { await self.readMetadata() }; metadataTask = task
        await task.value; metadataTask = nil
    }
    private func readMetadata() async {
        // Never replace a scoped read with an archive-wide list on an older declaration.
        guard entity.list.filters?.contains(where: { $0.key == "trip" }) == true else {
            metadataDone = true; return
        }
        do {
            var after: String?, seen: Set<String> = []
            let wanted = Set(ids)
            repeat {
                let page = try await client.items(entity, after: after, filters: ["trip": trip])
                try Task.checkCancellation(); guard !cancelled else { return }
                for item in page.items where wanted.contains(item.id) {
                    if let card = try? TripPass(item: item, entity: entity) { cards[item.id] = card }
                }
                after = page.next
                if let after, !seen.insert(after).inserted { break }
            } while after != nil && !Task.isCancelled
        } catch { /* Visible missing cards use their declared detail route and retry. */ }
        if !Task.isCancelled { metadataDone = true }
    }
    private func warm() async {
        // Two speculative lanes; a visible retry can use one additional request.
        // No typed throwing child closures (the optimized Swift task-group trap).
        var seen: Set<String> = []
        let paths = ids.compactMap { cards[$0]?.symbol }.filter { seen.insert($0).inserted }
        await withTaskGroup(of: Void.self) { group in
            var remaining = paths.makeIterator()
            for _ in 0..<2 { if let path = remaining.next() { group.addTask { await self.symbol(path) } } }
            for await _ in group {
                if Task.isCancelled { group.cancelAll(); break }
                if let path = remaining.next() { group.addTask { await self.symbol(path) } }
            }
        }
    }
    func card(_ id: String, retry: Bool = false) async {
        guard !cancelled, cards[id] == nil else { return }
        if !retry { await metadata() }
        guard !cancelled, cards[id] == nil else { return }
        if let task = cardTasks[id] { await task.value; return }
        cardErrors[id] = nil
        let task = Task {
            do {
                let item = try await self.client.item(self.entity, id)
                let card = try TripPass(item: item, entity: self.entity)
                try Task.checkCancellation(); guard !self.cancelled else { return }; self.cards[id] = card
            } catch {
                if !Task.isCancelled && !self.cancelled {
                    self.cardErrors[id] = (error as? HMError).map(SignInView.message) ?? error.localizedDescription
                }
            }
        }
        cardTasks[id] = task; await task.value; cardTasks[id] = nil
    }
    func symbol(_ path: String, retry: Bool = false) async {
        guard !cancelled, images[path] == nil else { return }
        guard retry || imageErrors[path] == nil else { return }
        if let task = imageTasks[path] { await task.value; return }
        imageErrors[path] = nil
        let task = Task {
            await Self.symbolSlots.acquire()
            defer { Self.symbolSlots.release() }
            do {
                try Task.checkCancellation(); guard !self.cancelled else { return }
                let bytes = try await self.client.data(path)
                guard let image = UIImage(data: bytes) else { throw HMError.decoding("Pass symbol is not a supported image") }
                try Task.checkCancellation(); guard !self.cancelled else { return }; self.images[path] = image
            } catch {
                if !Task.isCancelled && !self.cancelled { self.imageErrors[path] = translated("Barcode unavailable. Retry or open the original pass.") }
            }
        }
        imageTasks[path] = task; await task.value; imageTasks[path] = nil
    }
}
