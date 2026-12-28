import Foundation

/// HMArchive's Folders and Review (hmarchivist `docs/architecture.md`, "The phone's folders"): one folder with its
/// documents, what waits for an answer, and every folder a document can go to.
public struct ArchiveShelf: Sendable, Equatable, Codable, Identifiable {
    public let path: String, name: String, total: Int
    /// Of the unsorted folder: how many of its documents Review asks about.
    public let asks: Int?
    public var id: String { path }

    public init(path: String, name: String, total: Int, asks: Int? = nil) {
        (self.path, self.name, self.total, self.asks) = (path, name, total, asks)
    }
}

/// A folder's path as people read it, and the parts of one.
public enum ArchivePath {
    public static func words(_ path: String) -> String { path.split(separator: "/").joined(separator: " / ") }
    public static func name(_ path: String) -> String { path.split(separator: "/").last.map(String.init) ?? "" }
    public static func parent(_ path: String) -> String { path.split(separator: "/").dropLast().joined(separator: "/") }
    /// Directly inside `path`, not deeper.
    public static func holds(_ path: String, _ child: String) -> Bool { !child.isEmpty && child != path && parent(child) == path }
}

public struct ArchiveDocument: Sendable, Equatable, Codable, Identifiable {
    public let id: String, title: String
    public let sender: String?, date: String?, folder: String?, state: String?, problem: String?
    /// Where its first page is drawn; nil for a file that has none.
    public let picture: String?
    /// Of Review: the folder others from this sender went to.
    public let likely: String?
    /// Of a search in the text.
    public let snippet: String?
    public var unread: Bool { state == "failed" }
}

public struct ArchiveFolder: Sendable, Equatable, Codable {
    public let path: String, name: String, about: String?, total: Int
    public let folders: [ArchiveShelf]
    public let lost: ArchiveShelf?
    public var documents: [ArchiveDocument]
    public var next: String?
    public let persons: [String], kinds: [String]
    public let asks: Int
    /// Another app takes documents.
    public let send: Bool
}

public struct ArchiveChoices: Sendable, Equatable, Decodable {
    public var folders: [ArchiveShelf]
    public let recent: [String]
    public let likely: String?

    public func inside(_ path: String) -> [ArchiveShelf] { folders.filter { ArchivePath.holds(path, $0.path) } }
    /// By the folder's own name first, then by where it stands.
    public func named(_ words: String) -> [ArchiveShelf] {
        let q = words.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let hits = folders.filter { $0.name.localizedStandardContains(q) }
        return hits + folders.filter { f in ArchivePath.words(f.path).localizedStandardContains(q) && !hits.contains(f) }
    }
}

public struct ArchiveReview: Sendable, Equatable, Decodable {
    public struct NewFolder: Sendable, Equatable, Decodable { public let path: String, text: String }
    public let count: Int
    public let documents: [ArchiveDocument]
    public let folders: [NewFolder]
}

public struct ArchiveFound: Sendable, Equatable, Decodable {
    public let folders: [ArchiveShelf]
    public let names: [ArchiveDocument], texts: [ArchiveDocument]
    public var isEmpty: Bool { folders.isEmpty && names.isEmpty && texts.isEmpty }
}

public struct ArchiveOutcome: Sendable, Equatable, Decodable {
    public struct Refusal: Sendable, Equatable, Decodable { public let id: String, message: String? }
    public let done: [String]
    public let refused: [Refusal]
    public let asks: Int
    /// The senders whose next document goes to this folder by itself.
    public let rule: [String]?
    public let days: Int?
}

/// What narrows and orders a folder's documents.
public struct ArchiveLook: Sendable, Equatable, Hashable {
    public var byDate = false, person = "", kind = ""
    public init() {}
    public var narrowed: Bool { !person.isEmpty || !kind.isEmpty }
    func query(_ path: String, after: String?) -> [String: String] {
        ["path": path, "order": byDate ? "date" : "", "person": person, "kind": kind, "after": after ?? ""].filter { !$0.value.isEmpty }
    }
}

extension AppClient {
    /// 404 with nothing kept from an HMArchive that has no such routes yet; a folder that is gone answers 404 too.
    public func archiveFolder(_ path: String, look: ArchiveLook, after: String? = nil) async throws(HMError) -> ArchiveFolder {
        try HTTP.decode(ArchiveFolder.self, try await send("GET", "api/hm/folders", query: look.query(path, after: after)).1)
    }
    public func archiveChoices(document: String?) async throws(HMError) -> ArchiveChoices {
        try HTTP.decode(ArchiveChoices.self, try await send("GET", "api/hm/folders/all", query: document.map { ["document": $0] } ?? [:]).1)
    }
    public func archiveReview() async throws(HMError) -> ArchiveReview {
        try HTTP.decode(ArchiveReview.self, try await send("GET", "api/hm/review").1)
    }
    public func archiveFind(_ words: String) async throws(HMError) -> ArchiveFound {
        try HTTP.decode(ArchiveFound.self, try await send("GET", "api/hm/find", query: ["q": words]).1)
    }
    /// `key` names one change, here and below, so a repeat after a lost answer is not a second one.
    public func archiveNewFolder(in path: String, name: String, key: String) async throws(HMError) -> ArchiveShelf {
        try HTTP.decode(ArchiveShelf.self, try await change("folder", ["path": .string(path), "name": .string(name)], key))
    }
    public func archiveAbout(_ path: String, text: String, key: String) async throws(HMError) {
        _ = try await change("about", ["path": .string(path), "text": .string(text)], key)
    }
    public func archiveMove(_ ids: [String], to folder: String, key: String) async throws(HMError) -> ArchiveOutcome {
        try HTTP.decode(ArchiveOutcome.self, try await change("move", ["ids": .array(ids.map(JSONValue.string)), "folder": .string(folder)], key))
    }
    public func archiveTrash(_ ids: [String], key: String) async throws(HMError) -> ArchiveOutcome {
        try HTTP.decode(ArchiveOutcome.self, try await change("trash", ["ids": .array(ids.map(JSONValue.string))], key))
    }
    public func archiveReadAgain(_ id: String, key: String) async throws(HMError) {
        _ = try await send("POST", Self.path("api/hm/items/item/{id}", id), body: [:], headers: ["Idempotency-Key": key])
    }

    private func change(_ what: String, _ body: [String: JSONValue], _ key: String) async throws(HMError) -> Data {
        try await send("POST", "api/hm/items/" + what, body: body, headers: ["Idempotency-Key": key]).1
    }
}

extension Item {
    /// An answer kept on this device as the list store keeps an item, and read back.
    public static func keeping<T: Encodable>(_ value: T) -> Item? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode([String: JSONValue].self, from: $0) }.map { Item(id: "kept", values: $0) }
    }
    public func decoded<T: Decodable>(_ type: T.Type) -> T? {
        (try? JSONEncoder().encode(self)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
