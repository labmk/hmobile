import HMSDK
import SwiftUI

struct PasskeysView: View {
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var phase
    @State private var list: PasskeyList?
    @State private var error: String?
    @State private var busy = false
    @State private var renaming: PasskeyList.Entry?
    @State private var nickname = ""
    @State private var removing: PasskeyList.Entry?
    @State private var readGeneration = UUID()
    @State private var note: String?

    var body: some View {
        List {
            if let error { Section { Text(error).foregroundStyle(Theme.danger); Button("Retry") { Task { await load() } } } }
            if let list {
                Section {
                    if list.passkeys.isEmpty { Text("No passkeys yet").foregroundStyle(Theme.muted) }
                    ForEach(list.passkeys) { entry in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(entry.nickname.isEmpty ? translated("Passkey") : entry.nickname).font(.headline)
                            HStack {
                                Button("Rename") { nickname = entry.nickname; renaming = entry }
                                    .accessibilityIdentifier("hm.passkey.rename." + entry.id)
                                Button("Remove", role: .destructive) { removing = entry }
                                    .accessibilityIdentifier("hm.passkey.remove." + entry.id)
                            }.buttonStyle(.bordered).disabled(busy)
                        }.padding(.vertical, 4)
                    }
                } header: { Text("Passkeys") } footer: {
                    Text(list.allowed ? "Your passphrase remains available for sign-in." : "Passkey sign-in is disabled for your account. Existing passkeys are retained.")
                }
                if list.allowed {
                    Section {
                        Button("Open HMC Account in Safari", systemImage: "safari") { openURL(HMCPage.account.url(in: session.origin)) }
                            .disabled(busy)
                    } footer: { Text("To add a passkey for \(accountHandle), sign in as \(accountHandle) in Safari’s Account page, then return here.") }
                }
                if let note { Section { Text(note) } }
            } else if error == nil { WorkProgress(translated("Loading passkeys")) }
        }
        .paperPageTitle(translated("Passkeys"))
        .scrollContentBackground(.hidden).background(Theme.bg)
        .workIndicator(busy, translated("Updating passkeys"))
        .task { await load() }.refreshable { if !busy { await load() } }
        .onChange(of: phase) { _, phase in if phase == .active && !busy { Task { await load() } } }
        .sheet(item: $renaming) { entry in
            NavigationStack {
                Form {
                    TextField("Name", text: $nickname).textInputAutocapitalization(.sentences)
                        .accessibilityIdentifier("hm.passkey.nickname")
                    if let error { Text(error).foregroundStyle(Theme.danger) }
                }
                .paperHeaderTitle(translated("Rename passkey"))
                .toolbar {
                    PaperHeaderItem(placement: .topBarLeading) { Button("Cancel") { renaming = nil }.disabled(busy) }
                    PaperHeaderItem(placement: .topBarTrailing) {
                        Button("Save") { Task { await rename(entry) } }.disabled(busy || nickname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                .workIndicator(busy, translated("Renaming passkey"))
                .interactiveDismissDisabled(busy)
            }
        }
        .alert("Remove passkey?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { entry in
            Button("Remove", role: .destructive) { Task { await remove(entry) } }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: { entry in Text("Remove \(entry.nickname.isEmpty ? "this passkey" : entry.nickname)? Your other sessions will end. Your passphrase still works.") }
    }
    private var accountHandle: String {
        if case .signedIn(let user) = session.state { return user }
        return Session.lastUser ?? translated("your account")
    }
    private func load() async {
        let generation = UUID(); readGeneration = generation
        do {
            let fresh = try await session.client.passkeys()
            guard readGeneration == generation, !Task.isCancelled else { return }
            list = fresh; error = nil
        } catch { if readGeneration == generation { fail(error) } }
    }
    private func rename(_ entry: PasskeyList.Entry) async {
        busy = true; readGeneration = UUID(); defer { busy = false }
        do {
            try await session.client.renamePasskey(entry.id, nickname: nickname.trimmingCharacters(in: .whitespacesAndNewlines))
            renaming = nil; note = translated("Passkey renamed."); await load()
        } catch { fail(error) }
    }
    private func remove(_ entry: PasskeyList.Entry) async {
        busy = true; readGeneration = UUID(); defer { busy = false }
        do {
            try await session.client.removePasskey(entry.id)
            note = translated("Passkey removed. Your other sessions ended."); await load()
        } catch { fail(error) }
    }
    private func fail(_ error: HMError) {
        if case .unauthenticated = error { session.expired() }
        else { self.error = SignInView.message(error) }
    }
}
