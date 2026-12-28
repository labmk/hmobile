import Foundation

public struct SettingChoice: Decodable, Equatable, Sendable {
    public let value: String
    public let fills: [String: JSONValue]?
    public let at: [Double]?
    public init(value: String, fills: [String: JSONValue]? = nil, at: [Double]? = nil) {
        self.value = value
        self.fills = fills
        self.at = at
    }
}

public struct SettingAction: Decodable, Equatable, Sendable {
    public let label: String
    public let url: String
    public let sends: [String]
}

public struct SettingProposal: Decodable, Sendable {
    public let value: JSONValue
    public let note: String?
}

/// Settings can carry household information. Keep both the initial request and its body at the
/// selected HMC, including when a declared route redirects.
final class SettingsRequestDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

extension HMCClient {
    public func settingChoices(_ field: Setting, schema: SettingsSchema,
                               values: [String: JSONValue]) async throws(HMError) -> [SettingChoice] {
        struct Answer: Decodable { let choices: [SettingChoice] }
        guard field.type == .string, let path = field.choicesURL else {
            throw .http(400, translated("Choices unavailable"))
        }
        let inputs = values.filter { pair in
            schema.settings.contains { $0.key == pair.key && $0.type != .secret }
        }
        let url = try Self.settingsURL(path, origin: origin, inputs: inputs)
        let data = try await HTTP.authorized(URLRequest(url: url), auth: self, http: http,
                                             delegate: SettingsRequestDelegate())
        return try HTTP.decode(Answer.self, data).choices
    }

    public func settingProposal(_ field: Setting, schema: SettingsSchema,
                                values: [String: JSONValue]) async throws(HMError) -> SettingProposal {
        guard field.isWritable, [.string, .int, .url].contains(field.type), let action = field.action else {
            throw .http(400, translated("Proposal unavailable"))
        }
        var body: [String: JSONValue] = [:]
        for key in action.sends {
            guard schema.settings.contains(where: { $0.key == key && $0.type != .secret }) else {
                throw .http(400, "Unsupported proposal input")
            }
            body[key] = values[key] ?? .null
        }
        var request = URLRequest(url: try Self.settingsURL(action.url, origin: origin, inputs: [:]))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(body)
        let data = try await HTTP.authorized(request, auth: self, http: http, delegate: SettingsRequestDelegate())
        let proposal = try HTTP.decode(SettingProposal.self, data)
        guard field.type == .int ? proposal.value.int != nil : proposal.value.string != nil else {
            throw .decoding("Invalid proposal value")
        }
        return proposal
    }

    nonisolated static func settingsURL(_ template: String, origin: URL,
                                        inputs: [String: JSONValue]) throws(HMError) -> URL {
        let invalid = HMError.http(400, "Invalid settings route")
        let variables = template.ranges(of: /\{[A-Za-z0-9_]+\}/)
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        var path = template
        for range in variables.reversed() {
            let key = String(template[range].dropFirst().dropLast())
            guard let value = inputs[key], let raw = value.string ?? value.int.map(String.init),
                  let encoded = raw.addingPercentEncoding(withAllowedCharacters: allowed) else { throw invalid }
            path.replaceSubrange(range, with: encoded)
        }
        guard path.hasPrefix("/"), !path.hasPrefix("//"), !path.contains("\\"),
              !path.contains("{"), !path.contains("}"),
              let route = URLComponents(string: path), route.host == nil, route.scheme == nil,
              route.fragment == nil, !route.path.contains("\\"),
              !route.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              var destination = URLComponents(url: origin, resolvingAgainstBaseURL: false)
        else { throw invalid }
        destination.percentEncodedPath = route.percentEncodedPath
        destination.percentEncodedQuery = route.percentEncodedQuery
        destination.fragment = nil
        guard let url = destination.url else { throw invalid }
        return url
    }
}
