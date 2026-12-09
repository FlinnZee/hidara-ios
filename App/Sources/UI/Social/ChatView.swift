import AVFoundation
import SwiftUI

/// A conversation: a friend's DMs or a community channel. Bubbles, replies, reactions, songs.
/// It stays where you are while reading further up; new messages show a down arrow instead of jumping.
struct ChatView: View {
    let conv: String
    let title: String
    @Environment(Router.self) private var router
    @State private var draft = ""
    @State private var replyTo: ChatMessage.Quote?
    @State private var bottomVisible = true
    @State private var more = true
    @State private var reportMessage: ChatMessage?
    @State private var mentionPeople: [Person] = []
    @FocusState private var typing: Bool

    private static let emoji = ["❤️", "🔥", "😂", "😮", "😢", "👍"]

    private var channel: Channel? {
        conv.hasPrefix("ch:") ? Social.shared.channels.first { $0.id == String(conv.dropFirst(3)) } : nil
    }

    var body: some View {
        let social = Social.shared
        let list = social.messages[conv] ?? []
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 6) {
                        if more && !list.isEmpty {
                            Button("Earlier messages") { Task { more = await social.loadOlder(conv) } }
                                .font(Theme.caption).foregroundStyle(Theme.accent).padding(.vertical, 8)
                        }
                        if let channel, !channel.topic.isEmpty {
                            Text(channel.topic).font(Theme.caption).foregroundStyle(Theme.fg2).multilineTextAlignment(.center).padding(12)
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, msg in
                            let showName = !conv.hasPrefix("dm:") && (i == 0 || list[i - 1].from.id != msg.from.id) && msg.from.id != social.me
                            bubble(msg, showName: showName).id(msg.id)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                            .onAppear { bottomVisible = true }
                            .onDisappear { bottomVisible = false }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                }
                .defaultScrollAnchor(.bottom)
                .scrollDismissesKeyboard(.interactively)
                .overlay(alignment: .bottomTrailing) {
                    if !bottomVisible {
                        GlassIcon(systemName: "arrow.down", size: 40) { proxy.scrollTo("bottom", anchor: .bottom) }.padding(12)
                    }
                }
                .onChange(of: list.last?.id) { _, _ in
                    // Only follow new messages when already at the bottom
                    if bottomVisible { proxy.scrollTo("bottom", anchor: .bottom) }
                    social.markRead(conv)
                }
            }
            if let t = social.typing[conv], Date().timeIntervalSince(t) < 6 {
                Text("typing…").font(Theme.caption).foregroundStyle(Theme.fg2).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16)
            }
            composer
        }
        .background(Theme.bg0)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await social.loadLatest(conv)
            social.markRead(conv)
        }
        .sheet(item: $reportMessage) { m in ReportSheet(target: m.from.id, messageId: m.id) }
        .task(id: draft) {
            // "@na" at the end of a community message: people whose @name starts that way
            guard conv.hasPrefix("ch:"), let typed = draft.regexFirst(#"@([\w.]{1,20})$"#) else { mentionPeople = []; return }
            try? await Task.sleep(for: .milliseconds(250))
            mentionPeople = Array(await Social.shared.members(typed).filter { $0.handle != nil }.prefix(6))
        }
        .alert("Not sent", isPresented: Binding(get: { social.lastError != nil }, set: { if !$0 { social.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(social.lastError ?? "") }
    }

    @ViewBuilder
    private func bubble(_ msg: ChatMessage, showName: Bool) -> some View {
        let mine = msg.from.id == Social.shared.me
        HStack(alignment: .bottom, spacing: 8) {
            if mine { Spacer(minLength: 48) }
            if !mine && !conv.hasPrefix("dm:") {
                Button { router.open(.person(msg.from.id)) } label: { Avatar(person: msg.from, size: 28) }.buttonStyle(.plain)
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 3) {
                if showName {
                    HStack(spacing: 4) {
                        Text(msg.from.name).font(Theme.font(12, .semibold)).foregroundStyle(Theme.fg2)
                        if let b = msg.from.badge { BadgeMark(badge: b) }
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    if let q = msg.reply {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(q.fromName).font(Theme.font(12, .semibold)).foregroundStyle(mine ? .black.opacity(0.7) : Theme.accent)
                            Text(q.body).font(Theme.font(13)).lineLimit(2).foregroundStyle(mine ? .black.opacity(0.6) : Theme.fg1)
                        }
                        .padding(.leading, 8)
                        .overlay(alignment: .leading) { Rectangle().fill(mine ? .black.opacity(0.4) : Theme.accent).frame(width: 2) }
                    }
                    if let song = msg.song {
                        Button { Player.shared.play([song]) } label: {
                            HStack(spacing: 10) {
                                Artwork(url: song.thumbnail, cornerRadius: 6).frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(song.title).font(Theme.font(14, .semibold)).lineLimit(1)
                                    Text(song.artistLine).font(Theme.font(12)).lineLimit(1).opacity(0.7)
                                }
                                Image(systemName: "play.fill").font(.system(size: 13))
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    ForEach(msg.images, id: \.self) { url in
                        Artwork(url: url.absoluteString, cornerRadius: 12, placeholder: "photo").frame(maxWidth: 240).aspectRatio(4 / 3, contentMode: .fit)
                    }
                    if let link = msg.link {
                        Link(destination: link.url) {
                            VStack(alignment: .leading, spacing: 4) {
                                if let image = link.image { Artwork(url: image.absoluteString, cornerRadius: 8).frame(height: 120) }
                                Text(link.title).font(Theme.font(14, .semibold)).lineLimit(2)
                                Text(link.url.host() ?? "").font(Theme.font(12)).opacity(0.7)
                            }
                        }
                    }
                    if msg.hasVoice, let key = msg.voiceKey {
                        VoiceNote(key: key, ms: msg.voiceMs)
                    }
                    if !msg.body.isEmpty { Text(msg.body).font(Theme.font(16)).textSelection(.enabled) }
                }
                .foregroundStyle(mine ? .black : Theme.fg0)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(mine ? Theme.accent : Theme.bg2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .opacity(msg.pending ? 0.6 : 1)
                .contextMenu { menu(msg, mine: mine) }
                if !msg.reactions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(msg.reactions.keys.sorted(), id: \.self) { e in
                            let n = msg.reactions[e]?.count ?? 0
                            Text(n > 1 ? "\(e) \(n)" : e).font(Theme.font(12)).padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Theme.bg1, in: Capsule())
                        }
                    }
                }
                if let failed = msg.failed {
                    HStack(spacing: 8) {
                        Text(failed).font(Theme.font(12)).foregroundStyle(Theme.danger)
                        Button("Retry") { Social.shared.retry(msg) }.font(Theme.font(12, .semibold))
                        Button("Discard") { Social.shared.discard(msg) }.font(Theme.font(12)).foregroundStyle(Theme.fg2)
                    }
                }
            }
            if !mine { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
    private func menu(_ msg: ChatMessage, mine: Bool) -> some View {
        ControlGroup {
            ForEach(Self.emoji, id: \.self) { e in Button(e) { Social.shared.react(msg, emoji: e) } }
        }
        Button { replyTo = ChatMessage.Quote(id: msg.id, fromId: msg.from.id, fromName: msg.from.name, body: msg.body.isEmpty ? (msg.song.map { "♫ " + $0.title } ?? "") : msg.body); typing = true } label: {
            Label("Reply", systemImage: "arrowshape.turn.up.left")
        }
        if !msg.body.isEmpty { Button { UIPasteboard.general.string = msg.body } label: { Label("Copy", systemImage: "doc.on.doc") } }
        if mine {
            Button(role: .destructive) { Social.shared.unsend(msg) } label: { Label("Unsend", systemImage: "trash") }
        } else if !msg.from.isHidara {
            Button(role: .destructive) { reportMessage = msg } label: { Label("Report", systemImage: "flag") }
        }
    }

    private var composer: some View {
        VStack(spacing: 6) {
            if let q = replyTo {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Replying to \(q.fromName)").font(Theme.font(12, .semibold)).foregroundStyle(Theme.accent)
                        Text(q.body).font(Theme.font(12)).foregroundStyle(Theme.fg2).lineLimit(1)
                    }
                    Spacer()
                    Button { replyTo = nil } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.fg2) }
                }
                .padding(.horizontal, 16)
            }
            if !mentionPeople.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(mentionPeople) { p in
                            Button {
                                if let range = draft.range(of: #"@[\w.]*$"#, options: .regularExpression), let h = p.handle {
                                    draft.replaceSubrange(range, with: "@" + h + " ")
                                }
                                mentionPeople = []
                            } label: {
                                HStack(spacing: 6) {
                                    Avatar(person: p, size: 24)
                                    Text("@" + (p.handle ?? p.name)).font(Theme.font(14, .medium))
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                            }
                            .buttonStyle(.plain)
                            .glass(Capsule(), interactive: true)
                        }
                    }
                    .padding(.horizontal, 12)
                }
            }
            if channel?.readOnly == true {
                Text("Only hidara posts here.").font(Theme.caption).foregroundStyle(Theme.fg2).padding(12)
            } else {
                GlassGroup(spacing: 8) {
                    HStack(alignment: .bottom, spacing: 8) {
                        if let song = Player.shared.current {
                            GlassIcon(systemName: "music.note", size: 40) {
                                Social.shared.sendText(conv, body: draft, song: song, replyTo: replyTo)
                                draft = ""
                                replyTo = nil
                            }
                            .accessibilityLabel("Share \(song.title)")
                        }
                        TextField(Social.hasLink(draft) ? "Links can't be sent" : "Message", text: $draft, axis: .vertical)
                            .lineLimit(1...5)
                            .focused($typing)
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .glass(RoundedRectangle(cornerRadius: 20, style: .continuous))
                            .onChange(of: draft) { _, _ in Social.shared.typingIn(conv) }
                        GlassIcon(systemName: "arrow.up", size: 40, tint: draft.trimmed.isEmpty ? nil : Theme.accent) {
                            Social.shared.sendText(conv, body: draft, replyTo: replyTo)
                            draft = ""
                            replyTo = nil
                        }
                        .disabled(draft.trimmed.isEmpty)
                    }
                }
                .padding(.horizontal, 12)
                if Social.hasLink(draft) {
                    Text("Links can't be sent on hidara. Share a song with the note button instead.").font(Theme.font(12)).foregroundStyle(Theme.danger)
                }
            }
        }
        .padding(.vertical, 8)
    }
}

struct CommunityView: View {
    @Environment(Router.self) private var router
    @State private var confirmLeave = false

    var body: some View {
        let social = Social.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if social.banned {
                    MessageView(title: "You can't join the community", message: "hidara took community access away from this account.")
                } else if !social.member {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("The hidara community").font(Theme.font(24, .heavy))
                        Text("Channels for talking music with everyone on hidara. Be kind; links aren't allowed, songs are.")
                            .font(Theme.body).foregroundStyle(Theme.fg1)
                        Button { Task { try? await social.joinCommunity() } } label: {
                            Text("Join").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                        }
                        .glassButton(prominent: true).tint(Theme.accent)
                    }
                    .padding(Theme.gutter)
                } else {
                    ForEach(social.channels) { c in
                        Button { router.open(.chat("ch:" + c.id, "#" + c.name)) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: c.readOnly ? "megaphone.fill" : "number").font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(Theme.fg1).frame(width: 36, height: 36).background(Theme.bg2, in: Circle())
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(c.name).font(Theme.rowTitle).foregroundStyle(Theme.fg0)
                                    if !c.topic.isEmpty { Text(c.topic).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1) }
                                }
                                Spacer()
                                if (social.unread["ch:" + c.id] ?? 0) > 0 { Badge(count: social.unread["ch:" + c.id] ?? 0) }
                            }
                            .padding(.horizontal, Theme.gutter).padding(.vertical, 8).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.vertical, 8)
        }
        .background(Theme.bg0)
        .navigationTitle("Community")
        .toolbar {
            if social.member {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Members") { router.open(.members) }
                        Button("Leave the community", role: .destructive) { confirmLeave = true }
                    } label: { Image(systemName: "ellipsis") }
                }
            }
        }
        .confirmationDialog("Leave the community?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Leave", role: .destructive) { Task { try? await social.leaveCommunity() } }
        }
        .task { await social.refreshCommunity() }
    }
}

struct MembersView: View {
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var people: [Person] = []

    var body: some View {
        List(people) { p in
            PersonRow(person: p) { router.open(.person(p.id)) }.listRowInsets(EdgeInsets()).listRowBackground(Theme.bg0)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Theme.bg0)
        .navigationTitle("Members")
        .searchable(text: $query)
        .task(id: query) { people = await Social.shared.members(query) }
    }
}

/// A voice message: plays only when tapped, mixed over the music so the song never stops.
struct VoiceNote: View {
    let key: String
    let ms: Int
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var loading = false

    var body: some View {
        Button {
            if playing { player?.stop(); playing = false; return }
            loading = true
            Task {
                defer { loading = false }
                guard let file = await Social.shared.voiceFile(key), let p = try? AVAudioPlayer(contentsOf: file) else { return }
                player = p
                p.play()
                playing = true
                try? await Task.sleep(for: .seconds(p.duration + 0.2))
                playing = false
            }
        } label: {
            HStack(spacing: 8) {
                if loading { ProgressView().controlSize(.small) } else { Image(systemName: playing ? "stop.fill" : "play.fill") }
                Image(systemName: "waveform")
                Text(formatTime(Double(ms) / 1000)).monospacedDigit()
            }
            .font(Theme.font(14, .medium))
        }
        .buttonStyle(.plain)
    }
}
