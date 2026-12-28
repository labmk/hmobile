import Foundation

/// Optional item-action preparation (contract §13). Reading this never saves an item.
public struct PreparedForm: Sendable, Equatable {
    public let values: [String: JSONValue]
    public let proposals: [String: String]

    static func parse(_ data: Data, for action: ViewAction) throws(HMError) -> Self {
        let body = try HTTP.decode([String: JSONValue].self, data)
        guard Set(body.keys) == ["values", "proposals"],
              case .object(let values)? = body["values"],
              case .object(let raw)? = body["proposals"] else {
            throw .decoding("A prepared form requires values and proposals maps")
        }
        var proposals: [String: String] = [:]
        for (key, value) in values {
            guard let field = action.form.first(where: { $0.key == key }), Self.valid(value, for: field) else {
                throw .decoding("Invalid prepared form value for \(key)")
            }
        }
        for (key, value) in raw {
            guard action.form.contains(where: { $0.key == key && $0.type == .string }),
                  case .string(let text) = value else {
                throw .decoding("A proposal must be text for a string form input")
            }
            proposals[key] = text
        }
        return Self(values: values, proposals: proposals)
    }

    private static func valid(_ value: JSONValue, for field: Setting) -> Bool {
        switch field.type {
        case .string, .url: return value.string != nil
        case .int: return value.int != nil
        case .bool: return value.bool != nil
        case .enum: return value.string.map { field.choices?.contains($0) == true } ?? false
        case .date:
            guard let s = value.string, s.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#, options: .regularExpression) != nil else { return false }
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.calendar = Calendar(identifier: .gregorian)
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = "yyyy-MM-dd"
            f.isLenient = false
            return f.date(from: s).map { f.string(from: $0) == s } ?? false
        case .datetime:
            guard let s = value.string, s.contains("T"),
                  s.range(of: #"(Z|[+-][0-9]{2}:[0-9]{2})$"#, options: .regularExpression) != nil else { return false }
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if f.date(from: s) != nil { return true }
            f.formatOptions = [.withInternetDateTime]
            return f.date(from: s) != nil
        case .other("item"): return field.itemKind != nil && value.string?.isEmpty == false
        case .secret, .purpose, .other: return false
        }
    }
}

extension AppClient {
    /// POST {} after an explicit tap. Failure or cancellation never falls back to perform().
    public func prepare(_ action: ViewAction, _ id: String) async throws(HMError) -> PreparedForm {
        guard let path = action.prepare else { throw .contract(["Action has no preparation endpoint"]) }
        return try PreparedForm.parse(try await send("POST", Self.path(path, id), body: [:]).1, for: action)
    }
}
