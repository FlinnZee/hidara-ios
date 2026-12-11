import SwiftUI

/// Someone's profile: who they are, since when, what they're playing or played, their Wrapped.
struct PersonView: View {
    let id: String

    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var profile: PublicProfile?
    @State private var problem: String?
    @State private var version = 0
    @State private var reporting = false
    @State private var blocking = false
    @State private var unfriending = false
    /// Your own profile as "friend" or "anyone" sees it; nil for your own view
    @State private var previewAs: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let profile {
                    page(profile)
                } else if let problem {
                    Text(problem).font(Theme.body).foregroundStyle(Theme.fg1).padding(Theme.gutter)
                } else {
                    ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(40)
                }
            }
        }
        .background(Theme.bg0)
        .navigationTitle(profile?.person.handle.map { "@" + $0 } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(version)|\(previewAs ?? "")") {
            do {
                profile = try await Social.shared.profile(id, asSeenBy: previewAs)
                problem = nil
            } catch {
                if profile == nil { problem = error.localizedDescription }
            }
        }
        .sheet(isPresented: $reporting) {
            if let person = profile?.person { ReportSheet(person: person) }
        }
        .alert("Block @" + (profile?.person.handle ?? ""), isPresented: $blocking) {
            Button("Block", role: .destructive) {
                act {
                    try await Social.shared.block(id)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("They won't be able to find you, see your profile or message you. You won't see their messages in the community. They aren't told.")
        }
        .alert("Remove friend", isPresented: $unfriending) {
            Button("Remove friend", role: .destructive) { act { try await Social.shared.removeFriend(id) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You'll stop seeing each other's listening and can't chat until you're friends again.")
        }
    }

    /// The friends list knows about a request or an accept before the profile is fetched again.
    private func standing(_ profile: PublicProfile) -> String {
        let social = Social.shared
        // Looking at yourself as someone else would
        if let preview = profile.preview { return preview == "friend" ? "friends" : "none" }
        if profile.relation == "me" { return "me" }
        if !social.friendsLoaded { return profile.relation }
        if social.friends.contains(where: { $0.person.id == id }) { return "friends" }
        if social.incoming.contains(where: { $0.person.id == id }) { return "incoming" }
        if social.outgoing.contains(where: { $0.person.id == id }) { return "outgoing" }
        return "none"
    }

    @ViewBuilder
    private func page(_ profile: PublicProfile) -> some View {
        let live = Social.shared.presence[id]
        let relation = standing(profile)
        let playing = live?.online == true ? live?.song : nil
        header(profile, online: live?.online == true)
        if profile.relation == "me" || profile.preview != nil { previewPicker.padding(.bottom, 18) }
        if profile.preview == nil { actions(profile, relation).padding(.bottom, 24) }
        if !profile.ranks.isEmpty { rankChips(profile.ranks).padding(.bottom, 22) }
        if let song = playing { nowCard(song, playing: live?.playing == true).padding(.bottom, 22) }
        if relation == "friends" || relation == "me" {
            let recent = profile.recent
            // Nothing in the list and a song on right now: the card above says it all
            if !(recent?.isEmpty != false && playing != nil) {
                SectionHeader(title: "Recently played").padding(.bottom, 8)
                if let recent {
                    if recent.isEmpty {
                        Text("Nothing played yet.").font(Theme.body).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter)
                    } else {
                        let songs = recent.prefix(6).map { $0.0 }
                        ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
                            SongRow(song: song) { Player.shared.play(songs, from: i) }
                        }
                    }
                } else {
                    Text("Keeps their listening private.").font(Theme.body).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter)
                }
                Color.clear.frame(height: 22)
            }
        }
        if let wrapped = profile.wrapped { WrappedCard(wrapped: wrapped).padding(.bottom, 22) }
        if relation != "me" && profile.preview == nil {
            SocialGroup {
                SocialRow(title: "Report", icon: "flag.fill", iconColor: Color(hex: 0xFF9F0A), onTap: { reporting = true })
                SocialRow(title: "Block", icon: "nosign", iconColor: Theme.danger, titleColor: Theme.danger, divider: false, onTap: { blocking = true })
            }
        }
    }

    private func header(_ profile: PublicProfile, online: Bool) -> some View {
        let person = profile.person
        var facts: [String] = []
        if profile.joined > 0 {
            let since = Date(timeIntervalSince1970: Double(profile.joined) / 1000).formatted(date: .abbreviated, time: .omitted)
            facts.append("Member since " + since)
        }
        facts.append(profile.friends == 1 ? "1 friend" : "\(profile.friends) friends")
        return VStack(spacing: 0) {
            Avatar(person: person, size: 104, online: online)
            HStack(spacing: 8) {
                Text(person.name).font(Theme.font(26, .bold)).foregroundStyle(Theme.fg0).multilineTextAlignment(.center)
                if let badge = person.badge { BadgeMark(badge: badge) }
                RoleMarks(roles: person.roleList)
                if person.isOld { OgMark() }
            }
            .padding(.top, 12)
            if let handle = person.handle { Text("@" + handle).font(Theme.body).foregroundStyle(Theme.fg2) }
            if !profile.bio.trimmed.isEmpty {
                Text(profile.bio).font(Theme.body).foregroundStyle(Theme.fg1).multilineTextAlignment(.center)
                    .padding(.top, 8).padding(.horizontal, 32)
            }
            Text(facts.joined(separator: "  ·  ")).font(Theme.label).foregroundStyle(Theme.fg2).padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8).padding(.bottom, 14)
    }

    private func actions(_ profile: PublicProfile, _ relation: String) -> some View {
        let social = Social.shared
        return HStack(spacing: 10) {
            switch relation {
            case "me":
                SocialButton(title: "Friends and chat", filled: false) { router.open(.socialSettings) }
            case "friends":
                SocialButton(title: "Message") { router.open(.chat(social.dmConv(id), profile.person.name)) }
                SocialButton(title: "Remove friend", filled: false) { unfriending = true }
            case "incoming":
                SocialButton(title: "Accept") { act { try await social.addFriend(id) } }
                SocialButton(title: "Decline", filled: false) { act { try await social.removeFriend(id) } }
            case "outgoing":
                SocialButton(title: "Cancel request", filled: false) { act { try await social.removeFriend(id) } }
            default:
                SocialButton(title: "Add friend") { act { try await social.addFriend(id) } }
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// Live: what they're playing right now.
    private func nowCard(_ song: Song, playing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Listening now")
            HStack(spacing: 12) {
                Artwork(url: song.thumbnail, cornerRadius: 10).frame(width: 58, height: 58)
                VStack(alignment: .leading, spacing: 1) {
                    Text(playing ? "Listening now" : "Paused").font(Theme.label).foregroundStyle(playing ? onlineGreen : Theme.fg2)
                    Text(song.title).font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                    Text(song.artistLine).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(Theme.accent, in: Circle())
            }
            .padding(12)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
            .contentShape(Rectangle())
            .onTapGesture { Player.shared.play([song]) }
        }
    }

    /// You, or you as a friend or anyone else sees you.
    private var previewPicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Seen by", selection: $previewAs) {
                Text("You").tag(String?.none)
                Text("A friend").tag(String?.some("friend"))
                Text("Anyone").tag(String?.some("anyone"))
            }
            .pickerStyle(.segmented)
            if previewAs != nil {
                Text(previewAs == "friend" ? "This is how your profile looks to a friend." : "This is how your profile looks to someone who isn't your friend.")
                    .font(Theme.caption).foregroundStyle(Theme.fg2)
            }
        }
        .padding(.horizontal, Theme.gutter)
    }

    /// Places in the first ten of the leaderboards.
    private func rankChips(_ ranks: [BoardRank]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ranks, id: \.self) { r in
                    HStack(spacing: 6) {
                        Image(systemName: "trophy.fill").font(.system(size: 12)).foregroundStyle(medal(r.rank) ?? Theme.accent)
                        Text("#\(r.rank) \(BoardCats.label(r.cat)), \(r.period == "week" ? "this week" : "all time")")
                            .font(Theme.font(13, .semibold)).foregroundStyle(Theme.fg0)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(Theme.bg1, in: Capsule())
                    .onTapGesture { router.tab = .ranks }
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                version += 1
            } catch {
                Social.shared.say(error.localizedDescription)
            }
        }
    }
}

/// A friend's Wrapped, small: minutes, top songs and artists, on the app's own colours.
struct WrappedCard: View {
    let wrapped: WrappedShare

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Wrapped " + wrapped.period).font(Theme.font(14, .semibold)).foregroundStyle(.white.opacity(0.85))
            Text(wrapped.minutes.formatted()).font(Theme.font(44, .heavy)).foregroundStyle(.white).padding(.top, 6)
            Text(wrapped.history ? "minutes listened, with YouTube Music history" : "minutes listened").font(Theme.caption).foregroundStyle(.white.opacity(0.8))
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top songs").font(Theme.label).foregroundStyle(.white.opacity(0.75))
                    ForEach(Array(wrapped.topSongs.prefix(5).enumerated()), id: \.offset) { i, song in
                        Text("\(i + 1). \(song.title)").font(Theme.body).foregroundStyle(.white).lineLimit(1)
                        if !song.artist.trimmed.isEmpty {
                            Text(song.artist).font(Theme.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1).padding(.leading, 16)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Top artists").font(Theme.label).foregroundStyle(.white.opacity(0.75))
                    ForEach(Array(wrapped.topArtists.prefix(5).enumerated()), id: \.offset) { i, name in
                        Text("\(i + 1). \(name)").font(Theme.body).foregroundStyle(.white).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.top, 14)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.accent, Color(hex: 0x3A1D6E), Color(hex: 0x0C2A33)], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .padding(.horizontal, 16)
    }
}
