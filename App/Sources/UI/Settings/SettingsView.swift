import PhotosUI
import SwiftUI

struct SettingsView: View {
    @State private var showAccount = false
    @State private var showSound = false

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
                    NavigationLink("Edit profile") { ProfileEditor() }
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
                    NavigationLink("Delete account") { DeleteAccountView() }.foregroundStyle(Theme.danger)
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

            FriendsSection()
            YouTubeSection()
            PlaybackSection(showSound: $showSound)
            DownloadsSection()
            ScrobbleSection()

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
        .sheet(isPresented: $showSound) { SoundView() }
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

    init(making: Bool = false) { _making = State(initialValue: making) }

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
                        if !making { NavigationLink("Forgot your password?") { RecoverView() } }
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

private struct PlaybackSection: View {
    @Binding var showSound: Bool

    var body: some View {
        @Bindable var settings = AppSettings.shared
        Section {
            Picker("Audio quality", selection: $settings.quality) {
                Text("High (320 kbps when found)").tag("high")
                Text("Normal").tag("normal")
                Text("Data saver").tag("low")
            }
            Picker("Music videos", selection: Binding(get: { MusicVideos.shared.setting }, set: { value in
                MusicVideos.shared.setting = value
                Player.shared.videoModeChanged()
            })) {
                Text("Off").tag("off")
                Text("On Wi-Fi").tag("wifi")
                Text("Always").tag("always")
            }
            Button { showSound = true } label: {
                HStack {
                    Text("Sound effects").foregroundStyle(Theme.fg0)
                    Spacer()
                    Text(settings.fxOn && !settings.fx.isDefault ? "On" : "Off").foregroundStyle(Theme.fg2)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Fade between songs")
                    Spacer()
                    Text(settings.crossfade == 0 ? "Off" : "\(Int(settings.crossfade)) s").foregroundStyle(Theme.fg2).monospacedDigit()
                }
                Slider(value: $settings.crossfade, in: 0...12, step: 1)
            }
        } header: { Text("Playback") }
    }
}

private struct DownloadsSection: View {
    @State private var confirm = false

    var body: some View {
        @Bindable var settings = AppSettings.shared
        let downloads = Downloads.shared
        Section {
            Toggle("Download liked songs", isOn: $settings.downloadLiked)
                .onChange(of: settings.downloadLiked) { _, on in if on { downloads.downloadAllLiked() } }
            Toggle("Download over mobile data", isOn: $settings.downloadOnCellular)
            LabeledContent("Space used", value: formatBytes(downloads.totalBytes))
            if !downloads.items.isEmpty {
                Button("Remove all downloads", role: .destructive) { confirm = true }
            }
        } header: { Text("Downloads") } footer: {
            Text("Downloads stay inside hidara. Liked songs download on Wi-Fi unless mobile data is allowed; unliking removes them.")
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove \(formatBytes(downloads.totalBytes))", role: .destructive) { downloads.removeAll() }
        }
    }
}

private struct ScrobbleSection: View {
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var secret = ""
    @State private var lbToken = ""
    @State private var showKeys = false
    @State private var busy = false

    var body: some View {
        @Bindable var scrobbler = Scrobbler.shared
        Section {
            if let user = scrobbler.lastfmUser {
                Toggle("Last.fm: \(user)", isOn: $scrobbler.lastfmOn)
                Button("Disconnect Last.fm", role: .destructive) { scrobbler.disconnectLastfm() }
            } else if scrobbler.lastfmKeys == nil || showKeys {
                TextField("Last.fm API key", text: $key).textInputAutocapitalization(.never).autocorrectionDisabled()
                SecureField("Last.fm shared secret", text: $secret)
                Button("Save keys") { if scrobbler.setLastfmKeys(key: key, secret: secret) { showKeys = false } }
                    .disabled(key.isEmpty || secret.isEmpty)
            } else {
                Button(scrobbler.waitingForLastfm ? "Waiting for Last.fm…" : "Connect Last.fm") {
                    Task { if let url = await scrobbler.connectLastfm() { openURL(url) } }
                }
                .disabled(scrobbler.waitingForLastfm)
                Button("Use other API keys") { showKeys = true }.foregroundStyle(Theme.fg2)
            }
            if let p = scrobbler.lastfmProblem { Text(p).font(Theme.caption).foregroundStyle(Theme.danger) }

            if let user = scrobbler.listenBrainzUser {
                Toggle("ListenBrainz: \(user)", isOn: $scrobbler.listenBrainzOn)
                Button("Disconnect ListenBrainz", role: .destructive) { scrobbler.disconnectListenBrainz() }
            } else {
                SecureField("ListenBrainz user token", text: $lbToken)
                Button(busy ? "Checking…" : "Connect ListenBrainz") {
                    busy = true
                    Task { _ = await scrobbler.connectListenBrainz(lbToken); busy = false }
                }
                .disabled(lbToken.isEmpty || busy)
            }
            if let p = scrobbler.listenBrainzProblem { Text(p).font(Theme.caption).foregroundStyle(Theme.danger) }
        } header: { Text("Scrobbling") } footer: {
            Text("A song counts once half of it, or four minutes, was heard. Last.fm needs an API account: create one at last.fm/api. Your ListenBrainz token is on listenbrainz.org/settings.")
        }
    }
}

private struct YouTubeSection: View {
    @State private var signingIn = false
    @State private var profiles: [YtmProfile] = []
    @State private var picking = false

    var body: some View {
        @Bindable var ytm = YouTubeAccount.shared
        Section {
            if let info = ytm.info, ytm.signedIn {
                HStack(spacing: 12) {
                    Artwork(url: info.photo, cornerRadius: 20, placeholder: "person.fill").frame(width: 40, height: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.name).font(Theme.font(16, .semibold))
                        if let h = info.handle { Text(h).font(Theme.caption).foregroundStyle(Theme.fg2) }
                    }
                }
                Button("Switch profile") {
                    Task { profiles = await ytm.profiles(); picking = true }
                }
                Toggle("Count plays from your other devices", isOn: $ytm.countElsewhere)
                Toggle("Keep likes in step", isOn: $ytm.syncLikes)
                Toggle("Add hidara plays to your history", isOn: $ytm.reportPlays)
                Button {
                    Task { await ytm.sync() }
                } label: {
                    HStack {
                        Text("Sync now")
                        Spacer()
                        if ytm.syncing { ProgressView() } else if let at = ytm.lastSync { Text(at, style: .relative).foregroundStyle(Theme.fg2) }
                    }
                }
                if let p = ytm.problem { Text(p).font(Theme.caption).foregroundStyle(Theme.danger) }
                Button("Sign out of YouTube Music", role: .destructive) { ytm.signOut() }
            } else {
                Button { signingIn = true } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Connect YouTube Music").font(Theme.font(17, .semibold)).foregroundStyle(Theme.accent)
                        Text("Your own Home, liked songs and playlists, and plays from your other devices counted in Wrapped.")
                            .font(Theme.caption).foregroundStyle(Theme.fg1)
                    }
                }
                if let p = ytm.problem { Text(p).font(Theme.caption).foregroundStyle(Theme.danger) }
            }
        } header: { Text("YouTube Music") }
        .sheet(isPresented: $signingIn) { YouTubeSignInView() }
        .confirmationDialog("Use YouTube Music as", isPresented: $picking, titleVisibility: .visible) {
            ForEach(profiles) { p in
                Button(p.selected ? "\(p.name) (in use)" : p.name) { Task { _ = await ytm.use(p) } }
            }
        }
    }
}

private struct FriendsSection: View {
    var body: some View {
        if let profile = Cloud.shared.profile, Cloud.shared.signedIn {
            Section {
                NavigationLink {
                    SocialSettingsView()
                } label: {
                    LabeledContent("Friends and chat", value: profile.handle.map { "@" + $0 } ?? "Off")
                }
            } footer: {
                Text("Your handle, who sees your listening, notifications and chat backups.")
            }
        }
    }
}

/// Name, bio and picture, as friends and the community see them.
private struct ProfileEditor: View {
    @State private var name = Cloud.shared.profile?.name ?? ""
    @State private var bio = Cloud.shared.profile?.bio ?? ""
    @State private var photo: PhotosPickerItem?
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        let wait = Cloud.shared.profile?.wait
        let nameWait = wait?.notice(.name)
        let photoWait = wait?.notice(.avatar)
        Form {
            Section {
                HStack {
                    Spacer()
                    PhotosPicker(selection: $photo, matching: .images) {
                        Artwork(url: Cloud.shared.profile?.avatarURL, cornerRadius: 48, placeholder: "person.fill")
                            .frame(width: 96, height: 96)
                            .overlay(alignment: .bottomTrailing) {
                                Image(systemName: "camera.fill").font(.system(size: 13)).padding(7).background(Theme.accent, in: Circle()).foregroundStyle(.black)
                            }
                    }
                    .disabled(photoWait != nil)
                    Spacer()
                }
                .listRowBackground(Color.clear)
            } footer: {
                if let photoWait { Text(photoWait).frame(maxWidth: .infinity) }
            }
            Section {
                TextField("Name", text: $name).disabled(nameWait != nil).foregroundStyle(nameWait != nil ? Theme.fg2 : Theme.fg0)
            } header: { Text("Name") } footer: {
                if let nameWait { Text(nameWait) }
            }
            Section {
                TextField("A line or two about you and your music", text: $bio, axis: .vertical).lineLimit(3...8)
            } header: { Text("Bio") } footer: { Text("\(bio.count) of 300") }
            if let message { Text(message).foregroundStyle(Theme.fg1) }
            // The name, the handle and the picture each stay a while once changed
            if let wait { Section {} footer: { Text(wait.footer) } }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg0)
        .navigationTitle("Profile")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "Saving…" : "Save") {
                    busy = true
                    Task {
                        do { try await Cloud.shared.update(name: name.trimmed, bio: String(bio.prefix(300))); message = "Saved." }
                        catch { message = error.localizedDescription }
                        busy = false
                    }
                }
                .disabled(busy || name.trimmed.isEmpty)
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else { return }
                let side: CGFloat = 512
                let scale = side / min(image.size.width, image.size.height)
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let square = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { _ in
                    image.draw(in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
                }
                guard let jpeg = square.jpegData(compressionQuality: 0.85) else { return }
                do { try await Cloud.shared.setAvatar(jpeg); message = "Picture updated." } catch { message = error.localizedDescription }
            }
        }
    }
}

/// Back in with the recovery code shown at sign-up, and a new password.
private struct RecoverView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var email = ""
    @State private var code = ""
    @State private var password = ""
    @State private var error: String?
    @State private var newCode: String?

    var body: some View {
        Form {
            if let newCode {
                Section {
                    Text(newCode).font(.system(.title3, design: .monospaced)).textSelection(.enabled)
                } header: { Text("Your new recovery code") } footer: { Text("The old one no longer works. Keep this one safe.") }
            } else {
                TextField("Email", text: $email).textInputAutocapitalization(.never).keyboardType(.emailAddress)
                TextField("Recovery code", text: $code).textInputAutocapitalization(.characters).autocorrectionDisabled()
                SecureField("New password", text: $password)
                if let error { Text(error).foregroundStyle(Theme.danger) }
                Button("Set the new password") {
                    Task {
                        do {
                            let answer = try await CloudAPI.call("POST", "/v1/recover", token: nil,
                                                                 body: ["email": email.trimmed, "code": code.trimmed, "password": password, "device": CloudAPI.device])
                            Cloud.shared.adoptRecovered(answer)
                            newCode = answer.at("recoveryCode").str
                            if newCode == nil { dismiss() }
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .disabled(email.isEmpty || code.isEmpty || password.count < 8)
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Recover account")
    }
}

/// Deleting the account removes it and everything synced to it from hidara's server.
private struct DeleteAccountView: View {
    @State private var password = ""
    @State private var confirm = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                Text("This deletes your hidara account, your synced likes, playlists and plays, your friends and your messages from hidara's server. It can't be undone. What's on this phone stays.")
                SecureField("Password", text: $password)
                if let error { Text(error).foregroundStyle(Theme.danger) }
                Button("Delete my account", role: .destructive) { confirm = true }.disabled(password.isEmpty)
            }
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Delete account")
        .confirmationDialog("Delete your hidara account for good?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete account", role: .destructive) {
                Task {
                    do { try await Cloud.shared.deleteAccount(password: password) } catch { self.error = error.localizedDescription }
                }
            }
        }
    }
}
