import SwiftUI
import UIKit

/// The page about the hidara community: join or leave, every channel, and who's in it.
/// Members land straight in a channel and reach this page from there.
struct CommunityView: View {
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var leaving = false

    var body: some View {
        let social = Social.shared
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                head.padding(.bottom, 22)
                if social.member { JamShelf(openOnly: true) }
                if social.communityLoaded {
                    SocialGroup(header: "Channels") {
                        ForEach(Array(social.channels.enumerated()), id: \.element.id) { i, channel in
                            channelRow(channel, divider: i < social.channels.count - 1)
                        }
                    }
                    if social.member {
                        SocialGroup {
                            SocialRow(title: "Members", icon: "person.3.fill", iconColor: Color(hex: 0x0A84FF),
                                      value: social.memberCount.formatted(), chevron: true, onTap: { router.open(.members) })
                            SocialRow(title: "Leave the community", titleColor: Theme.danger, divider: false, onTap: { leaving = true })
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
        .background(Theme.bg0)
        .navigationTitle("Community")
        .navigationBarTitleDisplayMode(.inline)
        .task { try? await social.refreshCommunity() }
        .alert("Leave the community", isPresented: $leaving) {
            Button("Leave the community", role: .destructive) {
                act {
                    try await social.leaveCommunity()
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can join again whenever you like.")
        }
    }

    private var head: some View {
        let social = Social.shared
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "person.3.fill").font(.system(size: 22, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 56, height: 56).background(.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text("hidara community").font(Theme.headline).foregroundStyle(Theme.fg0)
                    if social.communityLoaded {
                        Text("\(social.memberCount.formatted()) members").font(Theme.caption).foregroundStyle(Theme.fg1)
                    }
                }
            }
            Text("Everyone on hidara, in one place. Text channels for help, ideas, bug reports and music.")
                .font(Theme.body).foregroundStyle(Theme.fg1).padding(.top, 12)
            Text("Be kind. No links: share songs with song cards. Messages are cleared after 30 days.")
                .font(Theme.caption).foregroundStyle(Theme.fg2).padding(.top, 6)
            if social.communityLoaded && !social.member {
                if social.banned {
                    Text("You can't join the community.").font(Theme.body).foregroundStyle(Theme.danger).padding(.top, 14)
                } else {
                    Button { act { try await social.joinCommunity() } } label: {
                        Text("Join").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 5)
                    }
                    .glassButton(prominent: true).tint(Theme.accent).padding(.top, 14)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [Theme.accent.opacity(0.6), Theme.bg1], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .padding(.horizontal, 16)
    }

    private func channelRow(_ channel: Channel, divider: Bool) -> some View {
        let social = Social.shared
        let look = channelLook(channel)
        let count = social.member ? social.unread["ch:" + channel.id] ?? 0 : 0
        return SocialRow(title: channel.name, icon: look.icon, iconColor: look.color, subtitle: channel.topic.nilIfBlank, chevron: true,
                         divider: divider, onTap: { router.open(.chat("ch:" + channel.id, "#" + channel.name)) }) {
            if count > 0 { Badge(count: count) }
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { Social.shared.say(error.localizedDescription) }
        }
    }
}

/// Everyone in the community, searchable, with who's online first.
struct MembersView: View {
    @Environment(Router.self) private var router
    @State private var query = ""
    @State private var people: [Person] = []
    @State private var next: String?
    @State private var loaded = false
    @State private var loadingMore = false

    var body: some View {
        let online = Social.shared.onlineIds
        let sorted = people.filter { online.contains($0.id) } + people.filter { !online.contains($0.id) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !loaded {
                    ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(32)
                } else if sorted.isEmpty {
                    Text(query.isEmpty ? "Nobody here yet." : "Nobody by that name.").font(Theme.body).foregroundStyle(Theme.fg2)
                        .frame(maxWidth: .infinity).padding(32)
                } else {
                    SocialGroup {
                        ForEach(Array(sorted.enumerated()), id: \.element.id) { i, person in
                            PersonRow(person: person, detail: person.handle.map { "@" + $0 }, online: online.contains(person.id),
                                      divider: i < sorted.count - 1, onTap: { router.open(.person(person.id)) })
                        }
                    }
                    if next != nil {
                        Button(loadingMore ? "Loading…" : "Show more") { more() }
                            .font(Theme.font(14, .semibold)).foregroundStyle(Theme.accent).disabled(loadingMore)
                            .frame(maxWidth: .infinity).padding(.bottom, 24)
                    }
                }
            }
            .padding(.top, 8)
        }
        .background(Theme.bg0)
        .navigationTitle("Members")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search members")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .task(id: query) {
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
            if Task.isCancelled { return }
            let (list, after) = await Social.shared.members(String(query.prefix(21)))
            if Task.isCancelled { return }
            people = list
            next = after
            loaded = true
            Social.shared.askWhoIsOnline(list.map(\.id))
        }
    }

    private func more() {
        guard let after = next, !loadingMore else { return }
        loadingMore = true
        let asked = query
        Task {
            let (list, then) = await Social.shared.members(String(asked.prefix(21)), after: after)
            loadingMore = false
            guard asked == query else { return }
            let known = Set(people.map(\.id))
            people += list.filter { !known.contains($0.id) }
            next = then
            Social.shared.askWhoIsOnline(people.map(\.id))
        }
    }
}

// MARK: A milestone

/// The community reached a round number of members: for a moment, in the middle of the screen, everyone
/// signed in is told and thanked. Once for each milestone; a tap sends it away; the music plays on.
struct MilestoneCelebration: ViewModifier {
    @State private var shown: Milestone?

    private static let seconds = 7.0

    func body(content: Content) -> some View {
        content
            .overlay {
                if let shown {
                    Celebration(n: shown.n, seconds: Self.seconds) { close() }.transition(.opacity)
                }
            }
            .task(id: watched) {
                guard let milestone = Social.shared.milestone, Cloud.shared.signedIn,
                      milestone.shouldCelebrate(seen: Social.shared.milestoneSeen, now: nowMs()) else { return }
                // Let the page that's opening settle first
                try? await Task.sleep(for: .milliseconds(1_200))
                if Task.isCancelled { return }
                Social.shared.milestoneSeen = milestone.n
                withAnimation(.easeIn(duration: 0.26)) { shown = milestone }
                try? await Task.sleep(for: .seconds(Self.seconds))
                close()
            }
    }

    private var watched: String { "\(Social.shared.milestone?.n ?? 0) \(Cloud.shared.signedIn)" }

    private func close() {
        withAnimation(.easeOut(duration: 0.42)) { shown = nil }
    }
}

private struct Celebration: View {
    let n: Int
    let seconds: Double
    let onDismiss: () -> Void
    @State private var started = Date()
    @State private var risen = false
    @State private var pieces = Piece.burst()

    var body: some View {
        ZStack {
            Color.black.opacity(0.72)
            // The clock is read only where it's drawn: the confetti moves without the words being laid out again
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSince(started)
                Canvas { context, size in
                    if t < seconds { Self.draw(pieces, at: t, in: &context, size: size) }
                }
            }
            .allowsHitTesting(false)
            card.scaleEffect(risen ? 1 : 0.82)
        }
        .ignoresSafeArea()
        .contentShape(Rectangle())
        .onTapGesture(perform: onDismiss)
        .onAppear {
            started = Date()
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) { risen = true }
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            HidaraMark(color: .white).frame(width: 30, height: 30)
                .frame(width: 58, height: 58).background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            // Counts up through the last stretch to the number itself
            TimelineView(.animation) { timeline in
                let k = min(max(timeline.date.timeIntervalSince(started) / 1.5, 0), 1)
                let eased = 1 - pow(1 - k, 3)
                Text((n - 240 + Int(240 * eased)).formatted()).font(Theme.font(60, .bold)).foregroundStyle(Theme.fg0).monospacedDigit()
            }
            .padding(.top, 18)
            Text("members").font(Theme.font(17, .semibold)).foregroundStyle(Theme.accent)
            Text("hidara's community just reached \(n.formatted()) members. Thank you for being part of it.")
                .font(Theme.body).foregroundStyle(Theme.fg1).multilineTextAlignment(.center).padding(.top, 14)
            Text("Tap anywhere to carry on").font(Theme.font(11, .medium)).foregroundStyle(Theme.fg2).padding(.top, 18)
        }
        .padding(.horizontal, 26).padding(.vertical, 30)
        .frame(maxWidth: 340)
        .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .padding(.horizontal, 32)
    }

    private static func draw(_ pieces: [Piece], at t: Double, in context: inout GraphicsContext, size: CGSize) {
        let origin = CGPoint(x: size.width / 2, y: size.height * 0.46)
        let reach = min(size.width, size.height)
        for p in pieces {
            let life = t - p.delay
            if life <= 0 { continue }
            // A burst that slows in the air, then falls
            let out = 1 - 1 / (1 + life * 2.6)
            let x = origin.x + cos(p.angle) * p.speed * reach * out + sin(life * p.sway + p.angle) * 8
            let y = origin.y + sin(p.angle) * p.speed * reach * out + life * life * reach * 0.11 * p.weight
            let alpha = min(max(1 - (life - 3.6) / 2.2, 0), 1)
            if alpha <= 0 || y > size.height + 40 { continue }
            var layer = context
            layer.opacity = alpha
            layer.translateBy(x: x, y: y)
            layer.rotate(by: .degrees(life * p.spin))
            let tall = p.h * (0.35 + 0.65 * abs(cos(life * p.flip)))
            layer.fill(Path(CGRect(x: -p.w / 2, y: -p.h / 2, width: p.w, height: tall)), with: .color(p.color))
        }
    }
}

/// One piece of confetti: where it flies, how it turns, and its colour.
private struct Piece {
    var angle: Double
    var speed: Double
    var weight: Double
    var delay: Double
    var spin: Double
    var flip: Double
    var sway: Double
    var w: Double
    var h: Double
    var color: Color

    /// hidara's own colours: the mark's violet and cyan, and two warm ones to lift them.
    private static let colors = [Color(hex: 0x8A6CFF), Color(hex: 0x39D0FF), Color(hex: 0xFF5C8A), Color(hex: 0xFFC857), Color.white]

    static func burst() -> [Piece] {
        (0..<150).map { i in
            Piece(
                angle: .random(in: 0..<(2 * .pi)),
                speed: .random(in: 0.25...1),
                weight: .random(in: 0.6...1.5),
                // Two bursts, a beat apart
                delay: i % 3 == 0 ? .random(in: 0.55...0.7) : .random(in: 0...0.12),
                spin: .random(in: 120...540),
                flip: .random(in: 4...11),
                sway: .random(in: 1.5...4),
                w: .random(in: 5...11),
                h: .random(in: 7...15),
                color: colors[i % colors.count])
        }
    }
}
