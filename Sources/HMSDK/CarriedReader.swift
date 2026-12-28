import CryptoKit
import Foundation

/// The typed native read path over a complete snapshot. Unsupported kinds remain remote.
/// The session owns this together with its authenticated client and locks it at sign-out.
public actor CarriedReader {
    public nonisolated let store: CarriedStore
    public nonisolated let outbox: CarriedOutbox
    private let canSend: @Sendable () async -> Bool
    private let didChange: @Sendable () async -> Void

    public init(store: CarriedStore, canSend: @escaping @Sendable () async -> Bool = { true },
                didChange: @escaping @Sendable () async -> Void = {}) throws {
        self.store = store; self.canSend = canSend; self.didChange = didChange
        outbox = try CarriedOutbox(store: store)
    }
    public func permitsNetwork() async -> Bool { await canSend() }

    public func lock() async { await outbox.lock(); await store.lock() }

    public func metadata() async throws(HMError) -> CarriedMetadata? {
        do { return try await store.current()?.metadata } catch { throw Self.error(error) }
    }
    public func resource(_ path: String) async throws(HMError) -> Data? {
        do {
            if path.hasPrefix("_hm_pending/") { return try await outbox.attachment(String(path.dropFirst(12))) }
            return try await store.resource(path)
        } catch { throw Self.error(error) }
    }
    func classedResource(_ path: String) async throws(HMError) -> SyncResource? {
        do { return try await store.classedResource(path) } catch { throw Self.error(error) }
    }

    func rememberResource(_ data: Data, path: String, expected: SyncResource) async throws(HMError) {
        do { try await store.rememberResource(data, path: path, expected: expected) }
        catch CarriedError.storage { } // The authorized response is usable without a cache write.
        catch { throw Self.error(error) }
    }

    public func items(_ entity: ViewEntity, after: String?, q: String?, until: String?,
                      filters: [String: String], limit: Int, order: ListDateOrder = .newest,
                      searchFields: [String]? = nil) async throws(HMError) -> ItemPage? {
        do {
            guard let (items, prefix) = try await listed(entity, q: q, until: until, filters: filters, order: order,
                                                         searchFields: searchFields) else { return nil }
            let offset: Int
            if let after {
                guard after.hasPrefix(prefix), let number = Int(after.dropFirst(prefix.count)), number >= 0 else {
                    throw CarriedError.protocolViolation("The local list changed; reload it")
                }
                offset = number
            } else { offset = 0 }
            guard offset <= items.count else { throw CarriedError.protocolViolation("The local list changed; reload it") }
            let size = min(max(1, limit), items.count - offset)
            let end = offset + size
            let page = Array(items.dropFirst(offset).prefix(max(1, limit)))
            return ItemPage(items: page, next: end < items.count ? prefix + String(end) : nil, isCarried: true)
        } catch { throw Self.error(error) }
    }

    /// The whole list in one read, in the order `items` pages it (hmobile#455). A map draws every
    /// pin, and each page projects and sorts the full copy again: 519 times for 25,900 photos.
    /// `placed` leaves out what has no coordinates, for a screen that is only the map.
    public func whole(_ entity: ViewEntity, q: String? = nil, until: String? = nil, filters: [String: String] = [:],
                      order: ListDateOrder = .newest, placed: Bool = false) async throws(HMError) -> ItemPage? {
        do {
            return try await listed(entity, q: q, until: until, filters: filters, order: order, searchFields: nil, placed: placed)
                .map { ItemPage(items: $0.items, next: nil, isCarried: true) }
        } catch { throw Self.error(error) }
    }

    /// Everything a query matches, sorted, with the cursor prefix that names this exact list.
    private func listed(_ entity: ViewEntity, q: String?, until: String?, filters: [String: String], order: ListDateOrder,
                        searchFields: [String]?, placed: Bool = false) async throws -> (items: [Item], prefix: String)? {
        guard let snapshot = try await store.current(), snapshot.declaration.kinds.contains(entity.kind) else { return nil }
        let query = AppClient.filterQuery(entity, filters)
        // A choice endpoint alone does not define local membership. Older
        // declarations may offer a filter without carrying its item field.
        guard query.keys.allSatisfy({ key in entity.fields.contains { $0.key == key } }) else { return nil }
        let operations = try await outbox.operations()
        let direction = AppClient.dateOrder(order, entity: entity, until: until, filters: filters)
        let fields = entity.fields.map(\.key).filter { searchFields?.contains($0) ?? entity.list.searchable }
        let request = [entity.kind, direction.rawValue, q ?? "", until ?? ""] + fields + query.sorted { $0.key < $1.key }.map { $0.key + "=" + $0.value }
        let signature = [snapshot.scope] + request + operations.map { $0.id + ":" + $0.state.rawValue + ":" + String($0.answer?.rev ?? -1) }
        let digest = SHA256.hash(data: try JSONEncoder().encode(signature)).map { String(format: "%02x", $0) }.joined()
        let prefix = "carried:\(snapshot.asOf):\(digest):"
        var items = try await projected(entity.kind, snapshot: snapshot, operations: operations)
        if placed, let geo = entity.field(.geo)?.key { items = items.filter { Geo($0[geo]) != nil } }
        for (key, held) in query {
            let value = try await outbox.resolved(held)?.id ?? held
            items = items.filter { Self.matches($0[key], value, app: snapshot.identity.app) }
        }
        if let q, !q.isEmpty, searchFields != nil || entity.list.searchable {
            items = items.filter { item in fields.contains { Self.text(item[$0]).localizedStandardContains(q) } }
        }
        if let until, let field = entity.field(.date) {
            items = items.filter { ($0[field.key]?.string.map { String($0.prefix(7)) <= until }) ?? false }
        }
        let title = entity.field(.title)?.key
        let date = entity.field(.date)?.key
        if entity.list.order == true, let date {
            return (Self.byCapture(items, date: date, kind: entity.kind, in: snapshot, order: direction), prefix)
        }
        items.sort { a, b in
            if let date, a[date]?.string != b[date]?.string {
                let ad = a[date]?.string.flatMap { $0.isEmpty ? nil : $0 }
                let bd = b[date]?.string.flatMap { $0.isEmpty ? nil : $0 }
                guard let ad else { return false }
                guard let bd else { return true }
                return direction == .oldest ? ad < bd : ad > bd
            }
            if let title, a[title]?.string != b[title]?.string { return (a[title]?.string ?? "") < (b[title]?.string ?? "") }
            return a.id < b.id
        }
        return (items, prefix)
    }

    /// The server's date order: when it was taken, then the id, reversed for oldest first; undated
    /// items last either way. The date field may name only the day, so the time within it comes
    /// from the item's carried files (`at`). A full order is required: the copy is a dictionary, so
    /// items left equal here would stand differently on every read, and repeat or go missing
    /// between pages. A file's time from another day (a date edit not synced yet) does not count.
    private static func byCapture(_ items: [Item], date: String, kind: String, in snapshot: CarriedSnapshot,
                                  order: ListDateOrder) -> [Item] {
        var times: [String: String] = [:]
        for change in snapshot.items.values where change.identity.kind == kind {
            if let item = change.item, let at = change.resources?.lazy.compactMap(\.at).max() { times[item.id] = at }
        }
        let keyed = items.map { item -> (item: Item, day: String, time: String) in
            let day = item[date]?.string ?? "", at = times[item.id] ?? ""
            return (item, day, at.hasPrefix(day.prefix(10)) ? at : "")
        }
        return keyed.sorted { a, b in
            if a.day.isEmpty != b.day.isEmpty { return b.day.isEmpty }
            let (first, second) = order == .oldest ? (a, b) : (b, a)
            if first.day != second.day { return first.day < second.day }
            if first.time != second.time { return first.time < second.time }
            return first.item.id.compare(second.item.id, options: .numeric) == .orderedAscending
        }.map(\.item)
    }
    /// Project carried occurrences including pending edits without a start-date lookback.
    public func calendarAgenda(_ entity: ViewEntity, window: DateInterval, calendar: Calendar)
        async throws(HMError) -> (agenda: Agenda, pending: Bool)?
    {
        do {
            guard let snapshot = try await store.current(), snapshot.declaration.kinds.contains(entity.kind) else { return nil }
            let operations = try await outbox.operations()
            var items = try await projected(entity.kind, snapshot: snapshot, operations: operations)
            var pending = operations.contains { $0.kind == entity.kind && ![.sent, .discarded].contains($0.state) }
            if entity.kind == "occurrence", let event = entity.fields.first(where: { $0.type == .ref && $0.of == "event" }) {
                var deletedParents = Set<String>()
                for operation in operations where operation.kind == "event" {
                    guard operation.state != .discarded, operation.state != .failed, let id = operation.target,
                          try JSONDecoder().decode(ViewAction.self, from: operation.action).isDelete else { continue }
                    if operation.state == .sent, let rev = operation.answer?.rev, snapshot.asOf >= rev { continue }
                    deletedParents.insert(id)
                }
                if !deletedParents.isEmpty {
                    pending = true
                    items.removeAll { item in
                        guard let raw = item[event.key]?.string, let uri = ItemURI(raw),
                              uri.app == snapshot.identity.app, uri.kind == "event" else { return false }
                        return deletedParents.contains(uri.id)
                    }
                }
            }
            return (Agenda(items: items, entity: entity, window: window, calendar: calendar), pending)
        } catch { throw Self.error(error) }
    }

    public func item(_ entity: ViewEntity, id: String) async throws(HMError) -> Item? {
        do {
            guard let snapshot = try await store.current(), snapshot.declaration.kinds.contains(entity.kind) else { return nil }
            let resolved = try await outbox.resolved(id)?.id ?? id
            guard let item = try await projected(entity.kind, snapshot: snapshot).first(where: { $0.id == resolved }) else {
                if snapshot.declaration.window?[entity.kind] != nil { return nil }
                throw HMError.http(404, translated("This item is absent from the carried copy"))
            }
            return item
        } catch { throw Self.error(error) }
    }
    /// Choices are derived only from a declared ref field and its declared target kind.
    public func choices(_ filter: ViewEntity.Filter, in entity: ViewEntity) async throws(HMError) -> [Choice]? {
        do {
            guard let snapshot = try await store.current(), let metadata = snapshot.metadata,
                  let kind = filter.of ?? entity.fields.first(where: { $0.key == filter.key && $0.type == .ref })?.of,
                  snapshot.declaration.kinds.contains(kind) else { return nil }
            let views = try JSONDecoder().decode(ViewsDocument.self, from: metadata.views)
            let choiceEntity = views.entity(kind)
            let title = choiceEntity?.field(.title)?.key
            var items = try await projected(kind, snapshot: snapshot)
            // As the app's own list of choices: what was archived is not one to pick (HMTree's tabs).
            if choiceEntity?.fields.contains(where: { $0.key == "archived" && $0.type == .bool }) == true {
                items.removeAll { $0["archived"]?.bool == true }
            }
            if choiceEntity?.fields.contains(where: { $0.key == "order" && $0.type == .number }) == true {
                items.sort { ($0["order"]?.int ?? Int.max, $0.id) < ($1["order"]?.int ?? Int.max, $1.id) }
            } else {
                // The copy has no order of its own: as they were made, what waits here last (hmobile#495).
                items.sort { (Int($0.id) ?? Int.max, $0.id) < (Int($1.id) ?? Int.max, $1.id) }
            }
            return items.map { item in Choice(id: item.id, title: title.flatMap { item[$0]?.string } ?? item.id) }
        } catch { throw Self.error(error) }
    }
    func createChoice(_ filter: ViewEntity.Filter, values: [String: JSONValue], using client: AppClient) async throws(HMError) -> Choice? {
        do {
            guard let snapshot = try await store.current(), let metadata = snapshot.metadata else { throw CarriedError.unavailable }
            let views = try JSONDecoder().decode(ViewsDocument.self, from: metadata.views)
            guard views.entities.contains(where: { $0.choices.contains(filter) }) else { return nil }
            guard let kind = filter.of, snapshot.declaration.kinds.contains(kind), let entity = views.entity(kind),
                  let action = ViewAction.choiceCreate(filter) else { throw HMError.transport(translated("This choice needs a connection")) }
            let direct = await canSend()
            let operation = try await outbox.enqueue(kind: kind, action: action, form: values, createsItem: true, direct: direct)
            if let answer = try await send(operation, direct: direct, using: client),
               let id = answer.uri.flatMap(ItemURI.init)?.id {
                return Choice(id: id, title: entity.field(.title).flatMap { answer.item?[$0.key]?.string }
                    ?? answer.item?["title"]?.string ?? action.label.text(in: "en"))
            }
            guard let id = operation.localID else { throw CarriedError.protocolViolation("Missing local choice identity") }
            return Choice(id: id, title: entity.field(.title).flatMap { values[$0.key]?.string } ?? action.label.text(in: "en"))
        } catch { throw Self.error(error) }
    }
    /// A live save uses the same durable identity as any replay.
    func write(_ action: ViewAction, id: String?, values: [String: JSONValue], filters: [String: String] = [:],
               using client: AppClient) async throws(HMError) -> (handled: Bool, item: Item?) {
        do {
            guard let snapshot = try await store.current(), let metadata = snapshot.metadata else { throw HMError.transport(translated("Wait for the first full sync before saving on this device")) }
            let views = try JSONDecoder().decode(ViewsDocument.self, from: metadata.views)
            guard let entity = views.entities.first(where: { $0.actions.contains(action) }), snapshot.declaration.kinds.contains(entity.kind) else { return (false, nil) }
            guard !action.many else { throw HMError.transport(translated("This bulk action needs a connection")) }
            guard !action.form.contains(where: { $0.type == .secret && values[$0.key] != nil }) else { return (false, nil) }
            let raw = id.flatMap { ItemURI.make(app: snapshot.identity.app, kind: entity.kind, id: $0)?.raw }
            let query = filters.filter { key, value in !value.isEmpty && entity.choices.contains { $0.key == key } }
            let queryKinds = entity.choices.reduce(into: [String: String]()) { result, filter in
                if let kind = filter.of { result[filter.key] = kind }
            }
            let revision = raw.flatMap { snapshot.items[$0]?.rev }
            let direct = await canSend() && !action.form.contains { $0.type == .other("file") && values[$0.key] != nil }
            if action.onItem, action.method != "POST", revision == nil, id?.hasPrefix("local:") != true {
                // Older or window-limited snapshots can omit an online-only row.
                if direct { return (false, nil) }
                throw HMError.transport(translated("This item needs a connection"))
            }
            let operation = try await outbox.enqueue(kind: entity.kind, action: action, target: id,
                baseRev: action.method == "POST" ? nil : revision, form: values, createsItem: action.onEntity,
                query: query, queryKinds: queryKinds, direct: direct)
            if let answer = try await send(operation, direct: direct, using: client) { return (true, answer.item) }
            let target = operation.localID ?? id ?? ""
            let item = action.isDelete ? nil : try await projected(entity.kind, snapshot: snapshot).first { $0.id == target }
            return (true, item)
        } catch { throw Self.error(error) }
    }

    private func send(_ operation: CarriedOperation, direct: Bool, using client: AppClient) async throws -> SyncWrite? {
        do {
            let answer = direct ? try await outbox.submit(operation.id, using: client) : nil
            await didChange()
            return answer
        } catch {
            await didChange()
            throw error
        }
    }

    private func projected(_ kind: String, snapshot: CarriedSnapshot, operations heldOperations: [CarriedOperation]? = nil) async throws -> [Item] {
        var items: [String: Item] = [:]
        let days = snapshot.declaration.window?[kind]
        let dateKey = if days != nil, let metadata = snapshot.metadata {
            (try? JSONDecoder().decode(ViewsDocument.self, from: metadata.views))?.entity(kind)?.field(.date)?.key
        } else { nil as String? }
        let now = Date()
        for change in snapshot.items.values where change.identity.kind == kind {
            guard let item = change.item else { continue }
            if let days, let dateKey, !OfflineWindow.includes(item[dateKey]?.string, days: days, now: now) { continue }
            guard items[item.id] == nil else { throw CarriedError.protocolViolation("Snapshot repeats an item identity") }
            items[item.id] = item
        }
        let operations: [CarriedOperation]
        if let held = heldOperations { operations = held } else { operations = try await outbox.operations() }
        for op in operations where op.kind == kind && op.state != .discarded {
            let action = try JSONDecoder().decode(ViewAction.self, from: op.action)
            let resolved: String?
            if let local = op.localID { resolved = try await outbox.resolved(local)?.id } else { resolved = nil }
            let target = resolved ?? op.localID ?? op.target
            guard let target else { continue }
            if op.state == .sent {
                if let rev = op.answer?.rev, snapshot.asOf >= rev { continue }
                if action.isDelete { items[target] = nil }
                // Item POST commands can answer a parent of another kind. Its
                // body is not a projection of the target; sync carries the result.
                else if !(action.method == "POST" && action.onItem), let item = op.answer?.item {
                    // A choice's create answers its id and title alone: what was typed names it until sync has the whole.
                    items[item.id] = op.localID == nil ? item : Item(id: item.id, values: op.form.merging(item.values) { _, sent in sent })
                }
                continue
            }
            if action.isDelete { items[target] = nil; continue }
            // A retained failed edit belongs in Pending changes, not back in a deleted/revoked list.
            guard op.localID != nil || items[target] != nil else { continue }
            var values = items[target]?.values ?? [:]
            // An item POST may create a related item and return its parent (e.g. a booking).
            // Its form is a pending command, not fields we can pretend belong to the parent.
            if action.method != "POST" || action.onEntity { values.merge(op.form) { _, draft in draft } }
            if op.localID != nil {
                for (key, value) in op.query ?? [:] { values[key] = .string(try await outbox.resolved(value)?.id ?? value) }
            }
            values["_hm_pending"] = .string(op.state.rawValue)
            items[target] = Item(id: target, values: values)
        }
        return Array(items.values)
    }
    private static func matches(_ value: JSONValue?, _ filter: String, app: String) -> Bool {
        if case .array(let values) = value { return values.contains { matches($0, filter, app: app) } }
        if value?.string == filter { return true }
        if let uri = value?.string.flatMap(ItemURI.init), uri.app == app { return uri.id == filter }
        if let flag = value?.bool { return String(flag) == filter }
        return false
    }
    private static func text(_ value: JSONValue?) -> String {
        switch value {
        case .string(let text): text
        case .array(let values): values.map { text($0) }.joined(separator: " ")
        case .object(let values): values.values.map { text($0) }.joined(separator: " ")
        default: ""
        }
    }
    static func error(_ error: Error) -> HMError {
        if let error = error as? HMError { return error }
        return .transport(error.localizedDescription)
    }
}
