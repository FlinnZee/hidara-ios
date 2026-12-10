import SwiftUI
import UIKit

// Jams look like the player: the cover of what's on, blurred, fills the back, and everything
// sits on it as panes of glass. Like the player, these screens are dark whatever is behind them.

enum JamInk {
    static let one = Color.white
    static let two = Color.white.opacity(0.72)
    static let three = Color.white.opacity(0.48)
    static let warn = Color(hex: 0xFF8A80)
}

extension View {
    /// A pane of glass over the blurred cover.
    func jamGlass(_ radius: CGFloat = 22) -> some View {
        glass(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    /// A recess in the glass: what's typed into, or a code to read.
    func jamWell(_ radius: CGFloat = 16) -> some View {
        background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
    }
}

/// The blurred cover behind a Jam screen or sheet, dimmed so words read on any artwork.
struct JamField: View {
    let cover: String?
    @State private var look: ArtworkLook?

    var body: some View {
        ZStack {
            Color(hex: 0x111113)
            if let look {
                Color.clear
                    .overlay { Image(decorative: look.blurred, scale: 1).resizable().interpolation(.high).scaledToFill() }
                    .clipped()
                    .id(look.id)
                    .transition(.opacity)
            }
            // The cover's own colours stay in sight (glass needs something behind it); it darkens downwards, where the words are
            LinearGradient(colors: [.black.opacity(0.08), .black.opacity(0.44)], startPoint: .top, endPoint: .bottom)
        }
        .animation(.easeInOut(duration: 0.6), value: look?.id)
        .task(id: cover) { look = await ArtworkLook.of(cover) }
    }
}

func accessWords(_ access: String, short: Bool = false) -> String {
    switch access {
    case "open": return short ? "Community" : "Open to the community"
    case "friends": return short ? "Friends" : "Friends only"
    default: return "Invite only"
    }
}

func accessIcon(_ access: String) -> String {
    switch access {
    case "open": return "person.3.fill"
    case "friends": return "person.fill"
    default: return "lock.fill"
    }
}

func listeningWords(_ count: Int) -> String { count == 1 ? "1 listening" : "\(count) listening" }

/// What went wrong with a Jam, in words: the hub's own when it gave any.
func jamProblem(_ error: Error) -> String { (error as? CloudError)?.message ?? JamClient.Words.offline }

/// A filled pill for the one thing to do; `quiet` for the second thing.
struct JamButton: View {
    let title: String
    var icon: String? = nil
    var quiet = false
    var enabled = true
    var wide = false
    var height: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let icon { Image(systemName: icon).font(.system(size: 15, weight: .semibold)) }
                Text(title).font(Theme.font(15, .semibold)).lineLimit(1)
            }
            .foregroundStyle(enabled ? Color.white : JamInk.three)
            .padding(.horizontal, 18)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: height)
            .background(quiet || !enabled ? Color.white.opacity(0.14) : Theme.accent, in: Capsule())
        }
        .buttonStyle(PressDip(scale: 0.96))
        .disabled(!enabled)
    }
}

/// Walks into a Jam and opens its room.
@MainActor
func joinJam(_ id: String, router: Router) {
    let jams = Social.shared.jams
    if jams.state?.id == id {
        router.open(.jam)
        return
    }
    Task {
        do {
            try await jams.join(id)
            router.open(.jam)
        } catch {
            Social.shared.say(jamProblem(error))
        }
    }
}

// MARK: Jams on the Friends page

/// Jams on the Friends page and in the community: the one this phone is in, the ones to walk
/// into, a code to type, and a way to start one. `openOnly` keeps to the community's open Jams.
struct JamShelf: View {
    var openOnly = false
    var header = true

    @Environment(Router.self) private var router
    @State private var list: JamList?
    @State private var problem: String?
    @State private var creating = false
    @State private var code = ""

    var body: some View {
        let social = Social.shared
        let mine = social.jams.state
        VStack(alignment: .leading, spacing: 10) {
            if header { SectionHeader(title: "Jams") }
            if let mine {
                MyJamRow(jam: mine) { router.open(.jam) }
            } else {
                startCard
                if !openOnly { codeRow }
            }
            others(mine)
        }
        .padding(.bottom, 22)
        // The list is asked for again every little while, only while this is on screen and connected
        .task(id: "\(social.online) \(mine?.id ?? "")") {
            guard social.online else { return }
            while !Task.isCancelled {
                do {
                    list = try await social.jams.list()
                    problem = nil
                } catch let error as CloudError {
                    problem = error.message
                } catch {}
                try? await Task.sleep(for: .seconds(15))
            }
        }
        .sheet(isPresented: $creating) {
            JamCreateSheet(list: list) { router.open(.jam) }
        }
    }

    /// Start one: the cover of what's playing shows through, as it will in the room.
    private var startCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "headphones").font(.system(size: 22, weight: .semibold)).foregroundStyle(JamInk.one)
                    .frame(width: 52, height: 52).jamGlass(16)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start a Jam").font(Theme.font(17, .semibold)).foregroundStyle(JamInk.one)
                    Text("Listen together. Everyone hears the same song at the same moment.").font(Theme.caption).foregroundStyle(JamInk.two)
                }
            }
            JamButton(title: "Start Jam", icon: "plus", enabled: list?.on != false, wide: true) { creating = true }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { JamField(cover: Player.shared.current?.thumbnail) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
    }

    /// A code someone passed on.
    private var codeRow: some View {
        let typed = !code.trimmed.isEmpty
        return HStack(spacing: 10) {
            Image(systemName: "number").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.fg2)
            TextField("Have a code?", text: $code)
                .font(Theme.body).kerning(1).foregroundStyle(Theme.fg0)
                .textInputAutocapitalization(.characters).autocorrectionDisabled().submitLabel(.go)
                .onChange(of: code) { _, text in
                    let kept = String(text.uppercased().prefix(14))
                    if kept != text { code = kept }
                }
                .onSubmit(enter)
            SocialButton(title: "Join", filled: typed, enabled: typed, action: enter)
        }
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 16)
    }

    private func enter() {
        guard let id = JamClock.idOf(code) else {
            Social.shared.say("A Jam's code is 6 letters and numbers, like JAM-7K2Q9F.")
            return
        }
        code = ""
        joinJam(id, router: router)
    }

    @ViewBuilder
    private func others(_ mine: JamState?) -> some View {
        let found = (list?.jams ?? []).filter { $0.id != mine?.id && (!openOnly || $0.access == "open") }.prefix(12)
        if list?.on == false {
            note("Jams are resting for a moment. Try again a little later.")
        } else if !found.isEmpty {
            VStack(spacing: 0) {
                ForEach(Array(found.enumerated()), id: \.element.id) { i, jam in
                    JamRow(jam: jam, divider: i < found.count - 1) { joinJam(jam.id, router: router) }
                }
            }
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.horizontal, 16)
        } else if mine == nil {
            if let problem {
                note(problem)
            } else if list != nil {
                note("No Jams to walk into right now. Start one and invite your friends.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.caption).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter).padding(.vertical, 4)
    }
}

/// The Jam this phone is in, as a way back to its room.
private struct MyJamRow: View {
    let jam: JamState
    let onOpen: () -> Void

    var body: some View {
        let song = jam.current?.song
        HStack(spacing: 14) {
            Artwork(url: song?.thumbnail, cornerRadius: 14, placeholder: "headphones").frame(width: 56, height: 56)
                .overlay(alignment: .bottomTrailing) {
                    if song != nil {
                        Image(systemName: "waveform").font(.system(size: 10, weight: .bold)).foregroundStyle(JamInk.one)
                            .symbolEffect(.variableColor.iterative, isActive: jam.playing && !jam.done)
                            .frame(width: 20, height: 20).background(.black.opacity(0.55), in: Circle()).padding(4)
                    }
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(jam.title).font(Theme.font(17, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
                Text("You're in this Jam.").font(Theme.caption).foregroundStyle(JamInk.two).lineLimit(1)
                Text(listeningWords(jam.members.count) + ", " + accessWords(jam.access, short: true))
                    .font(Theme.font(11, .medium)).foregroundStyle(JamInk.three).lineLimit(1)
            }
            Spacer(minLength: 6)
            JamButton(title: "Open", quiet: true, action: onOpen)
        }
        .padding(14)
        .background { JamField(cover: song?.thumbnail) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 16)
        .contentShape(Rectangle())
        .onTapGesture(perform: onOpen)
    }
}

/// A Jam to walk into.
private struct JamRow: View {
    let jam: JamSummary
    let divider: Bool
    let onJoin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: jam.song?.thumbnail, cornerRadius: 12, placeholder: "headphones").frame(width: 50, height: 50)
                .overlay(alignment: .bottomTrailing) {
                    Avatar(person: jam.host, size: 20).padding(2).background(.black.opacity(0.55), in: Circle()).offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                Text(jam.title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                Text(jam.song.map { "♫ " + $0.title } ?? "Hosted by \(jam.host.name)").font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                HStack(spacing: 5) {
                    Image(systemName: accessIcon(jam.access)).font(.system(size: 9, weight: .semibold))
                    Text(accessWords(jam.access, short: true) + ", " + listeningWords(jam.count)).font(Theme.font(11, .medium)).lineLimit(1)
                }
                .foregroundStyle(Theme.fg2)
            }
            Spacer(minLength: 6)
            SocialButton(title: "Join", action: onJoin)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .contentShape(Rectangle())
        .onTapGesture(perform: onJoin)
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 74) }
        }
    }
}

// MARK: Starting one

/// Starting a Jam: its name, who may walk in, and what it opens with, on glass over the cover of what's playing.
struct JamCreateSheet: View {
    let list: JamList?
    let onStarted: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var fresh: JamList?
    @State private var title = ""
    @State private var access = "friends"
    @State private var steerAll = false
    @State private var working = false
    @State private var problem: String?

    private static let kinds = [
        ("open", "Anyone in the hidara community can find it and walk in."),
        ("friends", "Your friends see it and can walk in."),
        ("invite", "Only people you give the code or an invitation to."),
    ]

    var body: some View {
        let song = Player.shared.current
        let opens = song.flatMap { JamClock.streamable($0) ? $0 : nil }
        // The rest of what's queued here (a playlist played or shuffled) comes along, in the order it would have played
        let upcoming = Player.shared.upcomingPicks.filter(JamClock.streamable)
        let member = Social.shared.member
        let info = fresh ?? list
        let canStart = !working && info?.on != false && info?.left != 0 && (access != "open" || member)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Start a Jam").font(Theme.headline).foregroundStyle(JamInk.one)
                    Text("Listen together. Everyone hears the same song at the same moment.").font(Theme.body).foregroundStyle(JamInk.two)
                }
                .padding(.bottom, 4)
                namePane
                whoPane(member)
                opensPane(song, opens, more: upcoming.count)
                if access != "open" { steerPane }
                Text("Sound effects and the equalizer rest in a Jam, so everyone hears the song the same way. Yours come back when you leave.")
                    .font(Theme.caption).foregroundStyle(JamInk.two).padding(.horizontal, 4)
                if let problem { Text(problem).font(Theme.caption).foregroundStyle(JamInk.warn).padding(.horizontal, 4) }
                JamButton(title: working ? "Starting…" : "Start Jam", icon: "headphones", enabled: canStart, wide: true, height: 50) { start(opens, upcoming) }
                    .padding(.top, 4)
                if let foot = foot(info) {
                    Text(foot).font(Theme.label).foregroundStyle(JamInk.two).frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 18).padding(.top, 28).padding(.bottom, 18)
        }
        .scrollDismissesKeyboard(.interactively)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground { JamField(cover: song?.thumbnail) }
        .preferredColorScheme(.dark)
        .task { if list == nil { fresh = try? await Social.shared.jams.list() } }
    }

    private var namePane: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name").font(Theme.label).foregroundStyle(JamInk.two)
            TextField("", text: $title, prompt: Text("\(Cloud.shared.profile?.name ?? "")'s Jam").foregroundStyle(JamInk.three))
                .font(Theme.font(17)).foregroundStyle(JamInk.one).submitLabel(.done)
                .onChange(of: title) { _, text in
                    if text.count > 40 { title = String(text.prefix(40)) }
                    problem = nil
                }
                .padding(.horizontal, 14).padding(.vertical, 13)
                .jamWell()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }

    private func whoPane(_ member: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Who can join").font(Theme.label).foregroundStyle(JamInk.two)
            ForEach(Self.kinds, id: \.0) { key, words in
                let on = access == key
                let allowed = key != "open" || member
                HStack(spacing: 12) {
                    Image(systemName: accessIcon(key)).font(.system(size: 15, weight: .semibold)).frame(width: 22)
                        .foregroundStyle(allowed ? JamInk.one : JamInk.three)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(accessWords(key)).font(Theme.font(15, .semibold)).foregroundStyle(allowed ? JamInk.one : JamInk.three)
                        Text(allowed ? words : "Join the community to start an open Jam.").font(Theme.caption)
                            .foregroundStyle(allowed ? JamInk.two : JamInk.three)
                    }
                    Spacer(minLength: 4)
                    if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(JamInk.one) }
                }
                .padding(.horizontal, 12).padding(.vertical, 11)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    if on {
                        shape.fill(Theme.accent.opacity(0.28)).overlay(shape.stroke(Theme.accent.opacity(0.7), lineWidth: 1))
                    } else {
                        shape.fill(Color.black.opacity(0.28)).overlay(shape.stroke(Color.white.opacity(0.08), lineWidth: 1))
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture {
                    guard allowed else { return }
                    access = key
                    problem = nil
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }

    /// Friends and invite-only Jams can share the controls from the start.
    private var steerPane: some View {
        Toggle(isOn: $steerAll) {
            VStack(alignment: .leading, spacing: 1) {
                Text("Let everyone steer").font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one)
                Text("Play, pause, skip and take songs out, not only add them.").font(Theme.caption).foregroundStyle(JamInk.two)
            }
        }
        .tint(Theme.accent)
        .padding(14)
        .jamGlass()
    }

    private func opensPane(_ song: Song?, _ opens: Song?, more: Int) -> some View {
        HStack(spacing: 12) {
            Artwork(url: opens?.thumbnail, cornerRadius: 12).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text("Opens with").font(Theme.label).foregroundStyle(JamInk.two)
                if let opens {
                    Text(opens.title).font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
                    Text(opens.artistLine).font(Theme.caption).foregroundStyle(JamInk.two).lineLimit(1)
                    if more > 0 {
                        Text("and \(min(more, 199)) more from your queue").font(Theme.label).foregroundStyle(JamInk.two).lineLimit(1)
                    }
                } else {
                    Text(song != nil ? "A file on this phone can't open a Jam. Add songs once you're in." : "Nothing is playing. Add songs once you're in.")
                        .font(Theme.caption).foregroundStyle(JamInk.one)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .jamGlass()
    }

    private func foot(_ info: JamList?) -> String? {
        guard let info else { return nil }
        if !info.on { return "Jams are resting for a moment. Try again a little later." }
        if info.left == 0 {
            let hours = min(max(Int((info.again - nowMs() + 3_599_999) / 3_600_000), 1), 24)
            return "You've started \(info.perDay) Jams today. You can start another in \(hours) h."
        }
        return "\(info.left) of \(info.perDay) Jams left today"
    }

    private func start(_ opens: Song?, _ upcoming: [Song]) {
        guard !working else { return }
        working = true
        problem = nil
        let player = Player.shared
        Task {
            do {
                let shared = steerAll && access != "open"
                try await Social.shared.jams.start(title: title, access: access, track: opens,
                                                   positionMs: Int64(player.positionNow * 1000), playing: player.isPlaying,
                                                   upcoming: upcoming, perms: JamPerms(control: shared, remove: shared))
                dismiss()
                onStarted()
            } catch {
                problem = jamProblem(error)
            }
            working = false
        }
    }
}

// MARK: Inviting

/// Inviting people: the code to pass on, and an invitation dropped into a chat (one a minute).
struct JamInviteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sent = Set<String>()
    @State private var sending: String?
    @State private var problem: String?

    var body: some View {
        let social = Social.shared
        let jam = social.jams.state
        ScrollView {
            if let jam {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Invite to the Jam").font(Theme.headline).foregroundStyle(JamInk.one)
                        Text(accessWords(jam.access)).font(Theme.body).foregroundStyle(JamInk.two)
                    }
                    .padding(.bottom, 4)
                    codePane(JamClock.code(jam.id))
                    if jam.access == "invite" && !jam.mine {
                        Text("Only the host sends invitations to an invite-only Jam. The code still works for anyone you give it to.")
                            .font(Theme.caption).foregroundStyle(JamInk.two).padding(14).frame(maxWidth: .infinity, alignment: .leading).jamGlass()
                    } else {
                        if let problem { Text(problem).font(Theme.caption).foregroundStyle(JamInk.warn).padding(.horizontal, 4) }
                        channelsPane(jam)
                        friendsPane(jam)
                        Text("One invitation a minute, so chats don't fill up with them.").font(Theme.label).foregroundStyle(JamInk.two)
                            .frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 18).padding(.top, 28).padding(.bottom, 18)
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        .presentationBackground { JamField(cover: jam?.current?.song.thumbnail) }
        .preferredColorScheme(.dark)
        .task { if !social.friendsLoaded { _ = try? await social.refreshFriends() } }
        .onChange(of: jam == nil) { _, over in if over { dismiss() } }
    }

    /// The code, big enough to read out.
    private func codePane(_ code: String) -> some View {
        VStack(spacing: 12) {
            Text(code).font(Theme.font(30, .semibold)).kerning(4).foregroundStyle(JamInk.one).lineLimit(1).minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity).padding(.vertical, 16).jamWell()
            JamButton(title: "Copy", icon: "doc.on.doc", quiet: true) {
                UIPasteboard.general.string = code
                Social.shared.say("Code copied.")
            }
            Text("Anyone you give this code to can type it under Friends to join.").font(Theme.caption).foregroundStyle(JamInk.two)
                .multilineTextAlignment(.center)
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .jamGlass()
    }

    /// An open Jam can go into the community's channels.
    @ViewBuilder
    private func channelsPane(_ jam: JamState) -> some View {
        let social = Social.shared
        let channels = jam.access == "open" && social.member ? social.channels.filter { !$0.readOnly && $0.id != "bug-reports" } : []
        if !channels.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text("Community").font(Theme.label).foregroundStyle(JamInk.two).padding(.horizontal, 14).padding(.vertical, 6)
                ForEach(channels) { channel in
                    let conv = "ch:" + channel.id
                    InviteRow(title: channel.name, subtitle: nil, sent: sent.contains(conv), busy: sending != nil, onSend: { send(conv) }) {
                        Image(systemName: "number").font(.system(size: 14, weight: .semibold)).foregroundStyle(JamInk.one)
                            .frame(width: 36, height: 36).jamWell(18)
                    }
                }
            }
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .jamGlass()
        }
    }

    private func friendsPane(_ jam: JamState) -> some View {
        let social = Social.shared
        let online = social.friends.filter { social.presence[$0.person.id]?.online == true }
        let people = online + social.friends.filter { social.presence[$0.person.id]?.online != true }
        return VStack(alignment: .leading, spacing: 0) {
            Text("Friends").font(Theme.label).foregroundStyle(JamInk.two).padding(.horizontal, 14).padding(.vertical, 6)
            if people.isEmpty {
                Text("Add friends to send them an invitation, or pass on the code.").font(Theme.caption).foregroundStyle(JamInk.two)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            ForEach(people) { entry in
                let conv = social.dmConv(entry.person.id)
                let inJam = jam.members.contains { $0.id == entry.person.id }
                InviteRow(title: entry.person.name, subtitle: inJam ? "In the Jam" : entry.person.handle.map { "@" + $0 },
                          sent: sent.contains(conv), busy: sending != nil, onSend: inJam ? nil : { send(conv) }) {
                    Avatar(person: entry.person, size: 36, online: social.presence[entry.person.id]?.online == true)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }

    private func send(_ conv: String) {
        guard sending == nil else { return }
        sending = conv
        problem = nil
        Task {
            do {
                try await Social.shared.shareJam(conv)
                sent.insert(conv)
            } catch {
                problem = jamProblem(error)
            }
            sending = nil
        }
    }
}

private struct InviteRow<Lead: View>: View {
    let title: String
    let subtitle: String?
    let sent: Bool
    let busy: Bool
    let onSend: (() -> Void)?
    @ViewBuilder var lead: Lead

    var body: some View {
        HStack(spacing: 12) {
            lead
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
                if let subtitle { Text(subtitle).font(Theme.caption).foregroundStyle(JamInk.two).lineLimit(1) }
            }
            Spacer(minLength: 6)
            if let onSend {
                if sent {
                    Label("Sent", systemImage: "checkmark").font(Theme.font(14, .semibold)).foregroundStyle(JamInk.two)
                } else {
                    JamButton(title: "Send", enabled: !busy, action: onSend)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
    }
}

// MARK: An invitation in a chat

/// An invitation to a Jam in a chat: what it is, how it's doing now, and a way in.
struct JamCardView: View {
    let card: JamCard
    let mine: Bool
    @Environment(Router.self) private var router

    var body: some View {
        let social = Social.shared
        let current = social.jams.state
        let peek = social.jamPeeks[card.id]
        let inIt = current?.id == card.id
        let over = !inIt && peek != nil && peek?.jam == nil
        let now = peek?.jam
        let ink: Color = mine ? .white : Theme.fg0
        let ink2: Color = mine ? .white.opacity(0.8) : Theme.fg2
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Artwork(url: (inIt ? current?.current?.song : now?.song)?.thumbnail, cornerRadius: 12, placeholder: "headphones")
                    .frame(width: 52, height: 52)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "headphones").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 20, height: 20).background(.black.opacity(0.6), in: Circle()).padding(3)
                    }
                VStack(alignment: .leading, spacing: 1) {
                    Text(now?.title ?? card.title).font(Theme.font(15, .semibold)).foregroundStyle(ink).lineLimit(1)
                    Text("Hosted by \(now?.host.name ?? card.hostName)").font(Theme.caption).foregroundStyle(ink2).lineLimit(1)
                    Text(status(inIt: inIt, over: over, now: now)).font(Theme.font(11, .medium)).foregroundStyle(ink2).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if !over {
                Button { joinJam(card.id, router: router) } label: {
                    Text(inIt ? "Open" : "Join").font(Theme.font(15, .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 9)
                        .background(mine ? Color.white.opacity(0.22) : Theme.accent, in: Capsule())
                }
                .buttonStyle(PressDip(scale: 0.97))
            }
        }
        .frame(width: 240)
        .padding(.vertical, 2)
        .task(id: "\(card.id) \(social.online)") { if social.online { social.peekJam(card.id) } }
    }

    private func status(inIt: Bool, over: Bool, now: JamSummary?) -> String {
        if inIt { return "You're in this Jam." }
        if over { return "This Jam has ended." }
        if let now { return listeningWords(now.count) + (now.song.map { ", ♫ " + $0.title } ?? "") }
        return accessWords(card.access)
    }
}

// MARK: Jams, from a channel

/// A slim line under a channel's title: the open Jams on right now (or the one this phone is in), and the way to them.
struct JamsBar: View {
    @Environment(Router.self) private var router
    @State private var open = 0

    var body: some View {
        let social = Social.shared
        let room = social.jams.state
        Button { router.open(room != nil ? .jam : .jams) } label: {
            HStack(spacing: 8) {
                Image(systemName: "headphones").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                Text(words(room)).font(Theme.font(14, .semibold)).foregroundStyle(room != nil || open > 0 ? Theme.fg0 : Theme.fg2).lineLimit(1)
                Spacer(minLength: 6)
                Text(room != nil ? "Open" : "Jams").font(Theme.font(14, .semibold)).foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, Theme.gutter).padding(.bottom, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDip(scale: 0.99))
        .task(id: social.online) {
            guard social.online else { return }
            while !Task.isCancelled {
                if let list = try? await social.jams.list() { open = list.jams.filter { $0.access == "open" }.count }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }

    private func words(_ room: JamState?) -> String {
        if let room { return "You're in \(room.title)" }
        if open == 1 { return "1 Jam on now" }
        if open > 1 { return "\(open) Jams on now" }
        return "Listen together: start a Jam"
    }
}
