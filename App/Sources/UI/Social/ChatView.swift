import PhotosUI
import SwiftUI
import UIKit

/// The reactions on offer.
let chatReactions = ["👍", "❤️", "😂", "😮", "😢", "🙏"]

/// The kinds of message this version of hidara can show. A newer app may send others.
private let knownKinds: Set<String> = ["text", "song", "voice", "image", "jam"]
private let dayMs: Int64 = 86_400_000
/// How long the server keeps a chat.
private let keepDays: Int64 = 30
/// How far a message is pulled to the right to reply to it.
private let swipeReply: CGFloat = 64

/// When this phone last shared a song in a chat: one a minute, in any chat.
@MainActor
private enum SongGap {
    static var sentAt: Int64 = 0
    static let gapMs: Int64 = 60_000
}

extension Pic: Identifiable {
    var id: URL { url }
}

/// A conversation: a private chat with a friend, or the community's channels.
/// A chat has the whole screen: the tab bar steps away.
struct ChatView: View {
    let conv: String
    let title: String

    var body: some View {
        Group {
            if conv.hasPrefix("ch:") {
                ChannelChat(first: String(conv.dropFirst(3)))
            } else {
                DirectChat(conv: conv, name: title)
            }
        }
        .toolbar(.hidden, for: .tabBar)
        .background(EdgeBackOnly())
    }
}

/// Messages are pulled sideways to reply, so going back by swiping starts at the screen's edge here.
private struct EdgeBackOnly: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Holder { Holder() }
    func updateUIViewController(_ controller: Holder, context: Context) {}

    final class Holder: UIViewController {
        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            wholePageSwipe(false)
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            wholePageSwipe(true)
        }

        private func wholePageSwipe(_ on: Bool) {
            if #available(iOS 26.0, *) { navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = on }
        }
    }
}

/// What a chat screen is told about the conversation it shows.
private struct ChatSetup {
    var conv: String
    var title: String
    var subtitle: String?
    var subtitleAccent = false
    var avatar: Person?
    var online = false
    var channel = false
    var readOnly = false
    var readOnlyText = "Only hidara posts here."
    var onReadOnlyTap: (() -> Void)?
    var hint: String?
    var onTyping: (() -> Void)?
    /// Who's typing, shown as a bubble at the foot of a channel.
    var typingNames: [String] = []
    /// What hidara pinned to the top of a channel, the newest pin first.
    var pinned: [ChatMessage] = []
}

// MARK: A friend

/// A private chat with a friend.
private struct DirectChat: View {
    let conv: String
    let name: String
    @State private var now = Date()

    var body: some View {
        let social = Social.shared
        let friendId = social.friendId(of: conv)
        let entry = social.friends.first { $0.person.id == friendId }
        let person = entry?.person ?? social.messages[conv]?.last(where: { $0.from.id == friendId })?.from ?? Person(id: friendId, name: name)
        let live = social.presence[friendId]
        let typedAt = social.typing[friendId]
        let isTyping = typedAt.map { now.timeIntervalSince($0) < Social.typingSeconds } ?? false
        let setup = ChatSetup(
            conv: conv, title: person.name.trimmed.isEmpty ? "@" + (person.handle ?? "") : person.name,
            subtitle: subtitle(isTyping, live, entry), subtitleAccent: isTyping, avatar: person, online: live?.online == true,
            readOnly: social.friendsLoaded && entry == nil, readOnlyText: "You can chat once you're friends again.",
            onTyping: { social.typingTo(friendId) })
        ChatScreen(setup: setup, strip: { EmptyView() }, actions: { EmptyView() })
            // The clock runs only while they're typing, to notice when they stop
            .task(id: typedAt) {
                now = Date()
                while let typedAt, Date().timeIntervalSince(typedAt) < Social.typingSeconds {
                    try? await Task.sleep(for: .seconds(1))
                    now = Date()
                }
            }
    }

    private func subtitle(_ typing: Bool, _ live: Presence?, _ entry: FriendEntry?) -> String? {
        if typing { return "typing…" }
        if let live, live.online {
            if live.playing, let song = live.song { return "♫ " + song.title }
            return "Online"
        }
        if let active = live?.lastActive ?? entry?.lastActive, active > 0 { return "Active " + ago(active) }
        return nil
    }
}

// MARK: The community

/// The community's channels: one open, the rest a tap away in the strip under the title.
private struct ChannelChat: View {
    @Environment(Router.self) private var router
    @State private var current: String
    @State private var now = Date()

    init(first: String) { _current = State(initialValue: first) }

    var body: some View {
        let social = Social.shared
        let member = social.member
        let channel = social.channels.first { $0.id == current }
        let typedAt = (social.channelTyping[current] ?? []).map(\.at).max()
        let typists = (social.channelTyping[current] ?? []).filter { now.timeIntervalSince($0.at) < Social.typingSeconds }.map(\.name)
        ChatScreen(
            setup: setup(channel, typists),
            strip: {
                ChannelStrip(channels: social.channels, current: current, unread: member ? social.unread : [:]) { current = $0 }
                if member { JamsBar() }
            },
            actions: {
                if member {
                    Button { router.open(.members) } label: { Image(systemName: "person.2") }.accessibilityLabel("Members")
                }
                Button { router.open(.community) } label: { Image(systemName: "info.circle") }.accessibilityLabel("Community info")
            })
            .id(current)
            .task { if !social.communityLoaded { try? await social.refreshCommunity() } }
            .task(id: typedAt) {
                now = Date()
                while let typedAt, Date().timeIntervalSince(typedAt) < Social.typingSeconds {
                    try? await Task.sleep(for: .seconds(1))
                    now = Date()
                }
            }
    }

    private func setup(_ channel: Channel?, _ typists: [String]) -> ChatSetup {
        let social = Social.shared
        let member = social.member
        let outside = social.communityLoaded && !member
        let typingText = Self.typingText(typists)
        let id = current
        var setup = ChatSetup(conv: "ch:" + id, title: "#" + (channel?.name ?? id))
        setup.subtitle = typingText ?? channel?.topic.nilIfBlank
        setup.subtitleAccent = typingText != nil
        setup.channel = true
        setup.readOnly = channel?.readOnly == true || outside
        if outside {
            setup.readOnlyText = "Join"
            setup.onReadOnlyTap = { Task { try? await social.joinCommunity() } }
        }
        if id == "bug-reports" { setup.hint = "Your app version and phone are added to bug reports for you." }
        if member, channel?.readOnly != true { setup.onTyping = { social.typingIn(id) } }
        setup.typingNames = typists
        setup.pinned = member ? social.pins[id] ?? [] : []
        return setup
    }

    static func typingText(_ names: [String]) -> String? {
        switch names.count {
        case 0: return nil
        case 1: return "\(names[0]) is typing…"
        case 2: return "\(names[0]) and \(names[1]) are typing…"
        default: return "Several people are typing…"
        }
    }
}

/// How a channel shows in a list: its glyph and colour.
func channelLook(_ channel: Channel) -> (icon: String, color: Color) {
    switch channel.id {
    case "announcements": return ("megaphone.fill", Color(hex: 0xFF9F0A))
    case "help": return ("questionmark.circle.fill", Color(hex: 0x0A84FF))
    case "bug-reports": return ("ladybug.fill", Theme.danger)
    case "feature-requests": return ("lightbulb.fill", Color(hex: 0xFF9F0A))
    case "music": return ("music.note", Color(hex: 0xBF5AF2))
    default: return (channel.readOnly ? "megaphone.fill" : "number", onlineGreen)
    }
}

/// Every channel as a pill; the open one filled, ones with news marked with a dot.
private struct ChannelStrip: View {
    let channels: [Channel]
    let current: String
    let unread: [String: Int]
    let onPick: (String) -> Void

    var body: some View {
        if !channels.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(channels) { channel in
                            pill(channel).id(channel.id)
                        }
                    }
                    .padding(.horizontal, 12)
                }
                .onAppear { proxy.scrollTo(current, anchor: .center) }
                .onChange(of: channels.count) { _, _ in proxy.scrollTo(current, anchor: .center) }
            }
            .padding(.bottom, 8)
        }
    }

    private func pill(_ channel: Channel) -> some View {
        let selected = channel.id == current
        let look = channelLook(channel)
        let news = !selected && (unread["ch:" + channel.id] ?? 0) > 0
        return Button { onPick(channel.id) } label: {
            HStack(spacing: 6) {
                Image(systemName: look.icon).font(.system(size: 12, weight: .bold)).foregroundStyle(selected ? .white : look.color)
                Text(channel.name).font(Theme.font(14, .semibold)).foregroundStyle(selected ? .white : Theme.fg0).lineLimit(1)
                if news { Circle().fill(Theme.accent).frame(width: 7, height: 7) }
            }
            .padding(.leading, 11).padding(.trailing, 13).padding(.vertical, 7)
            .background(selected ? Theme.accent : Theme.bg1, in: Capsule())
        }
        .buttonStyle(PressDip(scale: 0.95))
    }
}

// MARK: The chat itself

/// One line of the chat list.
private enum ChatRow: Identifiable {
    case older
    case empty
    case day(String, Int64)
    case message(ChatMessage, grouped: Bool)
    case typing([String])

    var id: String {
        switch self {
        case .older: return "older"
        case .empty: return "empty"
        case .day(let id, _): return "day-" + id
        case .message(let m, _): return m.id
        case .typing: return "typing"
        }
    }
}

private struct ChatScreen<Strip: View, Actions: View>: View {
    let setup: ChatSetup
    @ViewBuilder var strip: Strip
    @ViewBuilder var actions: Actions

    @Environment(Router.self) private var router
    @State private var replying: ChatMessage.Quote?
    @State private var focusAsked = 0
    @State private var more = false
    /// How many of the newest messages are on screen; "Show older messages" brings more.
    @State private var shown = 60
    @State private var notice = false
    @State private var reporting: ChatMessage?
    @State private var flash: String?
    @State private var showPins = false
    @State private var atFoot = true
    @State private var unseen = 0
    @State private var seenNewest: String?
    @State private var viewing: Pic?

    var body: some View {
        let social = Social.shared
        let me = social.me
        let blocked = Set(social.blocked.map(\.id))
        let all = (social.messages[setup.conv] ?? []).filter { !blocked.contains($0.from.id) }
        let window = all.suffix(shown)
        let rows = chatRows(window, older: all.count > shown || more, typing: setup.typingNames)
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { row in
                        rowView(row, me: me, all: all, proxy: proxy)
                    }
                    Color.clear.frame(height: 1).id("foot")
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
            }
            .defaultScrollAnchor(.bottom)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geo in
                // What's on screen reaches the foot (the part under the message box counts)
                geo.contentSize.height - geo.visibleRect.maxY < 80
            } action: { _, foot in
                atFoot = foot
                if foot { unseen = 0 }
            }
            .barInset(edge: .top) {
                VStack(spacing: 0) {
                    strip
                    if !setup.pinned.isEmpty { PinnedBar(pins: setup.pinned) { showPins = true } }
                }
            }
            .barInset(edge: .bottom) {
                Composer(setup: setup, replying: $replying, focusAsked: focusAsked)
                    .overlay(alignment: .topTrailing) {
                        // Down to the newest, with how many came in while reading further up
                        if !atFoot && !window.isEmpty {
                            JumpDown(unseen: unseen) {
                                unseen = 0
                                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("foot", anchor: .bottom) }
                            }
                            .padding(.trailing, 14)
                            .offset(y: -62)
                            .transition(.scale(scale: 0.7).combined(with: .opacity))
                        }
                    }
                    .animation(.snappy(duration: 0.2), value: atFoot)
            }
            // Like the other chat apps: someone reading further up stays where they are and the arrow
            // counts what's new; someone at the foot follows along; your own message always takes you down
            .onChange(of: all.last?.id) { _, newest in
                let before = seenNewest
                seenNewest = newest
                guard let before, let last = all.last else { return }
                if last.from.id == me || atFoot {
                    withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("foot", anchor: .bottom) }
                } else if let i = all.lastIndex(where: { $0.id == before }) {
                    unseen += all.count - 1 - i
                }
            }
            // Opens on the newest message. Rows are measured as they come on screen, so it goes down once
            // more after they've settled.
            .task(id: all.isEmpty) {
                guard !all.isEmpty else { return }
                proxy.scrollTo("foot", anchor: .bottom)
                try? await Task.sleep(for: .milliseconds(250))
                proxy.scrollTo("foot", anchor: .bottom)
            }
            .onChange(of: setup.typingNames.isEmpty) { _, nobody in
                if !nobody && atFoot { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("foot", anchor: .bottom) } }
            }
            .sheet(isPresented: $showPins) {
                PinsSheet(pins: setup.pinned) { pin in
                    showPins = false
                    jump(to: pin.id, all: all, proxy: proxy)
                }
            }
        }
        .background(Theme.bg0)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) { header }
            ToolbarItemGroup(placement: .topBarTrailing) { actions }
        }
        .onChange(of: all.count) { _, _ in social.markRead(setup.conv) }
        .task {
            if !social.chatNoticeSeen { notice = true }
            more = await social.loadLatest(setup.conv)
            social.markRead(setup.conv)
        }
        .task(id: flash) {
            guard flash != nil else { return }
            try? await Task.sleep(for: .milliseconds(1_400))
            if !Task.isCancelled { flash = nil }
        }
        .alert("About chats", isPresented: $notice) {
            Button("Got it") { social.chatNoticeSeen = true }
        } message: {
            Text("Chats are kept on hidara for 30 days so your phone and PC stay in step, then they're cleared from the server.\n\nThis phone keeps its own copy for as long as you like. You can back up your chats to a file any time in Friends settings.\n\nLinks can't be sent, except by people whose role allows them. Share songs with the song button instead.")
        }
        .sheet(item: $reporting) { message in ReportSheet(person: message.from, messageId: message.id) }
        .fullScreenCover(item: $viewing) { PhotoViewer(pic: $0) }
    }

    /// Who this is with, and what they're up to.
    private var header: some View {
        HStack(spacing: 9) {
            if let person = setup.avatar { Avatar(person: person, size: 32, online: setup.online) }
            VStack(alignment: setup.avatar == nil ? .center : .leading, spacing: 0) {
                Text(setup.title).font(Theme.font(16, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                if let subtitle = setup.subtitle {
                    Text(subtitle).font(Theme.font(12))
                        .foregroundStyle(setup.subtitleAccent ? Theme.accent : setup.online ? onlineGreen : Theme.fg2).lineLimit(1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let person = setup.avatar { router.open(.person(person.id)) } }
    }

    @ViewBuilder
    private func rowView(_ row: ChatRow, me: String?, all: [ChatMessage], proxy: ScrollViewProxy) -> some View {
        switch row {
        case .older:
            Button("Show older messages") { showOlder(all: all, proxy: proxy) }
                .font(Theme.font(14, .semibold)).foregroundStyle(Theme.accent).frame(maxWidth: .infinity).padding(12)
        case .empty:
            Text(setup.channel ? "Nothing here yet. Start the conversation." : "Say hi. Messages and song cards show up here.")
                .font(Theme.body).foregroundStyle(Theme.fg2).multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(32)
        case .day(_, let at):
            DayLabel(at: at)
        case .typing(let names):
            TypingBubble(names: names)
        case .message(let m, let grouped):
            let mine = m.from.id == me
            MessageRow(
                message: m, mine: mine, showName: setup.channel && !grouped && !mine, grouped: grouped, me: me,
                myHandle: Cloud.shared.profile?.handle, flashing: flash == m.id,
                canReply: !setup.readOnly && m.isSent, canReact: m.isSent,
                onReply: {
                    replying = ChatMessage.Quote.of(m)
                    focusAsked += 1
                },
                onQuote: { id in jump(to: id, all: all, proxy: proxy) },
                onReport: { reporting = m },
                onPhoto: { viewing = $0 })
        }
    }

    /// Goes to a message and lights it for a moment, when it's still on this phone.
    private func jump(to id: String, all: [ChatMessage], proxy: ScrollViewProxy) {
        guard let at = all.firstIndex(where: { $0.id == id }) else { return }
        let needed = all.count - at
        let wait = needed > shown
        if wait { shown = needed + 10 }
        Task {
            if wait { try? await Task.sleep(for: .milliseconds(120)) }
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(id, anchor: .center) }
            flash = id
        }
    }

    /// More of the chat: first what this phone has, then the server's page before that.
    private func showOlder(all: [ChatMessage], proxy: ScrollViewProxy) {
        let first = all.suffix(shown).first?.id
        Task {
            if all.count <= shown { more = await Social.shared.loadOlder(setup.conv) }
            shown += 80
            // The message that was at the top stays where the eye was
            if let first {
                try? await Task.sleep(for: .milliseconds(60))
                proxy.scrollTo(first, anchor: .top)
            }
        }
    }
}

/// The chat as lines: a label where a day begins, messages (one after another from the same
/// person within five minutes count as a group), and who's typing at the foot.
private func chatRows(_ list: ArraySlice<ChatMessage>, older: Bool, typing: [String]) -> [ChatRow] {
    var out: [ChatRow] = []
    if list.isEmpty { out.append(.empty) } else if older { out.append(.older) }
    let calendar = Calendar.current
    var previous: ChatMessage?
    for m in list {
        let day = Date(timeIntervalSince1970: Double(m.at) / 1000)
        var sameDay = false
        if let previous { sameDay = calendar.isDate(Date(timeIntervalSince1970: Double(previous.at) / 1000), inSameDayAs: day) }
        if !sameDay { out.append(.day(m.id, m.at)) }
        let grouped = sameDay && previous?.from.id == m.from.id && m.at - (previous?.at ?? 0) < 5 * 60_000
        out.append(.message(m, grouped: grouped))
        previous = m
    }
    if !typing.isEmpty { out.append(.typing(typing)) }
    return out
}

extension View {
    /// A bar over the edge of a scrolling page: content runs under it, and on iOS 26 it joins the edge's soft blur.
    @ViewBuilder
    func barInset<Bar: View>(edge: VerticalEdge, @ViewBuilder _ bar: () -> Bar) -> some View {
        if #available(iOS 26.0, *) {
            safeAreaBar(edge: edge, spacing: 0) { bar() }
        } else {
            safeAreaInset(edge: edge, spacing: 0) { bar().background(Theme.bg0.opacity(0.94)) }
        }
    }
}

// MARK: One message

private struct MessageRow: View {
    let message: ChatMessage
    let mine: Bool
    let showName: Bool
    let grouped: Bool
    let me: String?
    let myHandle: String?
    let flashing: Bool
    let canReply: Bool
    let canReact: Bool
    let onReply: () -> Void
    let onQuote: (String) -> Void
    let onReport: () -> Void
    let onPhoto: (Pic) -> Void

    @Environment(Router.self) private var router
    @State private var pull: CGFloat = 0
    @State private var armed = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if mine {
                Spacer(minLength: 36)
            } else if grouped {
                Color.clear.frame(width: 30, height: 1)
            } else {
                Avatar(person: message.from, size: 30)
                    .onTapGesture { if !message.from.isHidara { router.open(.person(message.from.id)) } }
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 0) {
                if showName {
                    HStack(spacing: 6) {
                        Text(message.from.name).font(Theme.font(12, .semibold)).foregroundStyle(Theme.fg1).lineLimit(1)
                        if let badge = message.from.badge { BadgeMark(badge: badge) }
                        RoleMarks(roles: message.from.roleList)
                        if message.from.isOld { OgMark() }
                    }
                    .padding(.leading, 4).padding(.bottom, 3)
                }
                bubble
                reactionChips
                if let line = timeLine {
                    Text(line).font(Theme.font(11)).foregroundStyle(message.failed != nil ? Theme.danger : Theme.fg3)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                }
            }
            .frame(maxWidth: 290, alignment: mine ? .trailing : .leading)
            if !mine { Spacer(minLength: 0) }
        }
        .offset(x: pull)
        .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
        .padding(.top, grouped ? 2 : 8)
        .background(alignment: .leading) { replyArrow }
        .background(Theme.accent.opacity(flashing ? 0.18 : 0), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .animation(.easeOut(duration: 0.4), value: flashing)
        .contentShape(Rectangle())
        .gesture(ReplySwipe(enabled: canReply, onChange: follow, onEnd: letGo))
    }

    /// The reply arrow shows as the message is pulled.
    @ViewBuilder
    private var replyArrow: some View {
        if pull > 4 {
            let k = min(pull / swipeReply, 1)
            Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 13, weight: .semibold))
                .foregroundStyle(armed ? Theme.accent : Theme.fg1)
                .frame(width: 28, height: 28).background(Theme.bg2, in: Circle())
                .scaleEffect(0.6 + 0.4 * k).opacity(k).padding(.leading, 4)
        }
    }

    /// Pull a message to the right to reply, like the other chat apps: it follows the finger and a reply arrow shows.
    private func follow(_ across: CGFloat) {
        let far = max(0, across)
        pull = min(far > swipeReply ? swipeReply + (far - swipeReply) * 0.35 : far, swipeReply * 1.5)
        let ready = pull >= swipeReply
        if ready && !armed { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
        armed = ready
    }

    private func letGo(_ done: Bool) {
        if done && armed { onReply() }
        armed = false
        if pull != 0 { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { pull = 0 } }
    }

    private var bubbleColor: Color {
        if mine { return Theme.accent }
        // Mentions this person (or everyone): a warmer bubble
        if let me, message.mentionIds.contains(me) || message.mentionAll { return Color(hex: 0x4E3127) }
        return Theme.bg1
    }

    private var bubble: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let quote = message.reply { QuoteBlock(quote: quote, inMine: mine, me: me) { onQuote(quote.id) } }
            if let song = message.song { songCard(song) }
            if let jam = message.jam { JamCardView(card: jam, mine: mine) }
            if !knownKinds.contains(message.kind) { NeedsNewerVersion(mine: mine) }
            if let key = message.voiceKey { VoiceBubble(id: message.id, key: key, ms: message.voiceMs, mine: mine) }
            if !message.images.isEmpty || message.link != nil {
                AttachView(images: message.images, link: message.link, mine: mine, onPhoto: onPhoto)
            }
            if !message.body.isEmpty {
                Text(mentionText(message.body, mine: mine, myHandle: myHandle, links: message.from.isHidara || Roles.can(message.from.badge, message.from.roleList, "links")))
                    .font(Theme.font(16)).foregroundStyle(mine ? .white : Theme.fg0).tint(mine ? .white : Theme.accent)
            }
            if let line = metaLine {
                Text(line).font(Theme.font(11)).foregroundStyle(mine ? .white.opacity(0.75) : Theme.fg2)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(bubbleColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
        .opacity(message.pending ? 0.7 : 1)
        .onTapGesture {
            if message.failed != nil { Social.shared.retry(message) } else if let song = message.song { Player.shared.play([song]) }
        }
        .contextMenu { menu }
    }

    /// App, version, system and phone, under a bug report.
    private var metaLine: String? {
        guard let meta = message.meta else { return nil }
        return ["app", "version", "os", "device"].compactMap { meta[$0]?.nilIfBlank }.joined(separator: ", ").nilIfBlank
    }

    private func songCard(_ song: Song) -> some View {
        HStack(spacing: 10) {
            Artwork(url: song.thumbnail, cornerRadius: 8).frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 1) {
                Text(song.title).font(Theme.font(14, .semibold)).foregroundStyle(mine ? .white : Theme.fg0).lineLimit(1)
                Text(song.artistLine).font(Theme.font(12)).foregroundStyle(mine ? .white.opacity(0.8) : Theme.fg2).lineLimit(1)
            }
            .frame(maxWidth: 180, alignment: .leading)
            Image(systemName: "play.fill").font(.system(size: 15)).foregroundStyle(mine ? .white : Theme.accent)
        }
    }

    @ViewBuilder
    private var menu: some View {
        if canReact {
            ControlGroup {
                ForEach(chatReactions, id: \.self) { emoji in
                    Button(emoji) { Social.shared.react(message, emoji: emoji) }
                }
            }
            .controlGroupStyle(.palette)
        }
        if canReply {
            Button(action: onReply) { Label("Reply", systemImage: "arrowshape.turn.up.left") }
        }
        if !message.body.isEmpty {
            Button {
                UIPasteboard.general.string = message.body
                Social.shared.say("Copied.")
            } label: { Label("Copy text", systemImage: "doc.on.doc") }
        }
        if mine && message.isSent {
            Button(role: .destructive) { Social.shared.unsend(message) } label: { Label("Unsend", systemImage: "arrow.uturn.backward") }
        }
        if message.failed != nil {
            Button(role: .destructive) { Social.shared.discard(message) } label: { Label("Delete", systemImage: "trash") }
        }
        if !mine && !message.from.isHidara {
            Button(role: .destructive, action: onReport) { Label("Report", systemImage: "flag") }
        }
        // Someone with a role, on a community message from someone who ranks lower
        if let me = Cloud.shared.profile, message.conv.hasPrefix("ch:"), !mine, !message.from.isHidara, message.isSent,
           Roles.outranks(me.badge, me.roles, message.from.badge, message.from.roleList) {
            Section("Your role") {
                if Roles.can(me.badge, me.roles, "delete") {
                    Button(role: .destructive) { act("delete", 0, "Deleted for everyone.") } label: { Label("Delete for everyone", systemImage: "trash") }
                }
                let limit = Roles.can(me.badge, me.roles, "mute") ? Roles.muteLimit(me.badge, me.roles) : 0
                ForEach([(1, "Mute for an hour"), (24, "Mute for a day"), (168, "Mute for a week")].filter { $0.0 <= limit }, id: \.0) { hours, label in
                    Button { act("mute", hours, "\(message.from.name) can't post for a while.") } label: { Label(label, systemImage: "speaker.slash") }
                }
                if Roles.can(me.badge, me.roles, "ban") {
                    Button(role: .destructive) { act("ban", 0, "\(message.from.name) is banned from the community.") } label: {
                        Label("Ban from the community", systemImage: "nosign")
                    }
                }
            }
        }
    }

    private func act(_ action: String, _ hours: Int, _ done: String) {
        let m = message
        Task {
            do {
                try await Social.shared.moderate(m, action: action, hours: hours)
                Social.shared.say(done)
            } catch {
                Social.shared.say((error as? CloudError)?.message ?? error.localizedDescription)
            }
        }
    }

    /// Under a bubble: each reaction with how many chose it; tap one to add or take back your own.
    @ViewBuilder
    private var reactionChips: some View {
        if !message.reactions.isEmpty {
            let counts = reactionCounts(message.reactions)
            let chosen = me.flatMap { message.reactions[$0] }
            HStack(spacing: 4) {
                ForEach(counts, id: \.emoji) { entry in
                    Button {
                        if canReact { Social.shared.react(message, emoji: entry.emoji) }
                    } label: {
                        HStack(spacing: 3) {
                            Text(entry.emoji).font(.system(size: 14))
                            if entry.count > 1 { Text("\(entry.count)").font(Theme.font(11, .semibold)).foregroundStyle(Theme.fg1) }
                        }
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(Theme.bg2, in: Capsule())
                        .overlay { if entry.emoji == chosen { Capsule().stroke(Theme.accent, lineWidth: 1) } }
                    }
                    .buttonStyle(PressDip(scale: 0.9))
                }
            }
            .padding(.top, 3).padding(mine ? .trailing : .leading, 6)
        }
    }

    /// When it was sent, and how long the server keeps it.
    private var timeLine: String? {
        if message.pending { return "Sending…" }
        if let failed = message.failed { return failed }
        let age = nowMs() - message.at
        let time = Date(timeIntervalSince1970: Double(message.at) / 1000).formatted(date: .omitted, time: .shortened)
        if age >= keepDays * dayMs { return time + " · Kept on this phone only" }
        if age >= (keepDays - 7) * dayMs {
            let left = Int(keepDays - age / dayMs)
            return time + " · " + (left <= 0 ? "Leaves the server today" : left == 1 ? "Leaves the server in 1 day" : "Leaves the server in \(left) days")
        }
        return grouped ? nil : time
    }
}

/// How many chose each reaction, the most chosen first.
private func reactionCounts(_ reactions: [String: String]) -> [(emoji: String, count: Int)] {
    var counts: [String: Int] = [:]
    for emoji in reactions.values { counts[emoji, default: 0] += 1 }
    return counts.map { (emoji: $0.key, count: $0.value) }.sorted { $0.count == $1.count ? $0.emoji < $1.emoji : $0.count > $1.count }
}

private let mentionWord = try? NSRegularExpression(pattern: #"(^|[^\w@.])(@[a-z0-9][a-z0-9._]{1,18}[a-z0-9])(?!\w)"#)
private let linkWord = try? NSRegularExpression(pattern: #"https?://[^\s<>"']+[^\s<>"'.,!?)]"#)

/// A message's words with each @mention stood out; one naming this person stands out most.
/// Posts from hidara (the only ones that may hold them) get their web links too.
private func mentionText(_ body: String, mine: Bool, myHandle: String?, links: Bool) -> AttributedString {
    let text = body as NSString
    let whole = NSRange(location: 0, length: text.length)
    var marks: [(range: NSRange, link: Bool)] = []
    mentionWord?.enumerateMatches(in: body, range: whole) { match, _, _ in
        if let match { marks.append((match.range(at: 2), false)) }
    }
    if links {
        linkWord?.enumerateMatches(in: body, range: whole) { match, _, _ in
            if let match { marks.append((match.range, true)) }
        }
    }
    if marks.isEmpty { return AttributedString(body) }
    marks.sort { $0.range.location < $1.range.location }
    let accent: Color = mine ? .white : Theme.accent
    var out = AttributedString()
    var at = 0
    for mark in marks where mark.range.location >= at {
        out += AttributedString(text.substring(with: NSRange(location: at, length: mark.range.location - at)))
        let word = text.substring(with: mark.range)
        var piece = AttributedString(word)
        piece.foregroundColor = accent
        if mark.link {
            piece.link = URL(string: word)
            piece.underlineStyle = Text.LineStyle.single
        } else {
            let me = String(word.dropFirst()) == myHandle || word == "@everyone" || word == "@all"
            piece.font = Theme.font(16, me ? .bold : .semibold)
            if me && !mine { piece.backgroundColor = Theme.accent.opacity(0.16) }
        }
        out += piece
        at = mark.range.location + mark.range.length
    }
    out += AttributedString(text.substring(from: at))
    return out
}

/// The message a reply answers, inside the reply's bubble; tap to jump to it.
private struct QuoteBlock: View {
    let quote: ChatMessage.Quote
    let inMine: Bool
    let me: String?
    let onTap: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(inMine ? Color.white : Theme.accent).frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(quote.fromId == me ? "You" : quote.fromName).font(Theme.font(12, .semibold))
                    .foregroundStyle(inMine ? .white : Theme.accent).lineLimit(1)
                Text(quote.body.trimmed.isEmpty ? "…" : quote.body).font(Theme.font(13))
                    .foregroundStyle(inMine ? .white.opacity(0.85) : Theme.fg1).lineLimit(2)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
        }
        .frame(minWidth: 120, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(inMine ? Color.black.opacity(0.18) : Theme.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture(perform: onTap)
    }
}

/// A post's photos (a grid, tap one to see it whole) and its link card.
private struct AttachView: View {
    let images: [Pic]
    let link: LinkCard?
    let mine: Bool
    let onPhoto: (Pic) -> Void
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if images.count == 1 {
                let pic = images[0]
                let ratio = pic.w > 0 && pic.h > 0 ? min(max(CGFloat(pic.w) / CGFloat(pic.h), 0.6), 1.9) : 1
                photo(pic, corner: 12).aspectRatio(ratio, contentMode: .fit)
            } else if images.count > 1 {
                ForEach(Array(stride(from: 0, to: images.count, by: 2)), id: \.self) { start in
                    HStack(spacing: 4) {
                        photo(images[start], corner: 10).aspectRatio(1, contentMode: .fit)
                        if start + 1 < images.count {
                            photo(images[start + 1], corner: 10).aspectRatio(1, contentMode: .fit)
                        } else {
                            Color.clear.aspectRatio(1, contentMode: .fit)
                        }
                    }
                }
            }
            if let link { card(link) }
        }
        .frame(width: 260)
    }

    private func photo(_ pic: Pic, corner: CGFloat) -> some View {
        Artwork(url: pic.url.absoluteString, cornerRadius: corner, placeholder: "photo")
            .contentShape(Rectangle())
            .onTapGesture { onPhoto(pic) }
            .accessibilityLabel("Photo")
    }

    private func card(_ link: LinkCard) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let image = link.image {
                Artwork(url: image.absoluteString, cornerRadius: 0, placeholder: "link").aspectRatio(1.91, contentMode: .fit)
            }
            VStack(alignment: .leading, spacing: 2) {
                if !link.site.isEmpty {
                    Text(link.site).font(Theme.font(11)).foregroundStyle(mine ? .white.opacity(0.8) : Theme.fg2).lineLimit(1)
                }
                Text(link.title.isEmpty ? link.url.absoluteString : link.title).font(Theme.font(14, .semibold))
                    .foregroundStyle(mine ? .white : Theme.fg0).lineLimit(2)
                if !link.desc.isEmpty {
                    Text(link.desc).font(Theme.font(12)).foregroundStyle(mine ? .white.opacity(0.85) : Theme.fg1).lineLimit(2)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(mine ? Color.black.opacity(0.18) : Theme.bg2)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture { openURL(link.url) }
    }
}

/// A photo from a post, whole, on black; tap to close.
private struct PhotoViewer: View {
    let pic: Pic
    @Environment(\.dismiss) private var dismiss
    @State private var image: UIImage?
    @State private var zoom: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image).resizable().scaledToFit().scaleEffect(min(max(zoom * pinch, 1), 5))
            } else {
                ProgressView().tint(.white)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { dismiss() }
        .gesture(
            MagnifyGesture()
                .updating($pinch) { value, scale, _ in scale = value.magnification }
                .onEnded { value in zoom = min(max(zoom * value.magnification, 1), 5) }
        )
        .overlay(alignment: .topTrailing) {
            GlassIcon(systemName: "xmark", size: 40) { dismiss() }.padding(16).accessibilityLabel("Close")
        }
        .task { image = await ImageCache.shared.image(for: pic.url) }
        .preferredColorScheme(.dark)
    }
}

/// In place of a message this version can't show (something added in a newer hidara): say so,
/// and offer to look for the update.
private struct NeedsNewerVersion: View {
    let mine: Bool
    @Environment(Router.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("This message needs a newer version of hidara.").font(Theme.font(15)).foregroundStyle(mine ? .white : Theme.fg1)
            Button("Check for updates") {
                Task { await Updates.shared.check() }
                router.open(.settings)
            }
            .font(Theme.font(14, .semibold)).foregroundStyle(mine ? .white : Theme.accent).buttonStyle(.plain)
        }
        .padding(.vertical, 2)
    }
}

/// Today, Yesterday, or the date, where a day of the chat begins.
private struct DayLabel: View {
    let at: Int64

    var body: some View {
        Text(text).font(Theme.font(11, .medium)).foregroundStyle(Theme.fg2)
            .padding(.horizontal, 10).padding(.vertical, 3).background(Theme.bg1, in: Capsule())
            .frame(maxWidth: .infinity).padding(.vertical, 10)
    }

    private var text: String {
        let date = Date(timeIntervalSince1970: Double(at) / 1000)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

/// "Maya is typing", as a bubble at the foot of a channel, its dots rising one after another.
private struct TypingBubble: View {
    let names: [String]

    var body: some View {
        HStack(spacing: 10) {
            TimelineView(.animation) { timeline in
                let phase = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.2) / 1.2 * 3
                HStack(spacing: 4) {
                    ForEach(0..<3, id: \.self) { i in
                        dot(lift: Self.lift(phase, i))
                    }
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            Text(ChannelChat.typingText(names) ?? "").font(Theme.label).foregroundStyle(Theme.fg2).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
    }

    private func dot(lift: Double) -> some View {
        Circle().fill(Theme.fg1).frame(width: 7, height: 7).offset(y: -lift * 5).opacity(0.45 + 0.55 * lift)
    }

    private static func lift(_ phase: Double, _ i: Int) -> Double {
        let t = (phase - Double(i) * 0.35 + 3).truncatingRemainder(dividingBy: 3)
        return t < 1 ? sin(t * .pi) : 0
    }
}

/// The round "down to the newest" button over a chat, with a count of what came in meanwhile.
private struct JumpDown: View {
    let unseen: Int
    let action: () -> Void

    var body: some View {
        GlassIcon(systemName: "chevron.down", size: 42, action: action)
            .overlay(alignment: .topTrailing) {
                if unseen > 0 {
                    Text(unseen > 99 ? "99+" : "\(unseen)").font(Theme.font(11, .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Theme.accent, in: Capsule()).offset(x: 4, y: -6)
                }
            }
            .accessibilityLabel("Go to the newest message")
    }
}

// MARK: Pinned messages

/// What a pinned message says, on one line.
private func pinPreview(_ m: ChatMessage) -> String {
    if !m.body.trimmed.isEmpty { return m.body }
    if let song = m.song { return "♫ " + song.title }
    if m.jam != nil { return "Invited to a Jam" }
    return m.voiceKey != nil ? "Voice message" : "Photo"
}

/// The channel's pinned message under its title: one line, and a tap opens them all.
private struct PinnedBar: View {
    let pins: [ChatMessage]
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                Image(systemName: "pin.fill").font(.system(size: 14)).foregroundStyle(Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(pins.count > 1 ? "Pinned · \(pins.count) messages" : "Pinned").font(Theme.font(11, .semibold)).foregroundStyle(Theme.accent)
                    if let first = pins.first { Text(pinPreview(first)).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1) }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.fg2)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(PressDip(scale: 0.98))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

/// Every pinned message of the channel, in full.
private struct PinsSheet: View {
    let pins: [ChatMessage]
    let onPick: (ChatMessage) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Pinned messages").font(Theme.title).foregroundStyle(Theme.fg0)
                    .padding(.horizontal, Theme.gutter).padding(.top, 22).padding(.bottom, 6)
                ForEach(pins) { pin in
                    HStack(alignment: .top, spacing: 12) {
                        Avatar(person: pin.from, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(pin.from.name).font(Theme.font(14, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                                if let badge = pin.from.badge { BadgeMark(badge: badge) }
                                RoleMarks(roles: pin.from.roleList)
                                if pin.from.isOld { OgMark() }
                                Text(ago(pin.at)).font(Theme.font(11)).foregroundStyle(Theme.fg2).lineLimit(1)
                            }
                            Text(pinPreview(pin)).font(Theme.body).foregroundStyle(Theme.fg1)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Theme.gutter).padding(.vertical, 10)
                    .contentShape(Rectangle())
                    .onTapGesture { onPick(pin) }
                }
            }
            .padding(.bottom, 28)
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.bg1)
        .preferredColorScheme(.dark)
    }
}

// MARK: Writing

/// The box at the foot of a chat. What's being written is held here, apart from the chat, so
/// typing redraws the box and nothing else.
private struct Composer: View {
    let setup: ChatSetup
    @Binding var replying: ChatMessage.Quote?
    /// Counts up when the chat wants the keyboard (answering a message opens it).
    let focusAsked: Int

    @State private var draft = ""
    @State private var refused: String?
    @State private var people: [Person] = []
    @State private var everyone = false
    @State private var lastTyping: Int64 = 0
    @State private var recorder = VoiceRecorder()
    @FocusState private var focused: Bool

    private var canSend: Bool { !draft.trimmed.isEmpty }

    var body: some View {
        let social = Social.shared
        VStack(alignment: .leading, spacing: 0) {
            if let refused {
                Text(refused).font(Theme.label).foregroundStyle(Theme.danger).padding(.horizontal, Theme.gutter).padding(.vertical, 4)
            }
            if let hint = setup.hint, !setup.readOnly {
                Text(hint).font(Theme.font(11)).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter).padding(.vertical, 4)
            }
            if setup.channel && !setup.readOnly && (!people.isEmpty || everyone) { suggestions }
            if let quote = replying, !setup.readOnly {
                ReplyBar(quote: quote, mine: quote.fromId == social.me) { replying = nil }
            }
            if setup.readOnly {
                readOnlyBar
            } else if recorder.recording {
                RecordingBar(elapsedMs: recorder.elapsedMs, onCancel: { recorder.cancel() }, onSend: { sendRecording() })
                    .padding(.horizontal, 10).padding(.vertical, 6)
            } else {
                box
            }
        }
        .onAppear { recorder.onLimit = { sendRecording() } }
        .onDisappear { recorder.cancel() }
        .onChange(of: focusAsked) { _, _ in focused = true }
        .onChange(of: social.rejected) { _, rejected in
            // Refused for what it says or when: it comes back into the box, with the reason
            guard let rejected, rejected.conv == setup.conv else { return }
            if draft.trimmed.isEmpty { draft = rejected.body }
            refused = rejected.reason
        }
        .task(id: refused) {
            guard refused != nil else { return }
            try? await Task.sleep(for: .seconds(6))
            if !Task.isCancelled { refused = nil }
        }
        .task(id: draft) { await findMentions() }
    }

    @State private var picture: PhotosPickerItem?

    /// A picture, for people whose role allows them: sent with whatever is in the box as its words.
    private func sendPicture(_ item: PhotosPickerItem) {
        picture = nil
        let words = draft
        draft = ""
        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    throw CloudError(message: "That picture couldn't be read.", status: 0)
                }
                // A JPEG of a sensible size: photos straight off the camera are far bigger than a chat needs
                let longest = max(image.size.width, image.size.height)
                let scale = min(1, 2048 / max(longest, 1))
                let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                let small = UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
                guard let jpeg = small.jpegData(compressionQuality: 0.85) else { throw CloudError(message: "That picture couldn't be read.", status: 0) }
                try await Social.shared.sendPicture(setup.conv, data: jpeg, type: "image/jpeg", w: Int(size.width), h: Int(size.height), body: words)
            } catch {
                draft = words
                Social.shared.say((error as? CloudError)?.message ?? error.localizedDescription)
            }
        }
    }

    private var box: some View {
        GlassGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 6) {
                if jamToShare { jamButton }
                if let me = Cloud.shared.profile, Roles.can(me.badge, me.roles, "images") {
                    PhotosPicker(selection: $picture, matching: .images) {
                        Image(systemName: "photo").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg1)
                            .frame(width: 42, height: 42).contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .glass(Circle(), interactive: true)
                    .accessibilityLabel("Send a picture")
                    .onChange(of: picture) { _, item in if let item { sendPicture(item) } }
                }
                Button(action: shareSong) {
                    Image(systemName: "music.note").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.fg1)
                        .frame(width: 42, height: 42).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .glass(Circle(), interactive: true)
                .accessibilityLabel("Share what's playing")
                TextField(setup.channel ? "Message \(setup.title)" : "Message", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .font(Theme.font(16))
                    .focused($focused)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .frame(minHeight: 42)
                    .glass(RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .onChange(of: draft) { _, text in typed(text) }
                // The mic while the box is empty, send once there's something to say
                Button {
                    if canSend { send() } else { startRecording() }
                } label: {
                    Image(systemName: canSend ? "arrow.up" : "mic.fill").font(.system(size: 17, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 42, height: 42).background(Theme.accent, in: Circle())
                }
                .buttonStyle(PressDip())
                .accessibilityLabel(canSend ? "Send" : "Record a voice message")
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    /// In a Jam: an invitation to it may go into this chat (an open Jam into a channel, any into a friend's).
    private var jamToShare: Bool {
        guard let jam = Social.shared.jams.state else { return false }
        return (!setup.channel || jam.access == "open") && (jam.access != "invite" || jam.mine)
    }

    private var jamButton: some View {
        Button {
            Task {
                do {
                    try await Social.shared.shareJam(setup.conv)
                    Social.shared.say("Invitation sent.")
                } catch {
                    Social.shared.say(error.localizedDescription)
                }
            }
        } label: {
            Image(systemName: "headphones").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.accent)
                .frame(width: 42, height: 42).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glass(Circle(), interactive: true)
        .accessibilityLabel("Invite this chat to your Jam")
    }

    private var readOnlyBar: some View {
        Text(setup.readOnlyText).font(Theme.font(14, .semibold)).foregroundStyle(setup.onReadOnlyTap != nil ? Theme.accent : Theme.fg2)
            .frame(maxWidth: .infinity).padding(14)
            .glass(Capsule())
            .contentShape(Capsule())
            .onTapGesture { setup.onReadOnlyTap?() }
            .padding(.horizontal, 12).padding(.vertical, 8)
    }

    /// People to mention as the "@" is typed, over the box; "@everyone" first for those allowed it.
    private var suggestions: some View {
        VStack(alignment: .leading, spacing: 0) {
            if everyone {
                suggestion(title: "@everyone", detail: "Notify every member of the community", handle: "everyone") {
                    Text("@").font(Theme.font(17, .bold)).foregroundStyle(.white).frame(width: 32, height: 32).background(Theme.accent, in: Circle())
                }
            }
            ForEach(people.prefix(5)) { person in
                suggestion(title: person.name, detail: "@" + (person.handle ?? ""), handle: person.handle ?? "") {
                    Avatar(person: person, size: 32)
                }
            }
        }
        .padding(.vertical, 4)
        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 12).padding(.vertical, 4)
    }

    private func suggestion<Leading: View>(title: String, detail: String, handle: String, @ViewBuilder leading: () -> Leading) -> some View {
        HStack(spacing: 10) {
            leading()
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.font(14, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                Text(detail).font(Theme.label).foregroundStyle(Theme.fg2).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture {
            // The "@word" being typed is swapped for the whole mention
            draft = draft.regexReplace(#"@([a-z0-9._]{0,20})$"#, with: "@" + handle + " ", options: [.caseInsensitive])
            people = []
            everyone = false
        }
    }

    private func typed(_ text: String) {
        if text.count > 1000 { draft = String(text.prefix(1000)) }
        let t = nowMs()
        if let onTyping = setup.onTyping, !text.trimmed.isEmpty, t - lastTyping > 4_000 {
            lastTyping = t
            onTyping()
        }
    }

    /// "@" in a channel: members to mention (and "@everyone" for those allowed it).
    private func findMentions() async {
        guard setup.channel, !setup.readOnly,
              let query = draft.regexFirst(#"(^|\s)@([a-z0-9._]{0,20})$"#, group: 2, options: [.caseInsensitive])?.lowercased() else {
            if !people.isEmpty { people = [] }
            if everyone { everyone = false }
            return
        }
        everyone = Social.shared.canMentionEveryone && ("everyone".hasPrefix(query) || "all".hasPrefix(query))
        try? await Task.sleep(for: .milliseconds(150))
        if Task.isCancelled { return }
        let me = Social.shared.me
        let found = await Social.shared.members(query).0.filter { $0.id != me && $0.handle != nil }
        if !Task.isCancelled { people = found }
    }

    private func send() {
        let body = draft
        guard !body.trimmed.isEmpty else { return }
        let quote = replying
        draft = ""
        refused = nil
        replying = nil
        Social.shared.sendText(setup.conv, body: body, replyTo: quote)
    }

    /// What's playing, as a song card: one a minute, in any chat (the server holds everyone to it too).
    private func shareSong() {
        let social = Social.shared
        guard let song = Player.shared.current, !song.id.hasPrefix(LocalMusic.prefix) else {
            social.say("Play a song first to share it.")
            return
        }
        let wait = Int((SongGap.sentAt + SongGap.gapMs - nowMs()) / 1000)
        guard wait <= 0 else {
            social.say("You can share another song in \(wait) s.")
            return
        }
        SongGap.sentAt = nowMs()
        let quote = replying
        let body = draft
        draft = ""
        replying = nil
        social.sendText(setup.conv, body: body, song: song, replyTo: quote)
    }

    /// Voice messages: tap the mic, talk (up to a minute), send or delete.
    private func startRecording() {
        focused = false
        Task {
            if !(await recorder.start()) { Social.shared.say("hidara needs the microphone to record a voice message.") }
        }
    }

    private func sendRecording() {
        guard let (file, ms) = recorder.finish() else { return }
        let quote = replying
        replying = nil
        Task { await Social.shared.sendVoice(setup.conv, file: file, ms: ms, replyTo: quote) }
    }
}

/// Over the box while replying: who and what, and a way out.
private struct ReplyBar: View {
    let quote: ChatMessage.Quote
    let mine: Bool
    let onCancel: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(Theme.accent).frame(width: 3)
            Image(systemName: "arrowshape.turn.up.left.fill").font(.system(size: 13)).foregroundStyle(Theme.accent).padding(.leading, 10)
            VStack(alignment: .leading, spacing: 1) {
                Text(mine ? "Replying to yourself" : "Replying to \(quote.fromName)").font(Theme.font(12, .semibold))
                    .foregroundStyle(Theme.accent).lineLimit(1)
                Text(quote.body).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
            }
            .padding(.horizontal, 10).padding(.vertical, 8)
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg2)
                    .frame(width: 40, height: 40).contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Cancel reply")
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.bg1)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.leading, 12).padding(.trailing, 8).padding(.top, 6)
    }
}

/// Pulling a message to the right to reply, done by UIKit. It only begins when the finger is
/// clearly going right and didn't start at the screen's edge (that's the way back), so scrolling
/// the chat, taps on bubbles and holding one for its menu are never held up by it. A SwiftUI drag
/// on every row fought the list's own scrolling and sometimes swallowed touches.
private struct ReplySwipe: UIGestureRecognizerRepresentable {
    let enabled: Bool
    /// How far right the finger has gone
    let onChange: (CGFloat) -> Void
    /// Let go (true), or taken over by something else (false)
    let onEnd: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        switch recognizer.state {
        case .began, .changed: onChange(recognizer.translation(in: recognizer.view).x)
        case .ended: onEnd(true)
        case .cancelled, .failed: onEnd(false)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            let startX = pan.location(in: nil).x - pan.translation(in: nil).x
            return startX > 28 && velocity.x > 0 && velocity.x > abs(velocity.y) * 1.4
        }

        // The list may keep its own pan alongside (it moves no further sideways)
        func gestureRecognizer(_ recognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}
