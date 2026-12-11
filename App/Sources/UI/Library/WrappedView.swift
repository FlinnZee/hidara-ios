import SwiftUI

/// Listening numbers for a period, from local plays (synced plays from other devices included), by
/// the rules every hidara app shares (WrappedRules).
struct WrappedStats {
    var minutes = 0
    var plays = 0
    var phoneMinutes = 0
    var pcMinutes = 0
    /// Plays read back from YouTube Music's history that aren't counted (counted when `withHistory`)
    var elsewhere = 0
    var withHistory = false
    var topSongs: [(Song, Int)] = []
    var topArtists: [(String, String?, Int)] = []
    /// Minutes by hour of the day
    var hours = [Int](repeating: 0, count: 24)
    var streak = 0
    var uniqueSongs = 0
    var uniqueArtists = 0
    var genres: [(id: String, ms: Double)] = []
    var languages: [(id: String, ms: Double)] = []
    var taggedMs: Double = 0
    var loveMs: Double = 0
    var jamMs: Double = 0
    var jamPlays = 0

    var peakHour: Int? { hours.max().flatMap { m in m > 0 ? hours.firstIndex(of: m) : nil } }

    @MainActor
    static func make(_ period: WrappedPeriod, history: Bool) -> WrappedStats {
        let library = Library.shared
        let tags = SongTags.shared.tags
        let calendar = Calendar.current
        let start = WrappedRules.periodStart(period).map { Int64($0.timeIntervalSince1970 * 1000) }
        // The day before too, for the rule on two devices at once on the first day
        let rows = start.map { since in library.plays.filter { $0.at >= since - 86_400_000 } } ?? library.plays
        let since = start ?? Int64.min
        let kept = history ? WrappedRules.withoutEchoes(rows) : rows.filter { !WrappedRules.fromHistory($0.source) }
        var s = WrappedStats()
        s.withHistory = history
        s.elsewhere = history ? 0 : rows.filter { WrappedRules.fromHistory($0.source) && !$0.skipped && $0.at >= since }.count
        let heard = kept.filter { !$0.skipped }
        let worth = WrappedRules.credited(heard.map { p in
            (at: p.at, ms: Double(WrappedRules.heardMs(p.ms, library.song(p.songId)?.durationMs)), source: p.source)
        })

        var total = 0.0, phone = 0.0, pc = 0.0
        var hours = [Double](repeating: 0, count: 24)
        var bySong: [String: (plays: Int, ms: Double)] = [:]
        var byArtist: [String: (id: String?, plays: Int, ms: Double)] = [:]
        var genres: [String: Double] = [:]
        var languages: [String: Double] = [:]
        var activeDays = Set<Date>()
        for (i, p) in heard.enumerated() where p.at >= since {
            let ms = worth[i]
            s.plays += 1
            total += ms
            switch WrappedRules.deviceOf(p.source) {
            case "phone": phone += ms
            case "pc": pc += ms
            default: break
            }
            if p.jam == true {
                s.jamMs += ms
                s.jamPlays += 1
            }
            if let tag = tags[p.songId] {
                s.taggedMs += ms
                if tag.love { s.loveMs += ms }
                genres[tag.g, default: 0] += ms
                if !tag.l.isEmpty { languages[tag.l, default: 0] += ms }
            }
            let date = Date(timeIntervalSince1970: Double(p.at) / 1000)
            hours[calendar.component(.hour, from: date)] += ms
            activeDays.insert(calendar.startOfDay(for: date))
            let song = bySong[p.songId] ?? (0, 0)
            bySong[p.songId] = (song.plays + 1, song.ms + ms)
            if let artist = library.song(p.songId)?.artists.first {
                let a = byArtist[artist.name] ?? (artist.id, 0, 0)
                byArtist[artist.name] = (a.id ?? artist.id, a.plays + 1, a.ms + ms)
            }
        }
        s.minutes = Int(total / 60_000)
        s.phoneMinutes = Int(phone / 60_000)
        s.pcMinutes = Int(pc / 60_000)
        s.hours = hours.map { Int($0 / 60_000) }
        s.uniqueSongs = bySong.count
        s.uniqueArtists = byArtist.count
        s.topSongs = bySong.sorted { $0.value.plays != $1.value.plays ? $0.value.plays > $1.value.plays : $0.value.ms > $1.value.ms }
            .prefix(10).compactMap { id, v in library.song(id).map { ($0, v.plays) } }
        s.topArtists = byArtist.sorted { $0.value.plays != $1.value.plays ? $0.value.plays > $1.value.plays : $0.value.ms > $1.value.ms }
            .prefix(8).map { ($0.key, $0.value.id, $0.value.plays) }
        s.genres = genres.map { (id: $0.key, ms: $0.value) }.sorted { $0.ms > $1.ms }
        s.languages = languages.map { (id: $0.key, ms: $0.value) }.sorted { $0.ms > $1.ms }
        var best = 0, run = 0
        var previous: Date?
        for day in activeDays.sorted() {
            if let previous, calendar.dateComponents([.day], from: previous, to: day).day == 1 { run += 1 } else { run = 1 }
            best = max(best, run)
            previous = day
        }
        s.streak = best
        return s
    }
}

struct WrappedView: View {
    @State private var period: WrappedPeriod = .month
    @State private var history = Social.shared.wrappedHistory
    /// Counted again once the songs' kinds come back from the server
    @State private var learned = 0
    @Environment(Router.self) private var router

    var body: some View {
        let w = WrappedStats.make(period, history: history)
        let _ = learned
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Picker("Period", selection: $period) {
                    ForEach(WrappedPeriod.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if w.plays == 0 {
                    MessageView(title: "Your Wrapped builds up as you listen",
                                message: "Every song you play here counts. Plays from hidara on your PC and phone join in once they're signed in to the same hidara account.")
                        .padding(.horizontal, -Theme.gutter)
                    historySwitch(w)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(w.minutes.formatted()).font(Theme.font(64, .heavy)).foregroundStyle(Theme.fg0).minimumScaleFactor(0.5)
                        Text("minutes listened").font(Theme.font(20, .bold)).foregroundStyle(Theme.fg1)
                        Text(w.plays == 1 ? "1 play" : "\(w.plays.formatted()) plays").font(Theme.body).foregroundStyle(Theme.accent)
                        if w.pcMinutes > 0 {
                            Text("\(w.phoneMinutes.formatted()) min on your phone, \(w.pcMinutes.formatted()) min on your PC")
                                .font(Theme.caption).foregroundStyle(Theme.fg2)
                        }
                        historySwitch(w).padding(.top, 10)
                        Text("Every device signed in to your account shows the same Wrapped.")
                            .font(Theme.caption).foregroundStyle(Theme.fg2).padding(.top, 8)
                        Button { router.tab = .ranks } label: {
                            Label("See the leaderboard", systemImage: "trophy.fill").font(Theme.font(15, .semibold))
                        }
                        .glassButton(prominent: false).tint(Theme.fg0).padding(.top, 12)
                    }

                    if let top = w.topSongs.first {
                        let song = top.0, n = top.1
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Your most played").font(Theme.font(17, .semibold)).foregroundStyle(Theme.fg1)
                            Artwork(url: song.thumbnail, cornerRadius: 14).frame(width: 200, height: 200)
                            Text(song.title).font(Theme.font(22, .bold)).lineLimit(2)
                            Text(song.artistLine).font(Theme.body).foregroundStyle(Theme.fg1)
                            Text("\(n) plays").font(Theme.caption).foregroundStyle(Theme.accent)
                        }
                    }

                    yourSound(w)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top songs").font(Theme.headline)
                        ForEach(Array(w.topSongs.enumerated()), id: \.offset) { i, entry in
                            HStack(spacing: 12) {
                                Text("\(i + 1)").font(Theme.font(17, .bold)).foregroundStyle(Theme.fg2).frame(width: 26)
                                Artwork(url: entry.0.thumbnail, cornerRadius: 6).frame(width: 44, height: 44)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.0.title).font(Theme.rowTitle).lineLimit(1)
                                    Text(entry.0.artistLine).font(Theme.caption).foregroundStyle(Theme.fg2).lineLimit(1)
                                }
                                Spacer()
                                Text("\(entry.1)").font(Theme.font(16, .semibold)).foregroundStyle(Theme.accent)
                            }
                        }
                        Button {
                            Player.shared.play(w.topSongs.map(\.0), radio: false)
                        } label: {
                            Label("Play your top songs", systemImage: "play.fill").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .glassButton(prominent: true).tint(Theme.accent)
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Top artists").font(Theme.headline)
                        ForEach(Array(w.topArtists.prefix(5).enumerated()), id: \.offset) { i, a in
                            Button {
                                if let id = a.1, id.hasPrefix("UC") { router.open(.artist(id)) }
                            } label: {
                                HStack {
                                    Text("\(i + 1)").font(Theme.font(17, .bold)).foregroundStyle(Theme.fg2).frame(width: 26)
                                    Text(a.0).font(Theme.rowTitle).foregroundStyle(Theme.fg0)
                                    Spacer()
                                    Text("\(a.2) plays").font(Theme.caption).foregroundStyle(Theme.fg2)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    VStack(alignment: .leading, spacing: 12) {
                        Text("When you listen").font(Theme.headline)
                        ListeningClock(hours: w.hours).frame(height: 120)
                        if let peak = w.peakHour {
                            Text("You listen most around \(hourLabel(peak)).").font(Theme.body).foregroundStyle(Theme.fg1)
                        }
                    }

                    if w.streak > 1 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(w.streak) days in a row").font(Theme.font(22, .bold))
                            Text("Your longest run of listening every day.").font(Theme.body).foregroundStyle(Theme.fg1)
                        }
                    }
                }
            }
            .padding(Theme.gutter)
            .padding(.bottom, 24)
        }
        .background(Theme.bg0)
        .navigationTitle("Wrapped")
        // Songs without a kind yet are asked about, then everything is counted again
        .task(id: period) {
            let since = WrappedRules.periodStart(period).map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
            await SongTags.shared.learn(Library.shared.plays.filter { $0.at >= since })
            learned += 1
        }
    }

    /// YouTube Music's history: counted or not, and friends see the same on the profile.
    @ViewBuilder
    private func historySwitch(_ w: WrappedStats) -> some View {
        if w.elsewhere > 0 || w.withHistory {
            Toggle(isOn: Binding(get: { history }, set: { on in
                history = on
                Social.shared.wrappedHistory = on
                // Friends see the change now, not tomorrow
                Task { await Social.shared.publishWrapped(force: true, historyOff: !on) }
            })) {
                Text(history
                     ? "Your YouTube Music history is counted, and friends see it on your profile. Only this phone has it, so your PC and the leaderboard count without it."
                     : "Count your YouTube Music history too (\(w.elsewhere.formatted()) more plays). Friends see it on your profile. Only this phone has it, so your PC and the leaderboard count without it.")
                    .font(Theme.caption).foregroundStyle(Theme.fg1)
            }
            .tint(Theme.accent)
        }
    }

    /// What kind of music: genres as bars, languages, love songs, Jams.
    @ViewBuilder
    private func yourSound(_ w: WrappedStats) -> some View {
        if w.taggedMs > 60_000 || w.jamMs > 0 {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your sound").font(Theme.headline)
                ForEach(Array(w.genres.prefix(5).enumerated()), id: \.offset) { _, g in
                    let share = g.ms / max(w.taggedMs, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(Kinds.genre(g.id)).font(Theme.rowTitle).foregroundStyle(Theme.fg0)
                            Spacer()
                            Text("\(Int((share * 100).rounded()))%").font(Theme.font(14, .medium)).monospacedDigit().foregroundStyle(Theme.fg2)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Theme.bg2)
                                Capsule().fill(Theme.accent).frame(width: max(6, geo.size.width * share))
                            }
                        }
                        .frame(height: 6)
                    }
                }
                if !w.languages.isEmpty {
                    let parts = w.languages.prefix(6).map { l in "\(Kinds.language(l.id)) \(Int((l.ms / max(w.taggedMs, 1) * 100).rounded()))%" }
                    Text("In " + parts.joined(separator: ", ")).font(Theme.body).foregroundStyle(Theme.fg1)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if w.loveMs > 60_000 {
                    Text("\(Int(w.loveMs / 60_000).formatted()) minutes of love songs").font(Theme.body).foregroundStyle(Theme.fg1)
                }
                if w.jamPlays > 0 {
                    Text("\(Int(w.jamMs / 60_000).formatted()) minutes in Jams, \(w.jamPlays) songs with friends").font(Theme.body).foregroundStyle(Theme.fg1)
                }
            }
        }
    }

    private func hourLabel(_ h: Int) -> String {
        var c = DateComponents()
        c.hour = h
        let date = Calendar.current.date(from: c) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

/// Plays by hour of the day, as bars.
struct ListeningClock: View {
    let hours: [Int]
    var body: some View {
        let peak = max(hours.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(0..<24, id: \.self) { h in
                VStack(spacing: 4) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(hours[h] == peak ? Theme.accent : Theme.bg3)
                        .frame(height: max(4, CGFloat(hours[h]) / CGFloat(peak) * 96))
                    if h % 6 == 0 { Text("\(h)").font(Theme.font(10)).foregroundStyle(Theme.fg2) } else { Text(" ").font(Theme.font(10)) }
                }
                .frame(maxWidth: .infinity)
            }
        }
    }
}

/// Home's "Top picks for you": the mixes, with "Make a mix" first.
struct MixesRow: View {
    @Environment(Router.self) private var router
    @State private var asking = false
    @State private var ask = ""
    @State private var making = false

    var body: some View {
        let mixes = Mixes.shared
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Top picks for you")
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    Button { ask = ""; asking = true } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.bg1)
                                if making { ProgressView().tint(Theme.accent) } else {
                                    Image(systemName: "wand.and.stars").font(.system(size: 34, weight: .semibold)).foregroundStyle(Theme.accent)
                                }
                            }
                            .frame(width: 150, height: 150)
                            Text("Make a mix").font(Theme.font(14, .medium)).foregroundStyle(Theme.fg0)
                            Text("Say what it should sound like").font(Theme.font(12)).foregroundStyle(Theme.fg2).lineLimit(1).frame(width: 150, alignment: .leading)
                        }
                    }
                    .buttonStyle(.plain)
                    ForEach(mixes.mixes) { mix in
                        Button { router.open(.mix(mix.id)) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                MixCover(mix: mix).frame(width: 150, height: 150)
                                Text(mix.title).font(Theme.font(14, .medium)).foregroundStyle(Theme.fg0).lineLimit(1)
                                Text(mix.subtitle).font(Theme.font(12)).foregroundStyle(Theme.fg2).lineLimit(1).frame(width: 150, alignment: .leading)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    if mixes.building && mixes.mixes.isEmpty {
                        RoundedRectangle(cornerRadius: 14).fill(Theme.bg1).frame(width: 150, height: 150)
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
        }
        .task { mixes.refreshIfEmpty() }
        .alert("Make a mix", isPresented: $asking) {
            TextField("calm 90s tamil, gym hip hop…", text: $ask)
            Button("Cancel", role: .cancel) {}
            Button("Make it") {
                making = true
                Task {
                    let mix = await Mixes.shared.create(ask)
                    making = false
                    if let mix { router.open(.mix(mix.id)) }
                }
            }
        } message: { Text("Say what it should sound like: a mood, an era, a language, an artist.") }
    }
}

/// A mix's cover: four of its songs' covers, with its name on top.
struct MixCover: View {
    let mix: Mix
    var body: some View {
        let covers = mix.songs.compactMap(\.thumbnail).uniqued().prefix(4)
        ZStack(alignment: .bottomLeading) {
            Grid(horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { cell(covers, 0); cell(covers, 1) }
                GridRow { cell(covers, 2); cell(covers, 3) }
            }
            LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            Text(mix.title).font(Theme.font(17, .heavy)).foregroundStyle(.white).padding(10).lineLimit(2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func cell(_ covers: ArraySlice<String>, _ i: Int) -> some View {
        let list = Array(covers)
        return Artwork(url: list.isEmpty ? nil : list[i % list.count], cornerRadius: 0)
    }
}

struct MixView: View {
    let id: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let mix = Mixes.shared.mix(id) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    VStack(spacing: 14) {
                        MixCover(mix: mix).frame(width: 220, height: 220).shadow(color: .black.opacity(0.5), radius: 20, y: 10)
                        VStack(spacing: 4) {
                            Text(mix.title).font(Theme.font(24, .heavy))
                            Text(mix.subtitle).font(Theme.font(15, .medium)).foregroundStyle(Theme.accent).multilineTextAlignment(.center)
                        }
                        GlassGroup(spacing: 12) {
                            HStack(spacing: 12) {
                                Button { Player.shared.play(mix.songs, radio: false) } label: {
                                    Label("Play", systemImage: "play.fill").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                                }
                                .glassButton(prominent: true).tint(Theme.accent)
                                Button { Player.shared.play(mix.songs.shuffled(), radio: false) } label: {
                                    Label("Shuffle", systemImage: "shuffle").font(Theme.font(16, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 6)
                                }
                                .glassButton()
                            }
                        }
                    }
                    .padding(Theme.gutter)
                    ForEach(Array(mix.songs.enumerated()), id: \.offset) { i, song in
                        SongRow(song: song) { Player.shared.play(mix.songs, from: i, radio: false) }
                    }
                }
                .padding(.bottom, 24)
            }
            .background(Theme.bg0)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if mix.kind == .custom {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu { Button("Delete mix", role: .destructive) { Mixes.shared.delete(mix.id); dismiss() } } label: { Image(systemName: "ellipsis") }
                    }
                }
            }
        } else {
            MessageView(title: "This mix was remade", message: "Mixes change every day. Open it again from Home.")
        }
    }
}
