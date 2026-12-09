import SwiftUI

struct SettingsView: View {
    @State private var showAccount = false

    var body: some View {
        let cloud = Cloud.shared
        List {
            Section {
                if let p = cloud.profile {
                    HStack(spacing: 14) {
                        Artwork(url: p.avatarURL, cornerRadius: 26, placeholder: "person.fill").frame(width: 52, height: 52)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(p.name).font(Theme.font(17, .semibold))
                            Text(p.handle.map { "@" + $0 } ?? p.email).font(Theme.caption).foregroundStyle(Theme.fg1)
                        }
                    }
                    Button { cloud.syncNow() } label: {
                        HStack {
                            Text("Sync now")
                            Spacer()
                            if cloud.syncing { ProgressView() } else if let at = cloud.lastSyncAt {
                                Text(at, style: .relative).foregroundStyle(Theme.fg2)
                            }
                        }
                    }
                    if let e = cloud.lastError { Text(e).font(Theme.caption).foregroundStyle(Theme.danger) }
                    Button("Sign out", role: .destructive) { Task { await cloud.signOut() } }
                } else {
                    Button { showAccount = true } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Sign in to hidara").font(Theme.font(17, .semibold)).foregroundStyle(Theme.accent)
                            Text("Optional. Keeps likes, playlists and history the same on your phone and PC.")
                                .font(Theme.caption).foregroundStyle(Theme.fg1)
                        }
                    }
                }
            } header: { Text("Account") }

            Section {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")
                Link("Privacy", destination: URL(string: "https://hidara.pages.dev/privacy.html")!)
                Link("Terms", destination: URL(string: "https://hidara.pages.dev/terms.html")!)
                Link("Contact", destination: URL(string: "mailto:tnduenox@gmail.com")!)
            } header: { Text("About") } footer: {
                Text("hidara plays music from YouTube Music and JioSaavn. It isn't made by or tied to either.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg0)
        .tint(Theme.accent)
        .navigationTitle("Settings")
        .sheet(isPresented: $showAccount) { AccountSheet() }
        .task { await cloud.refresh() }
    }
}

/// Sign in or make an account.
struct AccountSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var making = false
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""
    @State private var busy = false
    @State private var error: String?
    @State private var recoveryCode: String?

    var body: some View {
        NavigationStack {
            Form {
                if let code = recoveryCode {
                    Section {
                        Text(code).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                        Button("Copy") { UIPasteboard.general.string = code }
                        Button("Done") { dismiss() }
                    } header: { Text("Your recovery code") } footer: {
                        Text("Keep it somewhere safe. It's the only way back in if you forget your password, and it's shown once.")
                    }
                } else {
                    Section {
                        if making { TextField("Name", text: $name).textContentType(.name) }
                        TextField("Email", text: $email).textContentType(.emailAddress).keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("Password", text: $password).textContentType(making ? .newPassword : .password)
                    } footer: {
                        if let error { Text(error).foregroundStyle(Theme.danger) }
                    }
                    Section {
                        Button {
                            Task { await submit() }
                        } label: {
                            HStack { Text(making ? "Make account" : "Sign in").font(Theme.font(17, .semibold)); Spacer(); if busy { ProgressView() } }
                        }
                        .disabled(busy || email.isEmpty || password.isEmpty || (making && name.isEmpty))
                        Button(making ? "I have an account" : "Make an account") { making.toggle(); error = nil }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg1)
            .tint(Theme.accent)
            .navigationTitle(making ? "Make an account" : "Sign in")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .preferredColorScheme(.dark)
    }

    private func submit() async {
        busy = true
        defer { busy = false }
        do {
            if making {
                recoveryCode = try await Cloud.shared.signUp(email: email.trimmed, password: password, name: name.trimmed)
                if recoveryCode == nil { dismiss() }
            } else {
                try await Cloud.shared.signIn(email: email.trimmed, password: password)
                dismiss()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
