import Foundation

/// What HMeme's Make a meme reads and writes (`api/create/`, hmedia's own routes, not the app
/// contract's): backgrounds to write on, the household's saved ones, and the finished picture.
/// The words are drawn on the phone, as the web draws them in the browser.
public struct MemeBackground: Sendable, Equatable, Decodable, Identifiable {
    public enum Kind: String, Sendable { case colour, mine, template, photo }
    public let kind: Kind
    public let name: String
    /// A saved template's number; its file is read from this app, never through the link fetcher,
    /// which refuses an address on the household's network.
    public let template: Int?
    public let url: String?
    public let thumb: String?
    public let colour: String?
    /// Openverse asks for credit on most of its pictures.
    public let licence: String?
    public let creator: String?

    public var id: String { kind.rawValue + "/" + (template.map(String.init) ?? url ?? colour ?? name) }
    /// The file of a saved template, relative to the app.
    public var file: String? { kind == .mine ? template.map { "api/create/templates/\($0)/file" } : nil }
    public var credit: String? {
        let words = [licence, creator].compactMap { $0 }.filter { !$0.isEmpty }
        return words.isEmpty ? nil : words.joined(separator: " · ")
    }

    private enum Keys: String, CodingKey { case kind, name, id, url, thumb, colour, licence, creator }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        let word = try c.decode(String.self, forKey: .kind)
        guard let kind = Kind(rawValue: word) else {
            throw DecodingError.dataCorruptedError(forKey: .kind, in: c, debugDescription: "Unknown background \(word)")
        }
        self.kind = kind
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        template = try c.decodeIfPresent(Int.self, forKey: .id)
        url = try c.decodeIfPresent(String.self, forKey: .url)
        thumb = try c.decodeIfPresent(String.self, forKey: .thumb)
        colour = try c.decodeIfPresent(String.self, forKey: .colour)
        licence = try c.decodeIfPresent(String.self, forKey: .licence)
        creator = try c.decodeIfPresent(String.self, forKey: .creator)
    }
}

public struct MadeMeme: Sendable, Equatable, Decodable {
    public let id: Int
    /// The same picture was there already, and nothing new was stored.
    public let duplicate: Bool
}

extension AppClient {
    /// One it does not know is left out; the rest still draw.
    private struct Lossy: Decodable {
        let value: MemeBackground?
        init(from decoder: Decoder) throws { value = try? MemeBackground(from: decoder) }
    }

    /// Pictures to write on for some words, or the usual ones for none.
    public func memeBackgrounds(_ words: String) async throws(HMError) -> [MemeBackground] {
        struct Answer: Decodable { let backgrounds: [Lossy] }
        let q = words.trimmingCharacters(in: .whitespacesAndNewlines)
        let (_, data) = try await send("GET", "api/create/backgrounds", query: q.isEmpty ? [:] : ["q": q])
        return try HTTP.decode(Answer.self, data).backgrounds.compactMap(\.value)
    }

    /// The household's own templates.
    public func memeTemplates() async throws(HMError) -> [MemeBackground] {
        struct Answer: Decodable { let templates: [Lossy] }
        return try HTTP.decode(Answer.self, try await send("GET", "api/create/templates").1).templates.compactMap(\.value)
    }

    /// A picture elsewhere on the internet, fetched by the app: it checks the address and the file.
    public func memePicture(link: String) async throws(HMError) -> Data {
        struct Answer: Decodable { let data_url: String }
        let answer = try HTTP.decode(Answer.self, try await form("api/create/background", fields: ["url": link]))
        guard let comma = answer.data_url.firstIndex(of: ","),
              let data = Data(base64Encoded: String(answer.data_url[answer.data_url.index(after: comma)...])) else {
            throw .decoding("The app returned no picture")
        }
        return data
    }

    /// Saves the finished picture. The words go with it: the app searches what was typed.
    public func saveMeme(_ png: Data, words: String) async throws(HMError) -> MadeMeme {
        try HTTP.decode(MadeMeme.self, try await form("api/create/", fields: ["caption": words], file: png))
    }

    private func form(_ rel: String, fields: [String: String], file: Data? = nil) async throws(HMError) -> Data {
        let boundary = "hm-" + UUID().uuidString
        var body = Data()
        for (key, value) in fields.sorted(by: { $0.key < $1.key }) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
        }
        if let file {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"created.png\"\r\nContent-Type: image/png\r\n\r\n".utf8))
            body.append(file)
            body.append(Data("\r\n".utf8))
        }
        body.append(Data("--\(boundary)--\r\n".utf8))
        var request = URLRequest(url: resolve(rel, against: base))
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        guard let auth else { throw .unauthenticated(translated("Sign in to make a meme")) }
        let (status, data) = try await HTTP.authorizedWithStatus(request, auth: auth, http: http)
        guard status != 502 else { throw HTTP.error(status, data) }
        return data
    }
}
