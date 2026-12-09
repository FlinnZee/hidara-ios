import SwiftUI

@MainActor
@Observable
final class HomeModel {
    enum State { case loading, ready([Shelf]), failed(String) }
    var state: State = .loading

    func load(force: Bool = false) async {
        if case .ready = state, !force { return }
        if case .ready = state {} else { state = .loading }
        do {
            state = .ready(try await YouTubeMusic.shared.home())
        } catch {
            if case .ready = state { return }
            state = .failed(error.localizedDescription)
        }
    }
}

struct HomeView: View {
    @Environment(Router.self) private var router
    @State private var model = HomeModel()

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        let word: String
        switch hour {
        case 5...11: word = "Good morning"
        case 12...16: word = "Good afternoon"
        case 17...21: word = "Good evening"
        default: word = "Good night"
        }
        if let first = Cloud.shared.profile?.name.split(separator: " ").first, first.count <= 10 { return "\(word), \(first)" }
        return word
    }

    var body: some View {
        let recent = Library.shared.recent(limit: 20)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        HidaraMark().frame(width: 15, height: 15)
                        Text("hidara").font(Theme.wordmark).scaleEffect(0.62, anchor: .leading).foregroundStyle(Theme.fg2)
                    }
                    Text(greeting).font(Theme.largeTitle).foregroundStyle(Theme.fg0).lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.horizontal, Theme.gutter)

                UpdateBanner()
                HandoffCard()
                MixesRow()
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: "Recently played") { router.open(.history) }
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(alignment: .top, spacing: 12) {
                                ForEach(recent) { song in
                                    ItemCard(item: .song(song), width: 140) {
                                        Player.shared.play(recent, from: recent.firstIndex(of: song) ?? 0)
                                    }
                                }
                            }
                            .padding(.horizontal, Theme.gutter)
                        }
                    }
                }

                switch model.state {
                case .loading:
                    LoadingRows()
                case .failed(let message):
                    MessageView(title: "Home didn't load", message: message, action: ("Try again", { Task { await model.load(force: true) } }))
                case .ready(let shelves):
                    if shelves.isEmpty && recent.isEmpty {
                        MessageView(title: "Nothing played yet", message: "Play a few songs and hidara starts building mixes from what you like.",
                                    action: ("Search music", { router.tab = .search }))
                    }
                    ForEach(Array(shelves.enumerated()), id: \.offset) { _, shelf in
                        let songs = shelf.items.filter { $0.song != nil }.count
                        if songs * 2 > shelf.items.count && shelf.items.count >= 8 {
                            QuickPicks(shelf: shelf)
                        } else {
                            ShelfRow(shelf: shelf)
                        }
                    }
                }
            }
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .background(Theme.bg0)
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await model.load(force: true) }
        .task { await model.load() }
    }
}

/// hidara's mark: a dot inside a ring inside an open arc.
struct HidaraMark: View {
    var color: Color = Theme.accent
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                Circle().trim(from: 0.08, to: 0.92).stroke(color, style: StrokeStyle(lineWidth: s * 0.12, lineCap: .round))
                    .rotationEffect(.degrees(90))
                Circle().stroke(color, lineWidth: s * 0.1).frame(width: s * 0.52, height: s * 0.52)
                Circle().fill(color).frame(width: s * 0.2, height: s * 0.2)
            }
            .frame(width: s, height: s)
        }
    }
}
