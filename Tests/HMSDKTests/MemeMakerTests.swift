import Foundation
import Testing
@testable import HMSDK

/// HMeme's `api/create/` (hmedia `backend/app/api/create.py`): the requests as it reads them.
private final class MemeWire: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var asked: [(method: String, url: String, type: String, body: Data)] = []
    nonisolated(unsafe) static var answer: (Int, String) = (200, "{}")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let s = request.httpBodyStream {
            s.open(); defer { s.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let n = s.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[0..<n]) }
        }
        Self.asked.append((request.httpMethod ?? "", request.url!.absoluteString, request.value(forHTTPHeaderField: "Content-Type") ?? "", body))
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: Self.answer.0, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(Self.answer.1.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}

    struct Token: AccessTokenProvider {
        func accessToken() async throws(HMError) -> String { "t" }
        func renew(after token: String) async throws(HMError) -> String { "t" }
    }
    static func client(_ status: Int, _ body: String) -> AppClient {
        (asked, answer) = ([], (status, body))
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [MemeWire.self]
        return AppClient(base: URL(string: "https://hmc.invalid/hmeme/")!, auth: Token(), session: URLSession(configuration: c))
    }
}

@Suite(.serialized) struct MemeMakerTests {
    @Test func backgroundsKeepWhatTheyKnowAndTheirCredit() async throws {
        let app = MemeWire.client(200, """
        {"backgrounds":[
          {"kind":"colour","name":"white","colour":"#ffffff"},
          {"kind":"mine","id":7,"name":"Ours","keywords":"","url":"/api/create/templates/7/file","can_delete":true},
          {"kind":"template","name":"Dog","url":"https://pictures.invalid/dog.jpg","width":null,"boxes":2},
          {"kind":"photo","name":"Cat","url":"https://pictures.invalid/c.jpg","thumb":"https://pictures.invalid/t.jpg","licence":"BY-SA","creator":"Invented"},
          {"kind":"hologram","name":"Later"}], "sources":[]}
        """)
        let found = try await app.memeBackgrounds(" cat & dog ")
        #expect(found.map(\.kind) == [.colour, .mine, .template, .photo])
        #expect(found[1].file == "api/create/templates/7/file")
        #expect(found[2].file == nil && found[2].credit == nil)
        #expect(found[3].credit == "BY-SA · Invented" && found[3].thumb == "https://pictures.invalid/t.jpg")
        #expect(MemeWire.asked.map(\.url) == ["https://hmc.invalid/hmeme/api/create/backgrounds?q=cat%20%26%20dog"])
    }

    @Test func aLinkComesBackAsAPicture() async throws {
        let app = MemeWire.client(200, #"{"data_url":"data:image/png;base64,SGk="}"#)
        #expect(try await app.memePicture(link: "https://pictures.invalid/a?b=1&c=2") == Data("Hi".utf8))
        let sent = try #require(MemeWire.asked.first)
        #expect(sent.method == "POST" && sent.url == "https://hmc.invalid/hmeme/api/create/background")
        #expect(sent.type.hasPrefix("multipart/form-data; boundary="))
        #expect(String(decoding: sent.body, as: UTF8.self).contains("name=\"url\"\r\n\r\nhttps://pictures.invalid/a?b=1&c=2\r\n"))
    }

    @Test func aRefusedLinkSaysWhy() async throws {
        let app = MemeWire.client(400, #"{"detail":"That link is not an image."}"#)
        await #expect(throws: HMError.http(400, "That link is not an image.")) { _ = try await app.memePicture(link: "https://pictures.invalid/") }
    }

    @Test func savingSendsThePictureAndEveryLineOfItsWords() async throws {
        let app = MemeWire.client(200, #"{"id":12,"duplicate":false,"message":"Saved"}"#)
        #expect(try await app.saveMeme(Data("PNG".utf8), words: "КТО СЪЕЛ\nthe cake") == MadeMeme(id: 12, duplicate: false))
        let sent = try #require(MemeWire.asked.first), body = String(decoding: sent.body, as: UTF8.self)
        #expect(sent.url == "https://hmc.invalid/hmeme/api/create/")
        #expect(body.contains("name=\"caption\"\r\n\r\nКТО СЪЕЛ\nthe cake\r\n"))
        #expect(body.contains("name=\"file\"; filename=\"created.png\"\r\nContent-Type: image/png\r\n\r\nPNG\r\n--"))
        #expect(body.hasSuffix("--\r\n"))
    }
}
