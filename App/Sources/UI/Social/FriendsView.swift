import SwiftUI

/// The Friends tab. Signed out: what an account brings, no pressure. Signed in without a
/// handle: pick one. Then: requests, who's listening now, Jams, the community, chats and friends.
struct FriendsView: View {
    var body: some View {
        let cloud = Cloud.shared
        Group {
            if !cloud.signedIn || cloud.profile == nil {
                Teaser()
            } else if cloud.profile?.suspended == true {
                ScrollView {
                    MessageView(title: "Friends", message: "Friends and chat are turned off for this account.").padding(.top, 12)
                }
            } else if cloud.profile?.handle == nil {
                ScrollView { HandleSetup() }
            } else {
                FriendsHome()
            }
        }
        .background(Theme.bg0)
        .navigationTitle("Friends")
    }
}

// MARK: Signed out

private enum AccountEntry: String, Identifiable {
    case create, signIn
    var id: String { rawValue }
}

private struct Teaser: View {
    @State private var entry: AccountEntry?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // A glimpse of what friends look like, softly out of focus
                VStack(spacing: 10) {
                    ForEach(Array([("Maya", 0.9), ("Kavi", 0.7), ("Jules", 0.5)].enumerated()), id: \.offset) { _, sample in
                        HStack(spacing: 12) {
                            Avatar(person: Person(id: sample.0, name: sample.0), size: 44, online: true)
                            VStack(alignment: .leading, spacing: 6) {
                                Text(sample.0).font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg0)
                                Capsule().fill(Theme.bg3).frame(width: 140, height: 9)
                            }
                            Spacer()
                        }
                        .padding(12)
                        .background(Theme.bg1.opacity(sample.1), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                }
                .blur(radius: 5)
                .padding(.horizontal, Theme.gutter).padding(.vertical, 8)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 0) {
                    Text("Music is better with friends").font(Theme.font(28, .heavy)).foregroundStyle(Theme.fg0)
                    Text("With a free hidara account you can see what friends are playing right now, chat about it, and join the hidara community.")
                        .font(Theme.body).foregroundStyle(Theme.fg1).padding(.top, 8).padding(.bottom, 18)
                    perk("dot.radiowaves.left.and.right", "Listening now, live", "Your friends' songs as they play, and what they played last.")
                    perk("bubble.left.and.bubble.right.fill", "Chat and share songs", "Text and song cards with friends, on your phone and PC.")
                    perk("person.3.fill", "The hidara community", "One place for everyone on hidara: help, ideas, music.")
                    Button { entry = .create } label: {
                        Text("Create a free account").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .glassButton(prominent: true).tint(Theme.accent)
                    .padding(.top, 22)
                    Button { entry = .signIn } label: {
                        Text("I have an account").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                    }
                    .glassButton()
                    .padding(.top, 10)
                }
                .padding(.horizontal, Theme.gutter).padding(.vertical, 18)
            }
        }
        .sheet(item: $entry) { AccountSheet(making: $0 == .create) }
    }

    private func perk(_ icon: String, _ title: String, _ body: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 42, height: 42).background(Theme.bg1, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0)
                Text(body).font(Theme.caption).foregroundStyle(Theme.fg2)
            }
        }
        .padding(.vertical, 7)
    }
}

// MARK: Choosing a handle

/// Choosing the @handle that turns friends and chat on, or changing it later.
struct HandleSetup: View {
    var initial = ""
    /// Said under the box when a handle is being changed: how long the new one stays.
    var stays: String? = nil
    var onDone: (() -> Void)? = nil
    @State private var handle = ""
    @State private var problem: String?
    @State private var free = false
    @State private var working = false

    private var clean: String { handle.trimmed.replacingOccurrences(of: "@", with: "") }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Pick your handle").font(Theme.font(28, .heavy)).foregroundStyle(Theme.fg0)
            Text("Friends find you by your @handle. Your email is never shown to anyone.")
                .font(Theme.body).foregroundStyle(Theme.fg1).padding(.top, 8).padding(.bottom, 18)
            HStack(spacing: 2) {
                Text("@").foregroundStyle(Theme.fg2)
                TextField("handle", text: $handle).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done)
                    .onChange(of: handle) { _, typed in
                        let kept = String(typed.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" }.prefix(20))
                        if kept != typed { handle = kept }
                    }
            }
            .font(Theme.font(20, .semibold))
            .padding(14)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(problem ?? (free ? "@\(clean) is free" : "3 to 20 letters, numbers, dots or underscores."))
                .font(Theme.caption).foregroundStyle(problem != nil ? Theme.danger : free ? onlineGreen : Theme.fg2)
                .padding(.top, 8).padding(.leading, 4)
            if let stays {
                Text(stays).font(Theme.caption).foregroundStyle(Theme.fg2).padding(.top, 4).padding(.leading, 4)
            }
            Button {
                working = true
                Task {
                    do {
                        try await Social.shared.setHandle(clean)
                        onDone?()
                    } catch {
                        problem = error.localizedDescription
                    }
                    working = false
                }
            } label: {
                Text(working ? "Saving…" : onDone == nil ? "Turn on friends" : "Save").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .glassButton(prominent: true).tint(Theme.accent)
            .disabled(!free || working)
            .padding(.top, 14)
            Text("Only friends see your listening and Wrapped. Your email is never shown. hidara can't read your private chats unless someone reports a message.")
                .font(Theme.caption).foregroundStyle(Theme.fg2).padding(.top, 16)
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 12)
        .onAppear { if handle.isEmpty { handle = initial } }
        .task(id: handle) {
            free = false
            problem = nil
            guard clean.count >= 3, clean != initial else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if Task.isCancelled { return }
            do {
                problem = try await Social.shared.handleProblem(clean)
                free = problem == nil
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}

// MARK: The friends page

private struct FriendsHome: View {
    @Environment(Router.self) private var router
    @State private var welcome = false

    var body: some View {
        let social = Social.shared
        let friends = social.friends
        let listening = friends.filter { entry in
            guard let p = social.presence[entry.person.id] else { return false }
            return p.online && p.playing && p.song != nil
        }
        let chats = Array(social.privateChats.prefix(8))
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                // The community first and always in the same place: what loads below it (requests, who's
                // listening, "Connecting…") must never move it from under a finger
                CommunityCard().padding(.bottom, 22)
                if !social.online {
                    Text("Connecting…").font(Theme.label).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter).padding(.bottom, 8)
                }
                if !social.incoming.isEmpty {
                    SocialGroup(header: "Friend requests") {
                        ForEach(Array(social.incoming.enumerated()), id: \.element.id) { i, entry in
                            PersonRow(person: entry.person, detail: entry.person.handle.map { "@" + $0 }, divider: i < social.incoming.count - 1,
                                      onTap: { router.open(.person(entry.person.id)) }) {
                                SocialButton(title: "Accept") { act { try await social.addFriend(entry.person.id) } }
                                SocialButton(title: "Decline", filled: false) { act { try await social.removeFriend(entry.person.id) } }
                            }
                        }
                    }
                }
                // You first, so you see your activity the way friends do
                let mine = AppSettings.shared.sharePresence && Player.shared.isPlaying ? Player.shared.current : nil
                if !listening.isEmpty || mine != nil {
                    SectionHeader(title: "Listening now").padding(.bottom, 10)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            if let mine, let me = Cloud.shared.profile {
                                YouListeningCard(song: mine, person: Person(id: me.id, name: "You", handle: me.handle, av: me.avatarVersion, badge: me.badge))
                            }
                            ForEach(listening) { entry in ListeningCard(entry: entry) }
                        }
                        .padding(.horizontal, Theme.gutter)
                    }
                    .padding(.bottom, 22)
                }
                JamShelf()
                if !chats.isEmpty {
                    SocialGroup(header: "Chats") {
                        ForEach(Array(chats.enumerated()), id: \.element.conv) { i, last in
                            let friend = person(in: last.conv, friends)
                            let count = social.unread[last.conv] ?? 0
                            PersonRow(person: friend, detail: (last.from.id == social.me ? "You: " : "") + last.preview,
                                      online: social.presence[friend.id]?.online == true, divider: i < chats.count - 1,
                                      onTap: { router.open(.chat(last.conv, friend.name)) }) {
                                if count > 0 { Badge(count: count) }
                            }
                        }
                    }
                }
                friendsSection(friends)
                if !social.outgoing.isEmpty {
                    SocialGroup(header: "Waiting for them") {
                        ForEach(Array(social.outgoing.enumerated()), id: \.element.id) { i, entry in
                            PersonRow(person: entry.person, detail: entry.person.handle.map { "@" + $0 }, divider: i < social.outgoing.count - 1,
                                      onTap: { router.open(.person(entry.person.id)) }) {
                                SocialButton(title: "Cancel", filled: false) { act { try await social.removeFriend(entry.person.id) } }
                            }
                        }
                    }
                }
            }
            .padding(.top, 6).padding(.bottom, 24)
        }
        .refreshable { await refresh() }
        .task {
            if !Samples.on { MessageAlerts.ask() }
            if !social.welcomed { welcome = true }
            await refresh()
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { router.open(.findPeople) } label: { Image(systemName: "person.badge.plus") }.accessibilityLabel("Find people")
                Button { router.open(.socialSettings) } label: { Image(systemName: "gearshape.fill") }.accessibilityLabel("Friends and chat")
            }
        }
        .sheet(isPresented: $welcome, onDismiss: { social.welcomed = true }) { WelcomeRules() }
    }

    @ViewBuilder
    private func friendsSection(_ friends: [FriendEntry]) -> some View {
        let social = Social.shared
        // Whoever is online comes first; the rest keep the server's order
        let all = friends.filter { social.presence[$0.person.id]?.online == true } + friends.filter { social.presence[$0.person.id]?.online != true }
        if !social.friendsLoaded {
            ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(24)
        } else if all.isEmpty {
            MessageView(title: "No friends here yet", message: "Find people by their @handle, or meet them in the community.",
                        action: ("Find people", { router.open(.findPeople) }))
                .padding(.vertical, 12).padding(.bottom, 10)
        } else {
            SocialGroup(header: all.count == 1 ? "1 friend" : "\(all.count) friends") {
                ForEach(Array(all.enumerated()), id: \.element.id) { i, entry in
                    let presence = social.presence[entry.person.id]
                    PersonRow(person: entry.person, detail: activityLine(presence, lastSong: entry.lastSong?.title, lastActive: entry.lastActive),
                              online: presence?.online == true, divider: i < all.count - 1,
                              onTap: { router.open(.person(entry.person.id)) }) {
                        Button { router.open(.chat(social.dmConv(entry.person.id), entry.person.name)) } label: {
                            Image(systemName: "ellipsis.bubble").font(.system(size: 18, weight: .medium)).foregroundStyle(Theme.fg1)
                                .frame(width: 38, height: 38).contentShape(Circle())
                        }
                        .buttonStyle(PressDip())
                        .accessibilityLabel("Message")
                    }
                }
            }
        }
    }

    /// The friend a private chat is with: from the friends list, else from what they wrote.
    private func person(in conv: String, _ friends: [FriendEntry]) -> Person {
        let social = Social.shared
        let id = social.friendId(of: conv)
        if let known = friends.first(where: { $0.person.id == id }) { return known.person }
        if let wrote = social.messages[conv]?.last(where: { $0.from.id == id }) { return wrote.from }
        return Person(id: id, name: "Friend")
    }

    private func refresh() async {
        let social = Social.shared
        do { try await social.refreshFriends() } catch { social.say(error.localizedDescription) }
        try? await social.refreshCommunity()
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { Social.shared.say(error.localizedDescription) }
        }
    }
}

/// A friend who's playing something right now: its cover, them, and a button to play it too.
private struct ListeningCard: View {
    let entry: FriendEntry
    @Environment(Router.self) private var router

    var body: some View {
        if let song = Social.shared.presence[entry.person.id]?.song {
            VStack(alignment: .leading, spacing: 0) {
                Artwork(url: song.thumbnail, cornerRadius: 14).frame(width: 150, height: 150)
                    .overlay(alignment: .bottomLeading) {
                        Avatar(person: entry.person, size: 30, online: true).padding(2).background(.black.opacity(0.55), in: Circle()).padding(8)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        Button { Player.shared.play([song]) } label: {
                            Image(systemName: "play.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 34, height: 34).background(Theme.accent, in: Circle())
                        }
                        .buttonStyle(PressDip())
                        .padding(8)
                        .accessibilityLabel("Play \(song.title)")
                    }
                Text(entry.person.name).font(Theme.font(13, .semibold)).foregroundStyle(Theme.accent).lineLimit(1).padding(.top, 8)
                Text(song.title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                Text(song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { router.open(.person(entry.person.id)) }
        }
    }
}

/// What you're playing, as friends see it on their Friends page.
private struct YouListeningCard: View {
    let song: Song
    let person: Person
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Artwork(url: song.thumbnail, cornerRadius: 14).frame(width: 150, height: 150)
                .overlay(alignment: .bottomLeading) {
                    Avatar(person: person, size: 30, online: true).padding(2).background(.black.opacity(0.55), in: Circle()).padding(8)
                }
            Text("You").font(Theme.font(13, .semibold)).foregroundStyle(Theme.accent).lineLimit(1).padding(.top, 8)
            Text(song.title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
            Text(song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
        }
        .frame(width: 150, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture { router.open(.person(person.id)) }
    }
}

/// The way into the community: how many are in it, what's unread, and a button.
private struct CommunityCard: View {
    @Environment(Router.self) private var router

    var body: some View {
        let social = Social.shared
        let unread = social.unread.filter { $0.key.hasPrefix("ch:") }.values.reduce(0, +)
        HStack(spacing: 14) {
            Image(systemName: "person.3.fill").font(.system(size: 20, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 52, height: 52).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("hidara community").font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg0)
                Text(social.communityLoaded ? "\(social.memberCount.formatted()) members" : "One place for everyone on hidara: help, ideas, music.")
                    .font(Theme.caption).foregroundStyle(Theme.fg1)
            }
            Spacer(minLength: 4)
            if unread > 0 { Badge(count: unread) }
            SocialButton(title: social.member ? "Open" : "Join", filled: !social.member) { open() }
        }
        .padding(16)
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.55), Theme.bg1, Theme.bg1], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture { open() }
    }

    /// Members land straight in the conversation; everyone else sees what the community is first.
    private func open() {
        let social = Social.shared
        if social.member, let first = social.channels.first(where: { $0.id == "general" }) ?? social.channels.first(where: { !$0.readOnly }) {
            router.open(.chat("ch:" + first.id, "#" + first.name))
        } else {
            router.open(.community)
        }
    }
}

/// The first time someone opens Friends: a hello, and the few rules that keep it friendly.
private struct WelcomeRules: View {
    @Environment(\.dismiss) private var dismiss

    private static let rules = [
        ("Be kind", "Talk to people the way you'd want them to talk to you. No insults, threats or hate."),
        ("Keep it clean", "No bad words or anything sexual. Words on hidara's list are hidden, and some stop a message."),
        ("No spam", "No floods of messages, ads or the same thing over and over. One song a minute."),
        ("Keep yourself safe", "Don't share your number, address or passwords. hidara will never ask for them."),
        ("Report, don't fight", "If someone is bothering you, report or block them from their profile."),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Welcome to friends on hidara").font(Theme.font(26, .heavy)).foregroundStyle(Theme.fg0)
                Text("See what your friends are playing, chat, share songs and hang out in the community. A few things keep it good for everyone:")
                    .font(Theme.body).foregroundStyle(Theme.fg1)
                ForEach(Self.rules, id: \.0) { rule in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(rule.0).font(Theme.font(16, .semibold)).foregroundStyle(Theme.fg0)
                        Text(rule.1).font(Theme.caption).foregroundStyle(Theme.fg2)
                    }
                }
                Text("Spamming or using bad words again and again takes you out of the community on its own.")
                    .font(Theme.caption).foregroundStyle(Theme.fg2)
                Button { dismiss() } label: {
                    Text("Got it").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .glassButton(prominent: true).tint(Theme.accent)
                .padding(.top, 6)
            }
            .padding(Theme.gutter).padding(.top, 14)
        }
        .presentationDetents([.large])
        .presentationBackground(Theme.bg1)
        .preferredColorScheme(.dark)
    }
}

// MARK: Finding people

/// Finding someone by their @handle.
struct FindPeopleView: View {
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var results: [Person]?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let results {
                    if results.isEmpty {
                        Text("Nobody with that handle.").font(Theme.body).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter)
                    } else {
                        SocialGroup {
                            ForEach(Array(results.enumerated()), id: \.element.id) { i, person in
                                PersonRow(person: person, detail: person.handle.map { "@" + $0 }, divider: i < results.count - 1,
                                          onTap: { router.open(.person(person.id)) })
                            }
                        }
                    }
                } else {
                    Text("Type someone's @handle to find them. Friends see each other's listening and can chat.")
                        .font(Theme.body).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter)
                }
            }
            .padding(.top, 10)
        }
        .background(Theme.bg0)
        .navigationTitle("Find people")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search by @handle")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .task(id: query) {
            let q = query.trimmed.replacingOccurrences(of: "@", with: "")
            guard q.count >= 2 else { results = nil; return }
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled { return }
            results = await Social.shared.search(q)
        }
    }
}
