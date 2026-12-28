import Foundation

/// Every failure the SDK reports. Non-2xx bodies are `{"error": "<text>"}` (spec §5).
public enum HMError: Error, Sendable, Equatable {
    /// 401 after the one refresh attempt, or no session: sign in again.
    case unauthenticated(String)
    /// 403: signed in, not allowed here.
    case forbidden(String)
    /// Any other non-2xx status.
    case http(Int, String)
    /// A contract document that fails the pinned schema or §1 rules.
    case contract([String])
    /// A 2xx body that is not the shape the spec gives.
    case decoding(String)
    /// The request never got an HTTP answer.
    case transport(String)
}
