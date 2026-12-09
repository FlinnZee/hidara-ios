import SwiftUI

struct FriendsView: View {
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var found: [Person] = []
    @State private var showAccount = false

    var body: some View {
        let social = Social.shared
        let cloud = Cloud.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !cloud.signedIn {
                    MessageView(title: "Friends and chat", message: "Sign in to your hidara account to see what friends are playing, message them and join the community.",
                                action: ("Sign in", { showAccount = true }))
                        .padding(.top, 12)
                } else if cloud.profile?.handle == nil {
                    HandleSetup()
                } else {
                    if !query.trimmed.isEmpty {
                        ForEach(found) { p in PersonRow(person: p) { router.open(.person(p.id)) } }
                        if found.isEmpty { Text("Nobody found yet.").font(Theme.body).foregroundStyle(Theme.fg2).padding(Theme.gutter) }
                    } else {
                        communityRow.padding(.bottom, 12)
                        if !social.incoming.isEmpty {
                            header("Friend requests")
                            ForEach(social.incoming) { e in
                                HStack {
                                    PersonRow(person: e.person) { router.open(.person(e.person.id)) }
                                    Button("Accept") { Task { try? await social.addFriend(e.person.id) } }
                                        .font(Theme.font(14, .semibold)).glassButton(prominent: true).tint(Theme.accent)
                                    Button { Task { try? await social.removeFriend(e.person.id) } } label: { Image(systemName: "xmark") }
                                        .foregroundStyle(Theme.fg2).padding(.trailing, Theme.gutter)
                                }
                            }
                        }
                        header("Friends")
                        if social.friends.isEmpty {
                            Text("Search for someone by name or @handle to add them.").font(Theme.body).foregroundStyle(Theme.fg2)
                                .padding(.horizontal, Theme.gutter).padding(.bottom, 12)
                        }
                        ForEach(social.friends) { e in FriendRow(entry: e) }
                        if !social.outgoing.isEmpty {
                            header("Waiting for them")
                            ForEach(social.outgoing) { e in PersonRow(person: e.person, detail: "Request sent") { router.open(.person(e.person.id)) } }
                        }
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background(Theme.bg0)
        .navigationTitle("Friends")
        .searchable(text: $query, prompt: "Find people")
        .task(id: query) {
            guard !query.trimmed.isEmpty else { found = []; return }
            try? await Task.sleep(for: .milliseconds(300))
            found = await Social.shared.search(query)
        }
        .refreshable { await social.refreshFriends(); await social.refreshCommunity() }
        .task {
            if social.ready {
                MessageAlerts.ask()
                await social.refreshFriends()
            }
        }
        .sheet(isPresented: $showAccount) { AccountSheet() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Circle().fill(social.online ? Color.green : Theme.fg3).frame(width: 8, height: 8)
                    .accessibilityLabel(social.online ? "Connected" : "Not connected")
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title).font(Theme.headline).padding(.horizontal, Theme.gutter).padding(.top, 16).padding(.bottom, 6)
    }

    private var communityRow: some View {
        Button { router.open(.community) } label: {
            HStack(spacing: 14) {
                Image(systemName: "person.3.fill").font(.system(size: 18, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 48, height: 48).background(Color(hex: 0xB18CFF).gradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("hidara community").font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg0)
                    Text(Social.shared.member ? "\(Social.shared.memberCount) members" : "Talk music with everyone on hidara")
                        .font(Theme.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
                let unread = Social.shared.unread.filter { $0.key.hasPrefix("ch:") }.values.reduce(0, +)
                if unread > 0 { Badge(count: unread) }
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3)
            }
            .padding(.horizontal, Theme.gutter).padding(.top, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct Badge: View {
    let count: Int
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)").font(Theme.font(12, .bold)).foregroundStyle(.black)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent, in: Capsule())
    }
}

struct Avatar: View {
    let person: Person
    var size: CGFloat = 44
    var online: Bool? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if person.avatarURL != nil {
                Artwork(url: person.avatarURL, cornerRadius: size / 2, placeholder: "person.fill").frame(width: size, height: size)
            } else {
                Circle().fill(Theme.bg3).frame(width: size, height: size)
                    .overlay(Text(String(person.name.prefix(1)).uppercased()).font(Theme.font(size * 0.42, .bold)).foregroundStyle(Theme.fg1))
            }
            if online == true {
                Circle().fill(Color.green).frame(width: size * 0.28, height: size * 0.28).overlay(Circle().stroke(Theme.bg0, lineWidth: 2))
            }
        }
    }
}

struct PersonRow: View {
    let person: Person
    var detail: String? = nil
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Avatar(person: person, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(person.name).font(Theme.rowTitle).foregroundStyle(Theme.fg0).lineLimit(1)
                        if let badge = person.badge { BadgeMark(badge: badge) }
                    }
                    Text(detail ?? person.handle.map { "@" + $0 } ?? "").font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, Theme.gutter).padding(.vertical, 6).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct BadgeMark: View {
    let badge: String
    var body: some View {
        Image(systemName: badge == "maker" ? "checkmark.seal.fill" : "star.circle.fill")
            .font(.system(size: 13)).foregroundStyle(badge == "maker" ? Theme.accent : Color(hex: 0x4DA3FF))
            .accessibilityLabel(badge)
    }
}

/// A friend: online, and what they're playing (tap the song to play it too).
struct FriendRow: View {
    let entry: FriendEntry
    @Environment(Router.self) private var router

    var body: some View {
        let social = Social.shared
        let presence = social.presenceOf(entry.person.id)
        let song = presence?.song ?? entry.lastSong
        let me = social.me ?? ""
        let conv = Social.dmConv(me, entry.person.id)
        HStack(spacing: 12) {
            Button { router.open(.person(entry.person.id)) } label: { Avatar(person: entry.person, size: 48, online: presence?.online) }
                .buttonStyle(.plain)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.person.name).font(Theme.rowTitle).lineLimit(1)
                if let song {
                    Button { Player.shared.play([song]) } label: {
                        HStack(spacing: 6) {
                            Image(systemName: presence?.playing == true ? "waveform" : "music.note").font(.system(size: 11, weight: .bold))
                                .foregroundStyle(presence?.playing == true ? Theme.accent : Theme.fg2)
                            Text("\(song.title) · \(song.artistLine)").font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    Text(presence?.online == true ? "Online" : lastSeen(presence?.lastActive ?? entry.lastActive))
                        .font(Theme.caption).foregroundStyle(Theme.fg2)
                }
            }
            Spacer()
            if (social.unread[conv] ?? 0) > 0 { Badge(count: social.unread[conv] ?? 0) }
            GlassIcon(systemName: "bubble.left.fill", size: 38) { router.open(.chat(conv, entry.person.name)) }
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 6)
    }

    private func lastSeen(_ at: Int64?) -> String {
        guard let at, at > 0 else { return "" }
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        return "Active " + date.formatted(.relative(presentation: .named))
    }
}

/// Choosing the @handle that turns friends and chat on.
struct HandleSetup: View {
    @State private var handle = ""
    @State private var problem: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Pick your @name").font(Theme.font(24, .heavy))
            Text("Friends find you by it. Your email is never shown to anyone.").font(Theme.body).foregroundStyle(Theme.fg1)
            HStack {
                Text("@").foregroundStyle(Theme.fg2)
                TextField("name", text: $handle).textInputAutocapitalization(.never).autocorrectionDisabled()
            }
            .font(Theme.font(20, .semibold))
            .padding(14)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            if let problem { Text(problem).font(Theme.caption).foregroundStyle(Theme.danger) }
            Button {
                busy = true
                Task {
                    if let p = await Social.shared.handleProblem(handle) { problem = p } else {
                        do { try await Social.shared.setHandle(handle) } catch { problem = error.localizedDescription }
                    }
                    busy = false
                }
            } label: {
                Text(busy ? "Checking…" : "Use this name").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .glassButton(prominent: true).tint(Theme.accent)
            .disabled(handle.trimmed.count < 3 || busy)
        }
        .padding(Theme.gutter)
    }
}

struct PersonView: View {
    let id: String
    @Environment(Router.self) private var router
    @State private var profile: PublicProfile?
    @State private var error: String?
    @State private var reporting = false
    @State private var confirmBlock = false

    var body: some View {
        ScrollView {
            if let p = profile {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(spacing: 16) {
                        Avatar(person: p.person, size: 84, online: Social.shared.presenceOf(p.person.id)?.online)
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(p.person.name).font(Theme.font(24, .heavy))
                                if let b = p.person.badge { BadgeMark(badge: b) }
                            }
                            if let h = p.person.handle { Text("@" + h).font(Theme.body).foregroundStyle(Theme.fg2) }
                            Text("\(p.friends) friends · joined \(Date(timeIntervalSince1970: Double(p.joined) / 1000).formatted(.dateTime.month().year()))")
                                .font(Theme.caption).foregroundStyle(Theme.fg2)
                        }
                    }
                    if !p.bio.isEmpty { Text(p.bio).font(Theme.body).foregroundStyle(Theme.fg1) }
                    actions(p)
                    if let np = Social.shared.presenceOf(p.person.id)?.song {
                        Text("Listening now").font(Theme.headline)
                        SongRow(song: np, showCover: true) { Player.shared.play([np]) }.padding(.horizontal, -Theme.gutter)
                    }
                    if !p.recent.isEmpty {
                        Text("Recently played").font(Theme.headline)
                        ForEach(Array(p.recent.enumerated()), id: \.offset) { _, entry in
                            SongRow(song: entry.0) { Player.shared.play([entry.0]) }.padding(.horizontal, -Theme.gutter)
                        }
                    }
                }
                .padding(Theme.gutter)
            } else if let error {
                MessageView(title: "This profile didn't load", message: error)
            } else {
                ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(.top, 60)
            }
        }
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .sheet(isPresented: $reporting) { ReportSheet(target: id, messageId: nil) }
        .confirmationDialog("Block \(profile?.person.name ?? "them")?", isPresented: $confirmBlock, titleVisibility: .visible) {
            Button("Block", role: .destructive) { Task { try? await Social.shared.block(id); await load() } }
        } message: { Text("They can't message you or see what you play. They aren't told.") }
    }

    private func load() async {
        do { profile = try await Social.shared.profile(id) } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder
    private func actions(_ p: PublicProfile) -> some View {
        if p.relation != "me" {
            GlassGroup(spacing: 10) {
                HStack(spacing: 10) {
                    switch p.relation {
                    case "friends":
                        Button {
                            if let me = Social.shared.me { router.open(.chat(Social.dmConv(me, p.person.id), p.person.name)) }
                        } label: { Label("Message", systemImage: "bubble.left.fill").frame(maxWidth: .infinity) }
                        .glassButton(prominent: true).tint(Theme.accent)
                    case "incoming":
                        Button { Task { try? await Social.shared.addFriend(p.person.id); await load() } } label: {
                            Label("Accept", systemImage: "person.badge.plus").frame(maxWidth: .infinity)
                        }
                        .glassButton(prominent: true).tint(Theme.accent)
                    case "outgoing":
                        Button { Task { try? await Social.shared.removeFriend(p.person.id); await load() } } label: {
                            Label("Cancel request", systemImage: "xmark").frame(maxWidth: .infinity)
                        }
                        .glassButton()
                    default:
                        Button { Task { try? await Social.shared.addFriend(p.person.id); await load() } } label: {
                            Label("Add friend", systemImage: "person.badge.plus").frame(maxWidth: .infinity)
                        }
                        .glassButton(prominent: true).tint(Theme.accent)
                    }
                    Menu {
                        if p.relation == "friends" {
                            Button("Remove friend", role: .destructive) { Task { try? await Social.shared.removeFriend(p.person.id); await load() } }
                        }
                        if Social.shared.blocked.contains(where: { $0.id == p.person.id }) {
                            Button("Unblock") { Task { try? await Social.shared.unblock(p.person.id); await load() } }
                        } else {
                            Button("Block", role: .destructive) { confirmBlock = true }
                        }
                        Button("Report") { reporting = true }
                    } label: { Image(systemName: "ellipsis").frame(width: 44, height: 34) }
                    .glassButton()
                }
            }
            .font(Theme.font(15, .semibold))
        }
    }
}

struct ReportSheet: View {
    let target: String
    let messageId: String?
    @Environment(\.dismiss) private var dismiss
    @State private var reason = "harassment"
    @State private var note = ""
    @State private var sent = false
    @State private var error: String?

    static let reasons = [("harassment", "Harassment or bullying"), ("hate", "Hate"), ("spam", "Spam or scams"),
                          ("sexual", "Sexual content"), ("violence", "Violence or threats"), ("other", "Something else")]

    var body: some View {
        NavigationStack {
            Form {
                if sent {
                    Text("Thanks. hidara reviews every report; you won't hear back about it here.").foregroundStyle(Theme.fg1)
                } else {
                    Picker("What's wrong", selection: $reason) {
                        ForEach(Self.reasons, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.inline)
                    Section("Anything to add (optional)") { TextField("", text: $note, axis: .vertical).lineLimit(3...6) }
                    if let error { Text(error).foregroundStyle(Theme.danger) }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg1)
            .navigationTitle("Report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(sent ? "Done" : "Cancel") { dismiss() } }
                if !sent {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {
                            Task {
                                do { try await Social.shared.report(target, reason: reason, note: note, messageId: messageId); sent = true }
                                catch { self.error = error.localizedDescription }
                            }
                        }
                    }
                }
            }
            .tint(Theme.accent)
        }
        .preferredColorScheme(.dark)
    }
}
