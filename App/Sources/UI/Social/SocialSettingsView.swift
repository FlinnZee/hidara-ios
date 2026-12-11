import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications

/// Friends and chat settings: the handle, who sees what, notifications, chat backups, blocked people.
struct SocialSettingsView: View {
    @State private var editingHandle = false
    @State private var backup: BackupFile?
    @State private var restoring = false
    @State private var alertsDenied = false

    var body: some View {
        Form {
            if let me = Cloud.shared.profile {
                you(me)
                if me.handle != nil {
                    notifications
                    backups
                    blocked
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg0)
        .tint(Theme.accent)
        .navigationTitle("Friends and chat")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            _ = try? await Social.shared.refreshFriends()
            alertsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
        }
        .sheet(isPresented: $editingHandle) {
            let me = Cloud.shared.profile
            ScrollView {
                HandleSetup(initial: me?.handle ?? "", stays: me?.handle != nil ? me?.wait?.stays : nil) { editingHandle = false }
                    .padding(.top, 18)
            }
            .presentationDetents([.medium, .large])
            .presentationBackground(Theme.bg0)
            .preferredColorScheme(.dark)
        }
        .fileExporter(isPresented: Binding(get: { backup != nil }, set: { if !$0 { backup = nil } }),
                      document: backup, contentType: backup?.type ?? .json, defaultFilename: backup?.name ?? "hidara-chats") { result in
            if case .success = result { Social.shared.say("Chats saved.") }
        }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.json, .plainText, .data]) { result in
            if case .success(let url) = result { restore(url) }
        }
    }

    private func you(_ me: Profile) -> some View {
        Section {
            Button {
                // A handle stays a while once changed (a first one is free): say how long is left instead of opening the box
                if me.handle != nil, let wait = me.wait?.notice(.handle) { Social.shared.say(wait) } else { editingHandle = true }
            } label: {
                LabeledContent {
                    Text(me.handle.map { "@" + $0 } ?? "Off")
                } label: {
                    Label("Handle", systemImage: "at").foregroundStyle(Theme.fg0)
                }
            }
            if me.handle != nil {
                Toggle(isOn: Binding(get: { me.activityVis == "friends" }, set: { on in
                    AppSettings.shared.sharePresence = on
                    act { try await Social.shared.setVisibility(activity: on ? "friends" : "me") }
                })) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show my listening to friends")
                            Text("Off: you look offline and friends don't see what you play.").font(Theme.font(12)).foregroundStyle(Theme.fg2)
                        }
                    } icon: { Image(systemName: "dot.radiowaves.left.and.right") }
                }
                Toggle(isOn: Binding(get: { me.wrappedVis == "friends" }, set: { on in
                    act { try await Social.shared.setVisibility(wrapped: on ? "friends" : "me") }
                })) {
                    Label("Share my Wrapped with friends", systemImage: "sparkles")
                }
                Toggle(isOn: Binding(get: { me.boardVis }, set: { on in
                    act { try await Social.shared.setBoardVisibility(on) }
                })) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show me on the leaderboards")
                            Text("Off: nobody sees your name or your listening time on the boards. Your time still counts for you.")
                                .font(Theme.font(12)).foregroundStyle(Theme.fg2)
                        }
                    } icon: { Image(systemName: "trophy") }
                }
            }
        } footer: {
            Text("Only friends see your listening and Wrapped. Your email is never shown. hidara can't read your private chats unless someone reports a message.")
        }
    }

    private var notifications: some View {
        @Bindable var social = Social.shared
        return Section {
            if alertsDenied {
                Button {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
                } label: {
                    Label("Notifications are off for hidara. Turn them on to hear about messages.", systemImage: "bell.slash.fill")
                        .foregroundStyle(Theme.danger)
                }
            }
            switchRow("Private messages", "When a friend sends you a message", "ellipsis.bubble.fill", $social.alerts.privateMessages)
            switchRow("Mentions", "When someone writes your @handle in the community", "at", $social.alerts.mentions)
            switchRow("Replies", "When someone replies to your message in the community", "arrowshape.turn.up.left.fill", $social.alerts.replies)
            switchRow("@everyone", "When hidara mentions every member", "megaphone.fill", $social.alerts.everyone)
            switchRow("Show message text", "Off: notifications only say who wrote", "eye.fill", $social.alerts.preview)
        } header: { Text("Notifications") } footer: {
            Text("Only messages meant for you notify; the rest of the community stays quiet. They show while hidara is open or playing music, and never make a sound over it.")
        }
    }

    private func switchRow(_ title: String, _ detail: String, _ icon: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    Text(detail).font(Theme.font(12)).foregroundStyle(Theme.fg2)
                }
            } icon: { Image(systemName: icon) }
        }
    }

    private var backups: some View {
        Section {
            Button {
                backup = BackupFile(data: Social.shared.exportJSON(), type: .json, name: "hidara-chats")
            } label: { fileRow("Back up chats", "A file you can bring back into hidara", "square.and.arrow.down.fill") }
            Button {
                backup = BackupFile(data: Data(Social.shared.exportText().utf8), type: .plainText, name: "hidara-chats")
            } label: { fileRow("Save as text", "Easy to read anywhere", "doc.text.fill") }
            Button { restoring = true } label: { fileRow("Restore a backup", nil, "square.and.arrow.up.fill") }
        } header: { Text("Chat backup") } footer: {
            Text("The server keeps chats for 30 days. This phone keeps everything until you clear it. A backup keeps them anywhere you like.")
        }
    }

    private func fileRow(_ title: String, _ detail: String?, _ icon: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Theme.fg0)
                if let detail { Text(detail).font(Theme.font(12)).foregroundStyle(Theme.fg2) }
            }
        } icon: { Image(systemName: icon) }
    }

    private var blocked: some View {
        let people = Social.shared.blocked
        return Section("Blocked people") {
            if people.isEmpty {
                Text("Nobody blocked.").foregroundStyle(Theme.fg2)
            } else {
                ForEach(people) { person in
                    HStack(spacing: 12) {
                        Avatar(person: person, size: 36)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(person.name).lineLimit(1)
                            if let handle = person.handle { Text("@" + handle).font(Theme.font(12)).foregroundStyle(Theme.fg2) }
                        }
                        Spacer(minLength: 6)
                        SocialButton(title: "Unblock", filled: false) { act { try await Social.shared.unblock(person.id) } }
                    }
                }
            }
        }
    }

    private func restore(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let count = try Social.shared.importJSON(try Data(contentsOf: url))
            Social.shared.say(count == 1 ? "1 message restored." : "\(count) messages restored.")
        } catch {
            Social.shared.say(error.localizedDescription)
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { Social.shared.say(error.localizedDescription) }
        }
    }
}

/// A chat backup on its way to the Files app.
private struct BackupFile: FileDocument {
    static let readableContentTypes: [UTType] = [.json, .plainText]
    var data: Data
    var type: UTType = .json
    var name = "hidara-chats"

    init(data: Data, type: UTType, name: String) {
        self.data = data
        self.type = type
        self.name = name
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
