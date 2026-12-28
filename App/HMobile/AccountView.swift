import HMSDK
import SwiftUI

/// The signed-in person's own account, native (hmobile#14, contract 1.12): HMC's `/_hmc/account`
/// page over `GET/PATCH /_hmc/api/account` and `POST .../account/passphrase`. The display name is an
/// administrator's to change (People), so it is read-only here. On a 404 from the first load (HMC
/// without 1.12) the screen becomes HMC's web page.
struct AccountView: View {
    @Environment(Session.self) private var session
    @State private var account: Account?
    @State private var email = ""
    @State private var current = ""
    @State private var new = ""
    @State private var again = ""
    @State private var busy = false
    @State private var error: String?
    @State private var emailNote: String?
    @State private var passphraseNote: String?
    @State private var fallback = false
    @State private var passkeysAvailable = false
    @State private var showsProfileSettings = false

    var body: some View {
        if fallback {
            WebAppView(title: HMCPage.account.title, url: HMCPage.account.url(in: session.origin))
        } else {
            form
        }
    }

    private var form: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(Theme.danger) }
            }
            if let account {
                Section {
                    LabeledContent("Handle", value: account.handle)
                    LabeledContent("Name", value: account.display)
                    if account.isAdmin { LabeledContent("Role", value: translated("Administrator")) }
                } footer: {
                    Text("Ask an administrator to change it.")
                }
                Section {
                    Button("Profile settings") { showsProfileSettings = true }
                        .frame(minHeight: 44)
                }
                if passkeysAvailable {
                    Section { NavigationLink("Passkeys") { PasskeysView() }.accessibilityIdentifier("hm.account.passkeys") }
                }
                Section {
                    TextField("Email", text: $email)
                        .textContentType(.emailAddress)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 44)
                    Button("Save email") { Task { await saveEmail() } }
                        .frame(minHeight: 44)
                        .disabled(busy || email.trimmingCharacters(in: .whitespaces) == account.email)
                } header: {
                    Text("Email")
                } footer: {
                    Text(emailNote ?? translated("Leave it empty to remove it."))
                }
                Section {
                    SecureField("Current passphrase", text: $current)
                        .textContentType(.password).frame(minHeight: 44)
                    SecureField("New passphrase", text: $new)
                        .textContentType(.newPassword).frame(minHeight: 44)
                    SecureField("Repeat new passphrase", text: $again)
                        .textContentType(.newPassword).frame(minHeight: 44)
                    Button("Change passphrase") { Task { await changePassphrase() } }
                        .frame(minHeight: 44)
                        .disabled(busy || current.isEmpty || new.isEmpty || new != again)
                } header: {
                    Text("Passphrase")
                } footer: {
                    if let passphraseNote {
                        Text(passphraseNote)
                    } else if !again.isEmpty && new != again {
                        Text("The two new passphrases differ.").foregroundStyle(Theme.danger)
                    } else {
                        Text("Changing it signs you out on your other devices.")
                    }
                }
            } else if error == nil {
                Section { HStack { Spacer(); WorkProgress(); Spacer() } }
            }
        }
        .paperPageTitle(translated("Account"))
        .navigationDestination(isPresented: $showsProfileSettings) {
            WebAppView(title: translated("Profile settings"), url: HMCPage.account.url(in: session.origin),
                       backLabel: translated("Account"), onBack: { showsProfileSettings = false })
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .workIndicator(busy, translated("Saving account"))
        .refreshable { await load() }
        .task {
            if account == nil { await load() }
            if let support = try? await session.client.appSignInSupport() { passkeysAvailable = !(support.passkeyRPID ?? "").isEmpty }
        }
    }

    private func load() async {
        do {
            let a = try await session.client.account()
            account = a
            email = a.email
            error = nil
        } catch {
            fail(error, first: account == nil)
        }
    }

    private func saveEmail() async {
        busy = true
        defer { busy = false }
        do {
            let a = try await session.client.setEmail(email.trimmingCharacters(in: .whitespaces))
            account = a
            email = a.email
            error = nil
            emailNote = a.email.isEmpty ? translated("Email removed.") : translated("Email saved.")
        } catch {
            emailNote = nil
            fail(error, first: false)
        }
    }

    /// The client adopts the new tokens (the change ends every session); this device stays in.
    private func changePassphrase() async {
        busy = true
        defer { busy = false }
        do {
            try await session.client.changePassphrase(current: current, new: new)
            // HMC dropped this person's phones with the old passphrase.
            session.push.renew()
            current = ""; new = ""; again = ""
            error = nil
            passphraseNote = translated("Passphrase changed. Your other devices are signed out.")
        } catch {
            passphraseNote = nil
            fail(error, first: false)
        }
    }

    /// 401 after the refresh attempt signs out; a 404 on the first load is HMC without 1.12.
    private func fail(_ e: HMError, first: Bool) {
        if case .unauthenticated = e { session.expired(); return }
        if first, case .http(404, _) = e { fallback = true; return }
        error = SignInView.message(e)
    }
}
