import AuthenticationServices
import HMSDK
import UIKit

/// Retains exactly one system authentication session. No tokens or verifier enter a URL callback.
@MainActor final class BrowserSignIn: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var generation: UUID?
    private var session: ASWebAuthenticationSession?
    private var continuation: CheckedContinuation<URL?, Error>?

    func open(_ attempt: WebSignIn) async throws -> URL? {
        try Task.checkCancellation()
        cancel()
        let generation = UUID(); self.generation = generation
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let session = ASWebAuthenticationSession(url: attempt.authorizationURL, callbackURLScheme: "hmobile") { [weak self] url, error in
                    Task { @MainActor in
                        guard self?.generation == generation else { return }
                        if let error, (error as? ASWebAuthenticationSessionError)?.code != .canceledLogin { self?.finish(.failure(error)) }
                        else { self?.finish(.success(url)) }
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                self.session = session
                if !session.start() { finish(.failure(HMError.transport(translated("Cannot open HMC sign-in. Please try again.")))) }
            }
        } onCancel: { Task { @MainActor [weak self] in if self?.generation == generation { self?.cancel() } } }
    }
    func cancel() {
        session?.cancel(); finish(.success(nil))
    }
    private func finish(_ result: Result<URL?, Error>) {
        let pending = continuation; continuation = nil; session = nil; generation = nil
        pending?.resume(with: result)
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
}
