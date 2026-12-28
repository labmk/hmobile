import Foundation

public struct CarriedAttachment: Sendable, Equatable, Codable, Identifiable {
    public let id: String
    public let key: String
    public let sha256: String
    public let bytes: Int
    public let mime: String
    public let name: String
    public var selection: JSONValue { .string("picked:" + id) }
}

public struct CarriedOperation: Sendable, Equatable, Codable, Identifiable {
    public enum State: String, Sendable, Codable { case queued, retry, authentication, failed, conflict, sent, discarded }
    public let id: String
    public let kind: String
    public let action: Data
    public let target: String?
    public let localID: String?
    public let baseRev: Int?
    public let form: [String: JSONValue]
    public let itemInputs: [String: String]
    public let createdAt: Date
    fileprivate var rebases: Int? = nil
    public var files: [CarriedAttachment]? = nil
    public var query: [String: String]? = nil
    public var queryKinds: [String: String]? = nil
    public fileprivate(set) var state: State = .queued
    public fileprivate(set) var attempts = 0
    public fileprivate(set) var retryAt: Date?
    public fileprivate(set) var message: String?
    public fileprivate(set) var answer: SyncWrite?
    public fileprivate(set) var uncertain = false
    /// The server answered the last attempt, but not in a form this app can read.
    fileprivate var unreadable: Bool? = nil
    /// The same unreadable answer three times: resending will not settle it, so the person may
    /// remove the change although the server may have applied it (hmobile#443).
    public var removable: Bool { state == .retry && uncertain && unreadable == true && attempts >= 3 }
    fileprivate var wire: Wire?
    struct Wire: Sendable, Equatable, Codable {
        let target: String?
        let rev: Int?
        let form: [String: JSONValue]
        var query: [String: String]? = nil
    }
}

/// One owner beside its CarriedStore. Drafts and exact retry identity precede sending.
/// The caller must pair both owners with the same verified account and lock both at sign-out.
public actor CarriedOutbox {
    private let store: CarriedStore
    private let disk: CarriedDisk
    private var ledger: Ledger
    private var draining = false
    private var foreground: Set<String> = []
    private var sending: Set<Int> = []
    private var locked = false
    private struct Ledger: Codable {
        let identity: CarriedIdentity
        var operations: [CarriedOperation] = []
        var aliases: [String: String] = [:]
        var revisions: [String: Int] = [:]
        var picks: [String: CarriedAttachment]? = nil
    }
    public init(store: CarriedStore) throws {
        self.store = store
        disk = CarriedDisk(directory: store.directory, completeProtection: store.completeProtection)
        ledger = try disk.read(Ledger.self, "outbox.json") ?? Ledger(identity: store.identity)
        guard ledger.identity == store.identity else { throw CarriedError.storage("Outbox identity mismatch") }
        // A form that never saved has no operation to retain it after process death.
        let used = Set(ledger.operations.flatMap { ($0.files ?? []).map(\.id) })
        let unused = (ledger.picks ?? [:]).keys.filter { !used.contains($0) }
        for id in unused {
            try? FileManager.default.removeItem(at: disk.directory.appendingPathComponent("attachments/" + id))
            ledger.picks?[id] = nil
        }
        if !unused.isEmpty { try disk.write(ledger, "outbox.json") }
    }
    public func lock() { locked = true }
    private func access() async throws {
        guard !locked else { throw CarriedError.locked }
        _ = try await store.current()
        guard !locked else { throw CarriedError.locked }
    }
    public func operations() async throws -> [CarriedOperation] { try await access(); return ledger.operations }
    public func resolved(_ localID: String) async throws -> ItemURI? {
        try await access(); return ledger.aliases[localID].flatMap(ItemURI.init)
    }
    /// Copy the provider's bytes now. A later send never depends on a transient picker URL.
    public func pickFile(_ source: URL, filename: String, mime: String, setting: Setting) async throws -> CarriedAttachment {
        try await access()
        guard setting.type == .other("file"), try await store.current()?.declaration.stage != nil else {
            throw CarriedError.protocolViolation("This form has no declared file staging")
        }
        let id = UUID().uuidString, destination = fileURL(id)
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(".incoming-" + id)
        do {
            try disk.makeDirectory(destination.deletingLastPathComponent())
            defer { try? FileManager.default.removeItem(at: temporary) }
            try FileManager.default.copyItem(at: source, to: temporary)
            let (hash, bytes) = try CarriedDisk.hash(temporary)
            guard setting.fileMaxBytes.map({ bytes <= $0 }) ?? true,
                  setting.fileAccepts.map({ $0.contains { $0 == mime || $0 == mime.components(separatedBy: "/")[0] + "/*" } }) ?? true else {
                throw CarriedError.protocolViolation("The selected file does not meet this field's type or size limit")
            }
            try CarriedDisk.finish(temporary, to: destination, completeProtection: disk.completeProtection)
            let file = CarriedAttachment(id: id, key: setting.key, sha256: hash, bytes: bytes, mime: mime, name: filename)
            var next = ledger; var picks = next.picks ?? [:]; picks[id] = file; next.picks = picks
            do { try commit(next) } catch { try? FileManager.default.removeItem(at: destination); throw error }
            return file
        } catch let error as CarriedError { throw error }
        catch { throw CarriedError.storage("Cannot retain the selected file") }
    }
    public func releasePickedFile(_ id: String) async throws {
        try await access()
        guard !ledger.operations.contains(where: { ($0.files ?? []).contains { $0.id == id } }) else { return }
        var next = ledger; next.picks?[id] = nil; try commit(next)
        try? FileManager.default.removeItem(at: fileURL(id))
    }
    public func attachment(_ id: String) async throws -> Data {
        try await access()
        guard let file = ledger.picks?[id] else { throw CarriedError.unavailable }
        let (hash, bytes) = try CarriedDisk.hash(fileURL(id))
        guard hash == file.sha256, bytes == file.bytes else { throw CarriedError.integrity("A pending attachment is missing or damaged") }
        return try Data(contentsOf: fileURL(id))
    }
    @discardableResult
    public func enqueue(kind: String, action: ViewAction, target: String? = nil, baseRev: Int? = nil,
                        form: [String: JSONValue] = [:], createsItem: Bool = false,
                        query: [String: String] = [:], queryKinds: [String: String] = [:], direct: Bool = false,
                        now: Date = Date()) async throws -> CarriedOperation {
        try await access()
        guard let snapshot = try await store.current(), snapshot.declaration.kinds.contains(kind),
              !action.many, ["POST", "PUT", "PATCH", "DELETE"].contains(action.method),
              FileResource.relative(action.path.replacingOccurrences(of: "{id}", with: "item")),
              !action.onItem || target?.isEmpty == false,
              !action.onItem || action.method == "POST" || baseRev != nil || target?.hasPrefix("local:") == true,
              baseRev.map({ $0 >= 0 }) ?? true else {
            throw CarriedError.protocolViolation("Operation needs a carried kind, declared action and base revision")
        }
        let actionData = try Self.encoded(action)
        let inputs = Self.itemInputs(action)
        let id = UUID().uuidString
        let (form, files) = try attachmentForm(action, form: form)
        var operation = CarriedOperation(id: id, kind: kind, action: actionData, target: target,
            localID: createsItem ? "local:" + UUID().uuidString : nil, baseRev: baseRev,
            form: form, itemInputs: inputs, createdAt: now)
        operation.files = files.isEmpty ? nil : files
        operation.query = query.isEmpty ? nil : query
        operation.queryKinds = queryKinds.isEmpty ? nil : queryKinds
        var next = ledger; next.operations.append(operation)
        try commit(next)
        if direct { foreground.insert(id) }
        return operation
    }
    /// Retry only after an explicit person action; a changed conflict draft needs a new UUID.
    public func retry(_ id: String) async throws {
        try await access()
        guard let index = ledger.operations.firstIndex(where: { $0.id == id }),
              [.retry, .authentication].contains(ledger.operations[index].state) else {
            throw CarriedError.protocolViolation("This draft needs conflict review or recreation")
        }
        var next = ledger; next.operations[index].state = .queued; next.operations[index].retryAt = nil
        try commit(next)
    }
    public func discard(_ id: String) async throws {
        try await access()
        guard !draining, !foreground.contains(id),
              let index = ledger.operations.firstIndex(where: { $0.id == id }), !sending.contains(index),
              ledger.operations[index].attempts == 0 || ledger.operations[index].removable || (!ledger.operations[index].uncertain && [.retry, .failed, .conflict].contains(ledger.operations[index].state)) else {
            // A lost answer may already have committed remotely. Reconcile that same UUID first.
            throw CarriedError.protocolViolation("Reconcile an uncertain send before discarding it")
        }
        var next = ledger; next.operations[index].state = .discarded; try commit(next)
    }
    public func resetBackoff() async throws {
        try await access()
        var next = ledger
        for index in next.operations.indices where next.operations[index].state == .retry {
            next.operations[index].retryAt = nil
        }
        if next.operations != ledger.operations { try commit(next) }
    }

    /// When the earliest failed send may go again; nil when none waits. The owner wakes itself then:
    /// without that a change stayed until the next unrelated sync (hmobile#443).
    public func nextRetry() async throws -> Date? {
        try await access()
        return ledger.operations.indices.compactMap { index in
            let operation = ledger.operations[index]
            return operation.state == .retry && !blocked(index) ? operation.retryAt : nil
        }.min()
    }

    /// The form joins only its own send. An existing dependency remains queued in order.
    func submit(_ id: String, using client: AppClient) async throws -> SyncWrite? {
        defer { foreground.remove(id) }
        try await access()
        guard let index = ledger.operations.firstIndex(where: { $0.id == id }), !blocked(index) else { return nil }
        let result = try await deliver(index, now: Date(), prepare: { operation throws(HMError) in
            try await self.stageFiles(operation, using: client)
        }, send: sender(client, timeout: 20), direct: true)
        switch result.state {
        case .sent: return result.answer
        case .authentication: throw HMError.unauthenticated(result.message ?? translated("Sign in to send this change"))
        case .failed, .conflict, .discarded:
            if let answer = result.answer { throw HMError.http(answer.status, answer.message ?? translated("The change was refused")) }
            if let refusal = result.refusal { throw refusal }
            throw HMError.transport(result.message ?? translated("The change was refused"))
        default: return nil
        }
    }

    public func drain(using client: AppClient, now: Date = Date()) async throws {
        try await drain(now: now, prepare: { operation throws(HMError) in
            try await self.stageFiles(operation, using: client)
        }, send: sender(client))
        try? await cleanupFiles(using: client)
    }

    private typealias Sender = @Sendable (ViewAction, CarriedOperation, String?, Int?, [String: JSONValue]) async throws(HMError) -> SyncWrite

    private func sender(_ client: AppClient, timeout: TimeInterval = 120) -> Sender {
        return { action, operation, target, rev, form throws(HMError) in
            try await client.syncWrite(action, app: self.store.identity.app, kind: operation.kind,
                id: target, opID: operation.id, baseRev: rev, form: form, query: operation.wire?.query ?? [:], timeout: timeout)
        }
    }

    // Also lets deterministic tests model a lost reply at the transport boundary.
    func drain(now: Date, prepare: @Sendable (CarriedOperation) async throws(HMError) -> Void = { _ in },
               send: @Sendable (ViewAction, CarriedOperation, String?, Int?, [String: JSONValue]) async throws(HMError) -> SyncWrite) async throws {
        try await access()
        guard !draining else { return }
        draining = true
        defer { draining = false }
        let end = ledger.operations.count
        for index in 0..<end {
            try Task.checkCancellation()
            try await access()
            let operation = ledger.operations[index]
            guard !foreground.contains(operation.id), !sending.contains(index), !blocked(index),
                  [.queued, .retry, .authentication, .conflict].contains(operation.state),
                  operation.retryAt.map({ $0 <= now }) ?? true else { continue }
            if operation.state == .conflict, operation.answer?.status != 412 { continue }
            _ = try await deliver(index, now: now, prepare: prepare, send: send, direct: false)
        }
    }

    private func blocked(_ index: Int) -> Bool {
        let operation = ledger.operations[index]
        let target = identity(operation)
        let referenced = localReferences(operation)
        return ledger.operations[..<index].contains { prior in
            guard ![.sent, .discarded].contains(prior.state) else { return false }
            if let target, target == identity(prior) { return true }
            return prior.localID.map(referenced.contains) == true
        }
    }

    private func identity(_ operation: CarriedOperation) -> String? {
        guard let id = operation.target ?? operation.localID else { return nil }
        return operation.kind + "/" + (ledger.aliases[id].flatMap(ItemURI.init)?.id ?? id)
    }

    private func localReferences(_ operation: CarriedOperation) -> Set<String> {
        var ids = Set((operation.query ?? [:]).values.filter { $0.hasPrefix("local:") })
        for key in operation.itemInputs.keys {
            if case .array(let values) = operation.form[key] {
                ids.formUnion(values.compactMap(\.string).filter { $0.hasPrefix("local:") })
            } else if let id = operation.form[key]?.string, id.hasPrefix("local:") {
                ids.insert(id)
            }
        }
        if let target = operation.target, target.hasPrefix("local:") { ids.insert(target) }
        return ids
    }

    private struct Delivery {
        let state: CarriedOperation.State
        let answer: SyncWrite?
        let message: String?
        var refusal: HMError? = nil
        init(_ operation: CarriedOperation) {
            state = operation.state; answer = operation.answer; message = operation.message
        }
    }

    private func deliver(_ index: Int, now: Date, prepare: @Sendable (CarriedOperation) async throws(HMError) -> Void,
                         send: Sender, direct: Bool) async throws -> Delivery {
        var operation = ledger.operations[index]
        guard sending.insert(index).inserted else { return Delivery(operation) }
        defer { sending.remove(index) }
        let action = try JSONDecoder().decode(ViewAction.self, from: operation.action)
        if operation.state == .conflict, let answer = operation.answer {
            guard let next = rebase(operation, action: action, answer: answer) else { return Delivery(operation) }
            try save(next, at: index)
            operation = next
        }
        while true {
            try Task.checkCancellation()
            if operation.wire == nil {
                operation = try freeze(operation, action: action, index: index)
            }
            guard let wire = operation.wire else { return Delivery(operation) }
            operation.attempts += 1
            operation.message = nil
            operation.unreadable = nil
            try save(operation, at: index)
            do throws(HMError) {
                try await prepare(operation)
                try await checkedAccess()
                operation.uncertain = true
                try checkedSave(operation, at: index)
                let answer = try await send(action, operation, wire.target, wire.rev, wire.form)
                try await checkedAccess()
                if let replacement = rebase(operation, action: action, answer: answer) {
                    try checkedSave(replacement, at: index)
                    operation = replacement
                    continue
                }
                var next = ledger
                operation.answer = answer
                operation.retryAt = nil
                operation.uncertain = false
            if answer.accepted {
                if let local = operation.localID {
                    guard let raw = answer.uri, let uri = ItemURI(raw), uri.app == store.identity.app else {
                        throw .decoding("Create answer omitted its server identity")
                    }
                    next.aliases[local] = raw
                }
                if let raw = answer.uri, let uri = ItemURI(raw), let rev = answer.rev,
                   let key = ItemURI.make(app: uri.app, kind: uri.kind, id: uri.id)?.raw {
                    next.revisions[key] = rev
                }
                operation.state = .sent
            } else {
                operation.state = .failed
                operation.message = answer.message
            }
                if direct && answer.status == 409 && answer.stage == nil { operation.state = .discarded }
                next.operations[index] = operation
                do { try commit(next) } catch { throw CarriedReader.error(error) }
                return Delivery(operation)
            } catch {
                operation.message = Self.message(error)
                switch error {
                case .transport, .decoding, .http(408, _), .http(429, _), .http(500...599, _):
                    operation.state = .retry
                    // No connection says nothing about the server, so attempts made offline must not
                    // add up to an hour of waiting once it is back.
                    var longest = 3600.0
                    if case .transport = error { longest = 60 }
                    operation.retryAt = now.addingTimeInterval(min(longest, pow(2, Double(min(operation.attempts, 10))) * 5))
                    if case .decoding = error { operation.unreadable = true }
                case .unauthenticated: operation.state = .authentication; operation.uncertain = false
                default: operation.state = direct ? .discarded : .failed; operation.uncertain = false
                }
                try save(operation, at: index)
                var result = Delivery(operation)
                result.refusal = error
                return result
            }
        }
    }

    private func freeze(_ prior: CarriedOperation, action: ViewAction, index: Int) throws -> CarriedOperation {
        var operation = prior
        var target = operation.target
        if let local = target, local.hasPrefix("local:") {
            guard let uri = ledger.aliases[local].flatMap(ItemURI.init), uri.kind == operation.kind else {
                try block(index, translated("Waiting for the created item's server identity")); return operation
            }
            target = uri.id
        }
        var form = operation.form
        for (key, kind) in operation.itemInputs {
            guard let held = form[key] else { continue }
            let entries: [JSONValue]
            if case .array(let values) = held { entries = values } else { entries = [held] }
            var resolved: [JSONValue] = []
            for entry in entries {
                if let local = entry.string, local.hasPrefix("local:") {
                    guard let uri = ledger.aliases[local].flatMap(ItemURI.init), uri.kind == kind else {
                        try block(index, translated("Waiting for a selected item's server identity")); return operation
                    }
                    resolved.append(.string(uri.id))
                } else { resolved.append(entry) }
            }
            if case .array = held { form[key] = .array(resolved) } else { form[key] = resolved.first }
        }
        let uri = target.flatMap { ItemURI.make(app: store.identity.app, kind: operation.kind, id: $0)?.raw }
        let revision = action.method == "POST" && operation.baseRev == nil ? nil : uri.flatMap { ledger.revisions[$0] }
        var query = operation.query ?? [:]
        for (key, value) in query where value.hasPrefix("local:") {
            guard let kind = operation.queryKinds?[key], let uri = ledger.aliases[value].flatMap(ItemURI.init), uri.kind == kind else {
                try block(index, translated("Waiting for the created choice's server identity")); return operation
            }
            query[key] = uri.id
        }
        operation.wire = .init(target: target, rev: [operation.baseRev, revision].compactMap { $0 }.max(), form: form, query: query.isEmpty ? nil : query)
        return operation
    }

    private func rebase(_ operation: CarriedOperation, action: ViewAction, answer: SyncWrite) -> CarriedOperation? {
        guard answer.status == 412, answer.stage == nil, (operation.rebases ?? 0) < 3,
              ["PATCH", "PUT", "DELETE"].contains(action.method), let wire = operation.wire,
              let base = wire.rev, let revision = answer.rev, revision > base,
              answer.current?.id == wire.target else { return nil }
        var result = CarriedOperation(id: UUID().uuidString, kind: operation.kind, action: operation.action,
            target: operation.target, localID: operation.localID, baseRev: revision, form: operation.form,
            itemInputs: operation.itemInputs, createdAt: operation.createdAt)
        result.rebases = (operation.rebases ?? 0) + 1
        result.files = operation.files; result.query = operation.query; result.queryKinds = operation.queryKinds
        result.wire = .init(target: wire.target, rev: revision, form: wire.form, query: wire.query)
        return result
    }

    private func save(_ operation: CarriedOperation, at index: Int) throws {
        guard !locked else { throw CarriedError.locked }
        var next = ledger; next.operations[index] = operation; try commit(next)
    }
    private func checkedSave(_ operation: CarriedOperation, at index: Int) throws(HMError) {
        do { try save(operation, at: index) } catch { throw CarriedReader.error(error) }
    }
    private func checkedAccess() async throws(HMError) {
        do { try await access() } catch { throw CarriedReader.error(error) }
    }
    private static func message(_ error: HMError) -> String {
        switch error {
        case .http(_, let message), .forbidden(let message), .unauthenticated(let message), .transport(let message): message
        case .decoding(let detail): "The server's answer could not be read (\(detail))."
        default: String(describing: error)
        }
    }
    /// Explicitly replace a refused draft, or recreate a deleted item through an entity action.
    @discardableResult
    public func replaceDraft(_ id: String, action: ViewAction, form: [String: JSONValue]) async throws -> CarriedOperation {
        try await access()
        guard !draining, sending.isEmpty, foreground.isEmpty,
              let index = ledger.operations.firstIndex(where: { $0.id == id }), let snapshot = try await store.current() else { throw CarriedError.unavailable }
        let prior = ledger.operations[index]
        let old = try JSONDecoder().decode(ViewAction.self, from: prior.action)
        let recreating = prior.answer?.status == 410
        guard [.failed, .conflict].contains(prior.state), !prior.uncertain,
              snapshot.declaration.kinds.contains(prior.kind), !action.many,
              FileResource.relative(action.path.replacingOccurrences(of: "{id}", with: "item")),
              Set(form.keys).isSubset(of: Set(action.form.map(\.key))),
              !action.form.contains(where: { $0.type == .secret && form[$0.key] != nil }),
              recreating ? action.onEntity && action.method == "POST" && !old.isDelete : action.id == old.id && action.method == old.method && action.path == old.path else {
            throw CarriedError.protocolViolation("Review the declared action before replacing this draft")
        }
        let (form, files) = try attachmentForm(action, form: form, prior: prior.files ?? [])
        var replacement = CarriedOperation(id: UUID().uuidString, kind: prior.kind, action: try Self.encoded(action),
            target: recreating ? nil : prior.target,
            localID: prior.localID ?? (action.onEntity ? "local:" + UUID().uuidString : nil),
            baseRev: recreating ? nil : prior.answer?.rev ?? prior.baseRev, form: form,
            itemInputs: Self.itemInputs(action), createdAt: Date())
        replacement.files = files.isEmpty ? nil : files
        replacement.query = prior.query; replacement.queryKinds = prior.queryKinds
        var next = ledger; next.operations[index].state = .discarded
        next.operations.insert(replacement, at: index + 1)
        try commit(next)
        return replacement
    }
    private static func encoded(_ action: ViewAction) throws -> Data {
        let raw: [String: JSONValue] = ["id": .string(action.id), "label": .object(["en": .string(action.label.text(in: "en"))]),
            "method": .string(action.method), "path": .string(action.path), "form": .array([])]
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(raw)
    }
    private static func itemInputs(_ action: ViewAction) -> [String: String] {
        action.form.reduce(into: [:]) { result, field in
            if [.other("item"), .other("items")].contains(field.type), let kind = field.itemKind { result[field.key] = kind }
        }
    }
    private func fileURL(_ id: String) -> URL { disk.directory.appendingPathComponent("attachments/" + id) }
    private func attachmentForm(_ action: ViewAction, form: [String: JSONValue], prior: [CarriedAttachment] = []) throws -> ([String: JSONValue], [CarriedAttachment]) {
        var form = form, files: [CarriedAttachment] = []
        for field in action.form where field.type == .other("file") {
            guard let value = form[field.key] else { continue }
            let selections: [JSONValue] = if field.fileMany == true, case .array(let values) = value { values } else { [value] }
            guard !selections.isEmpty, field.fileMany == true || selections.count == 1 else { throw CarriedError.protocolViolation("Review the file selection") }
            var selected: [CarriedAttachment] = []
            for value in selections {
                guard let token = value.string else { throw CarriedError.protocolViolation("Review the file selection") }
                let id = token.hasPrefix("picked:") ? String(token.dropFirst(7)) : token
                guard let file = ledger.picks?[id], file.key == field.key,
                      prior.contains(file) || (token.hasPrefix("picked:") && !ledger.operations.contains(where: { ($0.files ?? []).contains { $0.id == id } })),
                      field.fileMaxBytes.map({ file.bytes <= $0 }) ?? true,
                      field.fileAccepts.map({ $0.contains { $0 == file.mime || $0 == file.mime.components(separatedBy: "/")[0] + "/*" } }) ?? true else {
                    throw CarriedError.protocolViolation("Pick a new file meeting this field's type and size limits")
                }
                selected.append(file)
            }
            guard Set(selected.map(\.id)).count == selected.count else { throw CarriedError.protocolViolation("The file selection repeats a file") }
            files += selected
            form[field.key] = field.fileMany == true ? .array(selected.map { .string($0.id) }) : .string(selected[0].id)
        }
        return (form, files)
    }
    private func stageFiles(_ operation: CarriedOperation, using client: AppClient) async throws(HMError) {
        do {
            guard let files = operation.files, !files.isEmpty else { return }
            guard let declaration = try await store.declaration() else { throw CarriedError.unavailable }
            for file in files {
                try await access()
                let (hash, bytes) = try CarriedDisk.hash(fileURL(file.id))
                guard hash == file.sha256, bytes == file.bytes else { throw CarriedError.integrity("A pending attachment is missing or damaged") }
                let reply = try await client.stageFile(declaration, id: file.id, file: fileURL(file.id), filename: file.name, mime: file.mime)
                guard reply.status != 409 else { throw HMError.http(409, "The staged UUID holds other bytes; the draft and original file were retained") }
            }
        } catch let error as CarriedError { throw .contract([error.localizedDescription]) }
        catch { throw CarriedReader.error(error) }
    }
    /// Discard remains durable offline. Delete remote stages before dropping their owned bytes.
    private func cleanupFiles(using client: AppClient) async throws {
        try await access(); guard !draining else { return }
        let active = Set(ledger.operations.filter { $0.state != .discarded }.flatMap { ($0.files ?? []).map(\.id) })
        let unused = ledger.operations.filter { $0.state == .discarded }.flatMap { $0.files ?? [] }.filter { !active.contains($0.id) && ledger.picks?[$0.id] != nil }
        guard !unused.isEmpty, let declaration = try await store.declaration() else { return }
        for file in unused {
            try await access(); try await client.deleteStage(declaration, id: file.id); try await access()
            var next = ledger; next.picks?[file.id] = nil; try commit(next)
            try? FileManager.default.removeItem(at: fileURL(file.id))
        }
    }
    private func block(_ index: Int, _ message: String) throws {
        var next = ledger; next.operations[index].message = message; try commit(next)
    }
    private func commit(_ next: Ledger) throws { try disk.write(next, "outbox.json"); ledger = next }
}
