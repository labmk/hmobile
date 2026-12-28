import HMSDK
import SwiftUI

struct SignInView: View {
    @Environment(Session.self) private var session
    @State private var origin = ""
    @State private var user = ""
    @State private var passphrase = ""
    @State private var busy = false
    @State private var error: String?
    @State private var supported = false
    @State private var browser = BrowserSignIn()
    @State private var webTask: Task<Void, Never>?


    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Username", text: $user).disabled(busy)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    MomentaryPassphraseField(text: $passphrase, submit: submit)
                        .frame(minHeight: 44)
                        .disabled(busy)
                } header: {
                    // HMC's mark and wordmark, as on its own sign-in page.
                    HStack(spacing: 12) {
                        HMCMark(size: 44)
                        Text("HMC").font(.largeTitle.bold()).foregroundStyle(.primary)
                    }
                    .textCase(nil)
                    .padding(.bottom, 12)
                }
                Section {
                    TextField("HMC address", text: $origin).disabled(busy)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Server")
                } footer: {
                    Text("HTTPS is used when no address prefix is entered.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(.red) }
                }
                Section {
                    Button(action: submit) {
                        HStack {
                            Text("Sign in")
                            Spacer()
                            if busy { WorkProgress() }
                        }
                        .frame(minHeight: 44)
                    }
                    .disabled(busy || user.isEmpty || passphrase.isEmpty)
                    if supported {
                        Button("Sign in with a passkey", systemImage: "person.badge.key") { signInWithBrowser() }
                            .frame(minHeight: 44).disabled(busy)
                            .accessibilityIdentifier("hm.signin.passkey")
                    }
                    if busy, webTask != nil { Button("Cancel sign-in") { webTask?.cancel(); browser.cancel() } }
                } footer: {
                    Text("HMC \(Build.version)")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg)
        }
        .tint(Theme.accentText)
        .onAppear { if origin.isEmpty { origin = session.origin.absoluteString } }
        .task(id: origin) {
            supported = false
            guard let url = ServerAddress.url(origin) else { return }
            do {
                let capability = try await HMCClient(origin: url, store: MemoryCredentialStore()).appSignInSupport()
                guard !Task.isCancelled else { return }
                supported = capability.available && (try? WebSignIn(origin: url)) != nil
            } catch { /* Older or unreachable HMC still permits passphrase sign-in. */ }
        }
        .workIndicator(busy, translated("Signing in"))
        .onDisappear { webTask?.cancel(); browser.cancel() }
    }

    private func signInWithBrowser() {
        guard !busy, supported, let url = ServerAddress.url(origin) else { return }
        busy = true; error = nil; passphrase = ""
        webTask = Task { @MainActor in
            defer { busy = false; webTask = nil }
            do {
                let attempt = try WebSignIn(origin: url)
                guard let callback = try await browser.open(attempt), !Task.isCancelled else { return }
                try await session.finishWebSignIn(attempt, callback: callback)
            } catch is CancellationError { }
            catch let error as HMError { self.error = Self.message(error) }
            catch { self.error = translated("HMC sign-in could not finish. Please try again.") }
        }
    }

    private func submit() {
        guard !busy, !user.isEmpty, !passphrase.isEmpty else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            do throws(HMError) {
                try await session.signIn(origin: origin, user: user, passphrase: passphrase)
                passphrase = ""
            } catch {
                self.error = Self.message(error)
            }
        }
    }

    static func message(_ e: HMError) -> String {
        switch e {
        case .unauthenticated: translated("Wrong username or passphrase.")
        case .http(429, _): translated("Too many attempts. Wait a minute and try again.")
        case .transport(let m): translated("The request did not complete: \(m)\nFor a change, check its current state before retrying.")
        case .forbidden(let m), .http(_, let m), .decoding(let m): m
        case .contract(let ms): ms.joined(separator: "\n")
        }
    }
}
