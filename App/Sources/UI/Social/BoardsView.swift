import SwiftUI

private let gold = Color(hex: 0xE8B64C)
private let silver = Color(hex: 0xC9CDD4)
private let bronze = Color(hex: 0xC98A5A)

/// The colour of a place on the podium; nil past the first three.
func medal(_ rank: Int) -> Color? {
    switch rank {
    case 1: return gold
    case 2: return silver
    case 3: return bronze
    default: return nil
    }
}

/// Who listened the most in hidara: the last 24 hours, this week and all time, on the main board
/// and a few smaller ones. The first three stand on a podium with hidara's name in the corner (for
/// screenshots); the rest follow in a list with the first ten marked as the zone to reach.
struct BoardsView: View {
    @Environment(Router.self) private var router
    @State private var period = "week"
    @State private var cat = "all"
    @State private var boards: Boards?
    @State private var problem: String?
    @State private var loading = false

    private static let periods = [("day", "24 hours"), ("week", "This week"), ("all", "All time")]

    var body: some View {
        let cloud = Cloud.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !cloud.signedIn {
                    join("Sign in to join the leaderboard", button: "Sign in") { router.open(.settings) }
                } else if cloud.profile?.handle == nil {
                    join("Choose a handle to join the leaderboard", button: "Choose a handle") { router.tab = .friends }
                } else {
                    Picker("Period", selection: $period) {
                        ForEach(Self.periods, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, Theme.gutter)
                    chips
                    if let boards {
                        MeCard(boards: boards).padding(.horizontal, Theme.gutter)
                        Stage(boards: boards, period: period).padding(.horizontal, 16)
                        rows(boards)
                    } else if let problem {
                        Text(problem).font(Theme.body).foregroundStyle(Theme.fg1).padding(Theme.gutter)
                    } else {
                        ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(40)
                    }
                }
            }
            .padding(.top, 6).padding(.bottom, 32)
        }
        .background(Theme.bg0)
        .navigationTitle("Leaderboard")
        .refreshable { await load() }
        .task(id: "\(period)|\(cat)|\(cloud.profile?.handle ?? "")") { await load() }
    }

    private func load() async {
        guard Cloud.shared.signedIn || Samples.on, Cloud.shared.profile?.handle != nil || Samples.on else { return }
        loading = true
        defer { loading = false }
        do {
            boards = try await Social.shared.boards(period: period, cat: cat)
            problem = nil
        } catch {
            if boards == nil { problem = error.localizedDescription }
        }
    }

    private func join(_ title: String, button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "trophy.fill").font(.system(size: 34, weight: .semibold)).foregroundStyle(gold)
            Text(title).font(Theme.headline).foregroundStyle(Theme.fg0)
            Text("Every minute you listen in hidara counts. The boards start again each Monday, and the first three get a surprise.")
                .font(Theme.body).foregroundStyle(Theme.fg1)
            SocialButton(title: button, action: action).padding(.top, 4)
        }
        .padding(Theme.gutter)
    }

    /// The boards, each with your place on it.
    private var chips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(BoardCats.all, id: \.id) { c in
                    let on = c.id == cat
                    Button { cat = c.id } label: {
                        HStack(spacing: 6) {
                            Text(c.label).font(Theme.font(15, .semibold))
                            if let rank = boards?.mine[c.id] {
                                Text("#\(rank)").font(Theme.font(13, .semibold)).monospacedDigit()
                                    .foregroundStyle(on ? .black.opacity(0.55) : (medal(rank) ?? Theme.accent))
                            }
                        }
                        .foregroundStyle(on ? .black : Theme.fg0)
                        .padding(.horizontal, 14).padding(.vertical, 9)
                        .background(on ? Color.white : Theme.bg2, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }

    @ViewBuilder
    private func rows(_ b: Boards) -> some View {
        let rest = b.top.filter { $0.rank > 3 }
        let leader = max(b.top.first?.ms ?? 1, 1)
        if b.top.isEmpty {
            Text("Nobody is on this board yet. Play something and be the first.")
                .font(Theme.body).foregroundStyle(Theme.fg2).padding(.horizontal, Theme.gutter)
        }
        VStack(spacing: 0) {
            ForEach(rest) { e in
                PlaceRow(entry: e, leader: leader, mine: e.person.id == Cloud.shared.profile?.id)
                    .contentShape(Rectangle())
                    .onTapGesture { router.open(.person(e.person.id)) }
                if e.rank == BoardCats.zone && rest.count > BoardCats.zone - 3 {
                    HStack(spacing: 10) {
                        Rectangle().fill(gold.opacity(0.5)).frame(height: 1)
                        Text("The first ten").font(Theme.label).foregroundStyle(gold)
                        Rectangle().fill(gold.opacity(0.5)).frame(height: 1)
                    }
                    .padding(.horizontal, Theme.gutter).padding(.vertical, 10)
                }
            }
        }
        if b.period == "week" && b.cat == "all" && !b.last.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Last week’s first three").font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg1)
                ForEach(b.last) { e in
                    HStack(spacing: 10) {
                        Text("\(e.rank)").font(Theme.font(15, .bold)).foregroundStyle(medal(e.rank) ?? Theme.fg2).frame(width: 20)
                        Avatar(person: e.person, size: 30)
                        Text(e.person.name).font(Theme.rowTitle).foregroundStyle(Theme.fg0).lineLimit(1)
                        Spacer()
                        Text(BoardCats.listened(e.ms)).font(Theme.caption).monospacedDigit().foregroundStyle(Theme.fg2)
                    }
                }
            }
            .padding(.horizontal, Theme.gutter).padding(.top, 12)
        }
    }
}

/// Where you stand, and what the next place takes.
private struct MeCard: View {
    let boards: Boards

    var body: some View {
        let me = boards.me
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text("You").font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg0)
                if let rank = me.rank {
                    Text("#\(rank)").font(Theme.font(17, .semibold)).monospacedDigit().foregroundStyle(medal(rank) ?? Theme.accent)
                }
                Text(BoardCats.listened(me.ms)).font(Theme.font(17, .medium)).monospacedDigit().foregroundStyle(Theme.fg1)
            }
            Text(line(me)).font(Theme.caption).foregroundStyle(Theme.fg2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func line(_ me: BoardMe) -> String {
        if !me.listed {
            return me.why == "hidden" ? "You chose to stay off the leaderboards. Your time still counts for you." : "You aren’t shown on the leaderboards."
        }
        if me.full { return "Today’s 18 hours are counted. More listening counts from midnight." }
        guard let rank = me.rank else { return me.ms > 0 ? "A minute of listening puts you on the board." : "Play something to get on the board." }
        if rank == 1 { return "You’re first. Hold it." }
        var parts: [String] = []
        if let next = me.toNext { parts.append("\(BoardCats.listened(next)) to pass #\(rank - 1)") }
        if rank > BoardCats.zone, let zone = me.toZone {
            parts.append("\(BoardCats.listened(zone)) to the first ten")
        } else if rank > 3, let podium = me.toPodium {
            parts.append("\(BoardCats.listened(podium)) to the first three")
        }
        return parts.joined(separator: "  ·  ")
    }
}

/// The first three on a podium, #1 standing highest, with hidara's name in the corner.
private struct Stage: View {
    let boards: Boards
    let period: String
    @Environment(Router.self) private var router

    var body: some View {
        let top = boards.top
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(BoardCats.label(boards.cat)), \(period == "day" ? "last 24 hours" : period == "week" ? "this week" : "all time")")
                        .font(Theme.font(18, .semibold)).foregroundStyle(Theme.fg0)
                    Text(note).font(Theme.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
                HStack(spacing: 5) {
                    Text("h").font(.custom("Unbounded", size: 17).weight(.bold))
                    Text("hidara").font(Theme.font(16, .bold))
                }
                .foregroundStyle(Theme.fg1)
            }
            .padding(.horizontal, 18).padding(.top, 18)
            HStack(alignment: .bottom, spacing: 8) {
                step(top.first { $0.rank == 2 }, place: 2, height: 78)
                step(top.first { $0.rank == 1 }, place: 1, height: 116)
                step(top.first { $0.rank == 3 }, place: 3, height: 58)
            }
            .padding(.horizontal, 14).padding(.top, 20)
        }
        .background(
            LinearGradient(colors: [gold.opacity(0.14), Theme.bg1, Theme.bg1], startPoint: .top, endPoint: .bottom),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).stroke(Theme.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
    }

    private var note: String {
        let n = boards.total
        switch period {
        case "day": return "The last 24 hours, up to now · \(n.formatted()) listeners"
        case "all": return "Everyone’s listening in hidara, from the start · \(n.formatted()) listeners"
        default: return "Starts again in \(BoardCats.until(boards.endsAt)) · \(n.formatted()) listeners"
        }
    }

    private func step(_ entry: BoardEntry?, place: Int, height: CGFloat) -> some View {
        let tint = medal(place) ?? Theme.accent
        return VStack(spacing: 6) {
            if let entry {
                if place == 1 { Image(systemName: "trophy.fill").font(.system(size: 20)).foregroundStyle(gold) }
                Avatar(person: entry.person, size: place == 1 ? 76 : 60)
                    .overlay(Circle().stroke(tint, lineWidth: 3))
                Text(entry.person.name).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                Text(BoardCats.listened(entry.ms)).font(Theme.font(13, .medium)).monospacedDigit().foregroundStyle(tint)
            }
            ZStack {
                UnevenRoundedRectangle(topLeadingRadius: 14, topTrailingRadius: 14, style: .continuous)
                    .fill(LinearGradient(colors: [tint.opacity(0.42), tint.opacity(0.08)], startPoint: .top, endPoint: .bottom))
                Text("\(place)").font(Theme.font(40, .heavy)).foregroundStyle(tint)
            }
            .frame(height: height)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { if let entry { router.open(.person(entry.person.id)) } }
    }
}

/// A place past the podium: rank, who, how far behind the leader as a bar, and the time.
private struct PlaceRow: View {
    let entry: BoardEntry
    let leader: Int64
    let mine: Bool

    var body: some View {
        HStack(spacing: 12) {
            Text("\(entry.rank)").font(Theme.font(17, .semibold)).monospacedDigit().foregroundStyle(Theme.fg1).frame(width: 30, alignment: .leading)
            Avatar(person: entry.person, size: 42)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(entry.person.name).font(Theme.rowTitle).foregroundStyle(mine ? Theme.accent : Theme.fg0).lineLimit(1)
                    if let badge = entry.person.badge { BadgeMark(badge: badge) }
                    RoleMarks(roles: entry.person.roleList)
                    if entry.person.isOld { OgMark() }
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.bg2)
                        Capsule().fill(Theme.accent).frame(width: max(4, geo.size.width * CGFloat(entry.ms) / CGFloat(leader)))
                    }
                }
                .frame(height: 4)
            }
            Text(BoardCats.listened(entry.ms)).font(Theme.font(15, .semibold)).monospacedDigit().foregroundStyle(Theme.fg0)
        }
        .padding(.horizontal, Theme.gutter).padding(.vertical, 10)
    }
}

/// "OG" after a name: in the community for three months or more.
struct OgMark: View {
    var body: some View {
        Text("OG").font(Theme.font(11, .bold)).foregroundStyle(Theme.accent).lineLimit(1).fixedSize()
            .padding(.horizontal, 7).padding(.vertical, 1.5)
            .overlay(Capsule().stroke(Theme.accent.opacity(0.6), lineWidth: 1))
            .accessibilityLabel("Old member")
    }
}

/// The surprise: the first time someone reaches the first three of the week's main board (or climbs
/// within it), a card comes up in front of the app. Once per place per week.
struct RankCelebration: ViewModifier {
    @State private var card: Boards?

    func body(content: Content) -> some View {
        content
            .overlay {
                if let card {
                    RankCard(boards: card) { withAnimation(.easeOut(duration: 0.3)) { self.card = nil } }
                        .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .task(id: Cloud.shared.profile?.handle) {
                guard let id = Cloud.shared.profile?.id, Cloud.shared.profile?.handle != nil, !Samples.on else { return }
                try? await Task.sleep(for: .seconds(9))
                while !Task.isCancelled {
                    if let b = try? await Social.shared.boards(period: "week", cat: "all"), b.me.listed, let rank = b.me.rank, rank <= 3 {
                        let key = "boards.seen.\(id).\(b.week)"
                        let seen = UserDefaults.standard.object(forKey: key) as? Int ?? 99
                        if rank < seen {
                            UserDefaults.standard.set(rank, forKey: key)
                            withAnimation(.spring(response: 0.45, dampingFraction: 0.7)) { card = b }
                        }
                    }
                    try? await Task.sleep(for: .seconds(600))
                }
            }
    }
}

private struct RankCard: View {
    let boards: Boards
    let onDismiss: () -> Void
    @Environment(Router.self) private var router

    var body: some View {
        let rank = boards.me.rank ?? 3
        let tint = medal(rank) ?? Theme.accent
        let ahead = boards.top.first { $0.rank == rank - 1 }
        let behind = boards.top.first { $0.rank == rank + 1 }
        let title = rank == 1 ? "You’re the top listener on hidara" : rank == 2 ? "You’re second on hidara" : "You’re third on hidara"
        let line: String = {
            if rank == 1, let behind { return "\(BoardCats.listened(boards.me.ms - behind.ms)) ahead of #2. The week ends in \(BoardCats.until(boards.endsAt))." }
            if rank == 1 { return "Nobody is close. The week ends in \(BoardCats.until(boards.endsAt))." }
            if let ahead { return "\(BoardCats.listened(ahead.ms - boards.me.ms)) more and you pass \(ahead.person.name)." }
            return ""
        }()
        ZStack {
            Color.black.opacity(0.62).ignoresSafeArea().onTapGesture(perform: onDismiss)
            VStack(spacing: 14) {
                Image(systemName: "trophy.fill").font(.system(size: 46)).foregroundStyle(tint)
                Text("#\(rank)").font(Theme.font(54, .heavy)).foregroundStyle(tint)
                Text(title).font(Theme.font(22, .bold)).foregroundStyle(Theme.fg0).multilineTextAlignment(.center)
                Text("this week, with \(BoardCats.listened(boards.me.ms)) of music").font(Theme.body).foregroundStyle(Theme.fg1)
                if !line.isEmpty { Text(line).font(Theme.caption).foregroundStyle(Theme.fg2).multilineTextAlignment(.center) }
                VStack(spacing: 10) {
                    SocialButton(title: "See the leaderboard") {
                        onDismiss()
                        router.tab = .ranks
                    }
                    SocialButton(title: "Close", filled: false, action: onDismiss)
                }
                .padding(.top, 6)
                Text("hidara").font(.custom("Unbounded", size: 15)).foregroundStyle(Theme.fg2).padding(.top, 4)
            }
            .padding(.horizontal, 26).padding(.vertical, 30)
            .frame(maxWidth: 360)
            .background(
                LinearGradient(colors: [tint.opacity(0.22), Theme.bg1, Theme.bg1], startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 30, style: .continuous)
            )
            .overlay(RoundedRectangle(cornerRadius: 30, style: .continuous).stroke(Theme.line, lineWidth: 1))
            .padding(28)
            .onAppear { UIImpactFeedbackGenerator(style: .heavy).impactOccurred() }
        }
    }
}
