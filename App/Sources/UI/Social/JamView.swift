import SwiftUI
import UIKit

/// A Jam's room: what's on, who's in, what's next and a chat that lasts as long as the Jam, on glass over the
/// blurred cover like the player. With no Jam (one just ended, say) it's the list of Jams to
/// walk into instead.
struct JamView: View {
    var listOnly = false

    var body: some View {
        if let jam = Social.shared.jams.state, !listOnly {
            JamRoom(jam: jam)
        } else {
            ScrollView {
                JamShelf(header: false).padding(.top, 8)
            }
            .background(Theme.bg0)
            .navigationTitle("Jams")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

private struct JamRoom: View {
    let jam: JamState

    @Environment(Router.self) private var router
    @State private var inviting = false
    @State private var leaving = false
    @State private var ending = false
    @State private var kicking: Person?
    @State private var reading = false

    var body: some View {
        let me = Social.shared.me
        let upNext = Array(jam.queue.dropFirst(jam.index + 1))
        let lines = Array(jam.lines.suffix(60))
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 12) {
                    Stage(jam: jam)
                    codeRow
                    People(jam: jam, me: me, onOpen: { router.open(.person($0.id)) }, onKick: { kicking = $0 })
                    if jam.mine { Perms(jam: jam) }
                    queue(upNext, me: me)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Room chat").font(Theme.label).foregroundStyle(JamInk.two)
                        if lines.isEmpty {
                            Text("Say hello. What's said here stays until the Jam ends, so anyone who walks in later can read it.")
                                .font(Theme.caption).foregroundStyle(JamInk.three)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 4).padding(.horizontal, 4)
                    ForEach(lines) { line in
                        TalkLine(line: line, mine: line.from.id == me)
                    }
                    Color.clear.frame(height: 1).id("foot")
                }
                .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y > 40 && geo.contentSize.height - geo.visibleRect.maxY < 160
            } action: { _, near in
                reading = near
            }
            .barInset(edge: .bottom) { TalkBox() }
            // Something new was said. The chat is at the foot of the page: follow it only when this person said it
            // or is already reading the chat, so someone walking in never pulls the song off the screen.
            .onChange(of: jam.lines.last?.id) { _, _ in
                guard let last = jam.lines.last else { return }
                let mine = last.kind == "say" && last.from.id == me
                if mine || reading { withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("foot", anchor: .bottom) } }
            }
        }
        .background { JamField(cover: jam.current?.song.thumbnail).ignoresSafeArea() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItem(placement: .principal) { heading }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button { inviting = true } label: { Image(systemName: "paperplane.fill") }.accessibilityLabel("Invite")
                Menu {
                    Button("Leave") { leaving = true }
                    if jam.mine { Button("End Jam for everyone", role: .destructive) { ending = true } }
                } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("More")
            }
        }
        .sheet(isPresented: $inviting) { JamInviteSheet() }
        .alert("Leave the Jam?", isPresented: $leaving) {
            Button("Leave") { Social.shared.jams.leave() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(jam.mine && jam.members.count > 1 ? "You're the host. Someone else takes over and the Jam plays on." : "The Jam plays on without you.")
        }
        .alert("End the Jam?", isPresented: $ending) {
            Button("End Jam", role: .destructive) { Social.shared.jams.end() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("It stops for everyone in it.")
        }
        .alert("Take \(kicking?.name ?? "") out of the Jam?", isPresented: Binding(get: { kicking != nil }, set: { if !$0 { kicking = nil } })) {
            Button("Take out", role: .destructive) {
                if let person = kicking { Social.shared.jams.kick(person.id) }
                kicking = nil
            }
            Button("Cancel", role: .cancel) { kicking = nil }
        } message: {
            Text("They stop hearing it and can't walk back into this Jam.")
        }
    }

    /// Its name, and how many are in it.
    private var heading: some View {
        VStack(spacing: 0) {
            Text(jam.title).font(Theme.font(16, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
            HStack(spacing: 5) {
                Image(systemName: accessIcon(jam.access)).font(.system(size: 9, weight: .semibold))
                Text(jam.connected ? listeningWords(jam.members.count) + ", " + accessWords(jam.access, short: true) : "Reconnecting…")
                    .font(Theme.font(12)).lineLimit(1)
            }
            .foregroundStyle(JamInk.two)
        }
    }

    /// The code, to say or to copy.
    private var codeRow: some View {
        let code = JamClock.code(jam.id)
        return Button {
            UIPasteboard.general.string = code
            Social.shared.say("Code copied.")
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "number").font(.system(size: 14, weight: .semibold)).foregroundStyle(JamInk.two)
                Text(code).font(Theme.font(17, .semibold)).kerning(2).foregroundStyle(JamInk.one)
                Spacer(minLength: 0)
                Image(systemName: "doc.on.doc").font(.system(size: 15)).foregroundStyle(JamInk.two)
            }
            .padding(.horizontal, 14).padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDip(scale: 0.985))
        .jamGlass(18)
        .accessibilityLabel("Copy the code \(code)")
    }

    private func queue(_ upNext: [JamItem], me: String?) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Up next").font(Theme.label).foregroundStyle(JamInk.two).padding(.horizontal, 14).padding(.vertical, 6)
            if upNext.isEmpty {
                Text("Nothing is queued. Play any song in hidara and it lands here.").font(Theme.caption).foregroundStyle(JamInk.two)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
            ForEach(upNext) { item in
                QueueRow(item: item, canPick: jam.steers, canRemove: jam.mine || jam.perms.remove || (item.byId == me && !item.auto),
                         onPick: { Social.shared.jams.control("jump", qid: item.qid) },
                         onRemove: { Social.shared.jams.remove(item.qid) })
            }
            if upNext.contains(where: \.auto) {
                Text("Suggested songs follow what people pick, and more come when the queue runs low.")
                    .font(Theme.caption).foregroundStyle(JamInk.three).padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }
}

/// What's on: the cover, where the room is in the song, and the controls (the host's steer everyone).
private struct Stage: View {
    let jam: JamState

    var body: some View {
        VStack(spacing: 0) {
            if let item = jam.current {
                playing(item)
            } else {
                Image(systemName: "headphones").font(.system(size: 34, weight: .semibold)).foregroundStyle(JamInk.two)
                    .frame(width: 88, height: 88).jamWell(24)
                Text("Waiting for a song").font(Theme.headline).foregroundStyle(JamInk.one).padding(.top, 14)
                Text("Play any song in hidara and it starts for everyone.").font(Theme.body).foregroundStyle(JamInk.two)
                    .multilineTextAlignment(.center).padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .jamGlass(28)
    }

    @ViewBuilder
    private func playing(_ item: JamItem) -> some View {
        let player = Player.shared
        let song = item.song
        let known = player.current?.id == song.id ? Int64(player.duration * 1000) : 0
        let duration = known > 0 ? known : song.durationMs ?? 0
        Artwork(url: song.thumbnail, cornerRadius: 24).frame(width: 208, height: 208)
        Text(song.title).font(Theme.headline).foregroundStyle(JamInk.one).lineLimit(2).multilineTextAlignment(.center).padding(.top, 16)
        Text(song.artistLine).font(Theme.body).foregroundStyle(JamInk.two).lineLimit(1).padding(.top, 2)
        Text("Added by \(item.byName)").font(Theme.label).foregroundStyle(JamInk.three).padding(.top, 4)
        // Where the room is, which is where everyone is
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            let position = min(max(JamClock.roomPosition(jam, nowMs()), 0), max(duration, 0))
            VStack(spacing: 4) {
                JamSeekBar(position: position, duration: duration, enabled: jam.steers) { player.seek(to: Double($0) / 1000) }
                HStack {
                    Text(formatTime(Double(position) / 1000))
                    Spacer()
                    Text(duration > 0 ? formatTime(Double(duration) / 1000) : "")
                }
                .font(Theme.font(11, .medium)).foregroundStyle(JamInk.two).monospacedDigit()
            }
        }
        .padding(.top, 14)
        if jam.steers {
            hostControls
        } else {
            guestControls
        }
    }

    private var hostControls: some View {
        let player = Player.shared
        let going = jam.playing && !jam.done
        return VStack(spacing: 10) {
            HStack(spacing: 22) {
                GlassIcon(systemName: "backward.fill", size: 48) { player.previous() }.accessibilityLabel("Previous")
                Button {
                    if going { player.pause() } else { player.resume() }
                } label: {
                    Image(systemName: going ? "pause.fill" : "play.fill").font(.system(size: 24, weight: .bold)).foregroundStyle(.black)
                        .frame(width: 64, height: 64).background(.white, in: Circle())
                }
                .buttonStyle(PressDip(scale: 0.92))
                .accessibilityLabel(going ? "Pause" : "Play")
                GlassIcon(systemName: "forward.fill", size: 48) { player.next() }.accessibilityLabel("Next")
            }
            Text(jam.mine ? "You steer" : "You can steer too").font(Theme.label).foregroundStyle(JamInk.three)
            if jam.done {
                Text("That was the last song. Add another to carry on.").font(Theme.caption).foregroundStyle(JamInk.two).multilineTextAlignment(.center)
            }
        }
        .padding(.top, 10)
    }

    /// Anyone else can only stop the sound on their own phone, and come back in.
    private var guestControls: some View {
        let player = Player.shared
        let here = player.isPlaying
        let going = jam.playing && !jam.done
        return HStack(spacing: 14) {
            Button { player.toggle() } label: {
                Image(systemName: here ? "pause.fill" : "play.fill").font(.system(size: 19, weight: .bold))
                    .foregroundStyle(going ? Color.black : JamInk.three)
                    .frame(width: 52, height: 52).background(going ? Color.white : Color.white.opacity(0.14), in: Circle())
            }
            .buttonStyle(PressDip(scale: 0.92))
            .accessibilityLabel(here ? "Pause on this phone" : "Join back in")
            VStack(alignment: .leading, spacing: 1) {
                Text("\(jam.host?.name ?? "The host") steers").font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
                Text(note(going: going, here: here)).font(Theme.caption).foregroundStyle(JamInk.two)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 12)
    }

    private func note(going: Bool, here: Bool) -> String {
        if jam.done { return "That was the last song. Add another to carry on." }
        if going { return here ? "Pause on this phone" : "Join back in" }
        return "Paused"
    }
}

/// A thin line of the song with the room's place on it; the host can drag or tap it to move everyone.
private struct JamSeekBar: View {
    let position: Int64
    let duration: Int64
    let enabled: Bool
    let onSeek: (Int64) -> Void
    @State private var dragAt: CGFloat?

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = dragAt ?? (duration > 0 ? min(max(CGFloat(position) / CGFloat(duration), 0), 1) : 0)
            let knob: CGFloat = dragAt != nil ? 16 : 12
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22)).frame(height: 4)
                Capsule().fill(.white).frame(width: width * fraction, height: 4)
                if enabled {
                    Circle().fill(.white).frame(width: knob, height: knob).offset(x: (width - knob) * fraction)
                }
            }
            .frame(height: 22)
            .contentShape(Rectangle())
            .gesture(enabled ? drag(width) : nil)
        }
        .frame(height: 22)
    }

    private func drag(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in dragAt = min(max(value.location.x / width, 0), 1) }
            .onEnded { value in
                let to = min(max(value.location.x / width, 0), 1)
                if duration > 0 { onSeek(Int64(to * CGFloat(duration))) }
                dragAt = nil
            }
    }
}

/// Who's in the room. The host is marked; the host can take someone out.
private struct People: View {
    let jam: JamState
    let me: String?
    let onOpen: (Person) -> Void
    let onKick: (Person) -> Void

    var body: some View {
        let people = jam.members.filter { $0.id == jam.hostId } + jam.members.filter { $0.id != jam.hostId }
        VStack(alignment: .leading, spacing: 8) {
            Text("In the Jam  \(jam.members.count)").font(Theme.label).foregroundStyle(JamInk.two).padding(.horizontal, 14)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(people) { person in
                        one(person)
                    }
                }
                .padding(.horizontal, 14)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }

    private func one(_ person: Person) -> some View {
        let host = person.id == jam.hostId
        return VStack(spacing: 0) {
            Avatar(person: person, size: 52)
                .onTapGesture { if person.id != me { onOpen(person) } }
                .overlay(alignment: .bottomTrailing) {
                    if host {
                        Image(systemName: "star.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 20, height: 20).background(Theme.accent, in: Circle()).accessibilityLabel("Host")
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if !host && jam.mine {
                        Button { onKick(person) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                                .frame(width: 22, height: 22).background(.black.opacity(0.6), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Take out of the Jam")
                    }
                }
            Text(person.id == me ? "You" : person.name).font(Theme.font(11, .medium)).foregroundStyle(JamInk.one).lineLimit(1).padding(.top, 6)
            if host { Text("Host").font(Theme.font(11, .medium)).foregroundStyle(JamInk.three).lineLimit(1) }
        }
        .frame(width: 64)
    }
}

/// The host decides what everyone else may do. Only adding songs can be shared in a Jam open to the community.
private struct Perms: View {
    let jam: JamState

    var body: some View {
        let jams = Social.shared.jams
        VStack(alignment: .leading, spacing: 0) {
            Text("What others can do").font(Theme.label).foregroundStyle(JamInk.two).padding(.horizontal, 14).padding(.bottom, 4)
            row("Add songs", "One song at a time, with a few seconds between.", jam.perms.add) { jams.setPerms(add: $0) }
            if jam.access != "open" {
                row("Control playback", "Play, pause, skip and pick songs for everyone.", jam.perms.control) { jams.setPerms(control: $0) }
                row("Take songs out", "Remove anyone's songs from the queue.", jam.perms.remove) { jams.setPerms(remove: $0) }
            } else {
                Text("In a Jam open to the community, only you control playback and the queue.")
                    .font(Theme.caption).foregroundStyle(JamInk.three).padding(.horizontal, 14).padding(.vertical, 6)
            }
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jamGlass()
    }

    private func row(_ title: String, _ body: String, _ on: Bool, _ change: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: change)) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one)
                Text(body).font(Theme.caption).foregroundStyle(JamInk.two)
            }
        }
        .tint(Theme.accent)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }
}

private struct QueueRow: View {
    let item: JamItem
    let canPick: Bool
    let canRemove: Bool
    let onPick: () -> Void
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Artwork(url: item.song.thumbnail, cornerRadius: 10).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.song.title).font(Theme.font(15, .semibold)).foregroundStyle(JamInk.one).lineLimit(1)
                Text(item.song.artistLine + "  •  " + (item.auto ? "Suggested" : item.byName)).font(Theme.caption).foregroundStyle(JamInk.two).lineLimit(1)
            }
            Spacer(minLength: 4)
            if canRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .semibold)).foregroundStyle(JamInk.two)
                        .frame(width: 36, height: 36).contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove from the Jam")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 7)
        .contentShape(Rectangle())
        .onTapGesture { if canPick { onPick() } }
    }
}

/// Something said in the room, or someone coming, going or taking over.
private struct TalkLine: View {
    let line: JamLine
    let mine: Bool

    var body: some View {
        if line.kind != "say" {
            Text(systemWords).font(Theme.label).foregroundStyle(JamInk.three).multilineTextAlignment(.center).lineLimit(2)
                .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .top, spacing: 8) {
                if mine { Spacer(minLength: 40) } else { Avatar(person: line.from, size: 28) }
                bubble
                if !mine { Spacer(minLength: 0) }
            }
        }
    }

    /// Someone coming, going or taking over, a song or a playlist added.
    private var systemWords: String {
        let name = line.from.name
        switch line.kind {
        case "joined": return "\(name) joined"
        case "left": return "\(name) left"
        case "added": return "\(name) added \(line.body)"
        case "list": return "\(name) brought in \(line.body) songs"
        default: return "\(name) is the host now"
        }
    }

    @ViewBuilder
    private var bubble: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if mine {
            Text(line.body).font(Theme.body).foregroundStyle(JamInk.one)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Theme.accent.opacity(0.85), in: shape)
        } else {
            Text("\(Text(line.from.name).font(Theme.font(15, .semibold)).foregroundStyle(JamInk.two))  \(line.body)")
                .font(Theme.body).foregroundStyle(JamInk.one)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .frame(maxWidth: 280, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .glass(shape)
        }
    }
}

/// What's said goes to everyone in the room, and stays for anyone who walks in until the Jam ends.
private struct TalkBox: View {
    @State private var draft = ""

    var body: some View {
        let empty = draft.trimmed.isEmpty
        GlassGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField("Say something", text: $draft, axis: .vertical)
                    .lineLimit(1...3)
                    .font(Theme.font(16)).foregroundStyle(JamInk.one)
                    .onChange(of: draft) { _, text in if text.count > 300 { draft = String(text.prefix(300)) } }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .frame(minHeight: 46)
                    .glass(RoundedRectangle(cornerRadius: 23, style: .continuous))
                Button(action: send) {
                    Image(systemName: "paperplane.fill").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 46, height: 46).background(empty ? Color.white.opacity(0.14) : Theme.accent, in: Circle())
                }
                .buttonStyle(PressDip())
                .accessibilityLabel("Send")
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func send() {
        let text = draft.trimmed
        guard !text.isEmpty else { return }
        Social.shared.jams.say(text)
        draft = ""
    }
}
