import SwiftUI

/// Listening numbers for a period, from local plays (synced plays from other devices included).
struct WrappedStats {
    var minutes = 0
    var plays = 0
    var phoneMinutes = 0
    var pcMinutes = 0
    var elsewhere = 0
    var topSongs: [(Song, Int)] = []
    var topArtists: [(String, String?, Int)] = []
    var hours = [Int](repeating: 0, count: 24)
    var streak = 0

    var peakHour: Int? { hours.max().flatMap { m in m > 0 ? hours.firstIndex(of: m) : nil } }

    @MainActor
    static func make(since: Date?) -> WrappedStats {
        let library = Library.shared
        let from = since.map { Int64($0.timeIntervalSince1970 * 1000) } ?? 0
        let calendar = Calendar.current
        var all = library.plays.filter { $0.at >= from }
        // A YouTube Music history play is left out when the same song was played elsewhere that day
        let days = Set(all.filter { $0.source != "ytmusic" }.map { "\($0.songId)|\(calendar.startOfDay(for: Date(timeIntervalSince1970: Double($0.at) / 1000)))" })
        all = all.filter { p in
            p.source != "ytmusic" || !days.contains("\(p.songId)|\(calendar.startOfDay(for: Date(timeIntervalSince1970: Double(p.at) / 1000)))")
        }
        var s = WrappedStats()
        s.plays = all.count
        var bySong: [String: Int] = [:]
        var byArtist: [String: (String?, Int)] = [:]
        var activeDays = Set<Date>()
        for p in all {
            let minutes = Int(p.ms / 60_000)
            s.minutes += minutes
            if p.source == "phone" { s.phoneMinutes += minutes } else if p.source == "hidara" { s.pcMinutes += minutes }
            if p.source == "ytmusic" { s.elsewhere += 1 }
            bySong[p.songId, default: 0] += 1
            let date = Date(timeIntervalSince1970: Double(p.at) / 1000)
            s.hours[calendar.component(.hour, from: date)] += 1
            activeDays.insert(calendar.startOfDay(for: date))
            if let artist = library.song(p.songId)?.artists.first {
                let current = byArtist[artist.name]
                byArtist[artist.name] = (current?.0 ?? artist.id, (current?.1 ?? 0) + 1)
            }
        }
        s.topSongs = bySong.sorted { $0.value > $1.value }.prefix(10).compactMap { id, n in library.song(id).map { ($0, n) } }
        s.topArtists = byArtist.sorted { $0.value.1 > $1.value.1 }.prefix(5).map { ($0.key, $0.value.0, $0.value.1) }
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
    enum Period: String, CaseIterable, Identifiable {
        case month = "This month", year = "This year", all = "All time"
        var id: String { rawValue }
        var since: Date? {
            let cal = Calendar.current
            switch self {
            case .month: return cal.date(from: cal.dateComponents([.year, .month], from: Date()))
            case .year: return cal.date(from: cal.dateComponents([.year], from: Date()))
            case .all: return nil
            }
        }
    }

    @State private var period: Period = .year
    @Environment(Router.self) private var router

    var body: some View {
        let w = WrappedStats.make(since: period.since)
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                Picker("Period", selection: $period) {
                    ForEach(Period.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                if w.plays == 0 {
                    MessageView(title: "Your year builds up as you listen",
                                message: "Every song you play here counts. Plays from hidara on your PC join in once both are signed in to the same hidara account.")
                        .padding(.horizontal, -Theme.gutter)
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(w.minutes.formatted()).font(Theme.font(64, .heavy)).foregroundStyle(Theme.fg0).minimumScaleFactor(0.5)
                        Text("minutes listened").font(Theme.font(20, .bold)).foregroundStyle(Theme.fg1)
                        Text("\(w.plays) plays").font(Theme.body).foregroundStyle(Theme.accent)
                        if w.pcMinutes > 0 {
                            Text("\(w.phoneMinutes.formatted()) min on your phone, \(w.pcMinutes.formatted()) min on your PC")
                                .font(Theme.caption).foregroundStyle(Theme.fg2)
                        }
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
                        ForEach(Array(w.topArtists.enumerated()), id: \.offset) { i, a in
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
