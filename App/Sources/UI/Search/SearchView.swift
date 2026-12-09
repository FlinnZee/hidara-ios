import SwiftUI

@MainActor
@Observable
final class SearchModel {
    var filter: SearchFilter = .all
    var page: SearchPage?
    var loading = false
    var error: String?
    var suggestions = Suggestions()
    var submitted = ""

    func run(_ query: String) async {
        let q = query.trimmed
        guard !q.isEmpty else { return }
        submitted = q
        loading = true
        error = nil
        Library.shared.searched(q)
        do {
            let result = try await YouTubeMusic.shared.search(q, filter: filter)
            guard submitted == q else { return }
            page = result
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }

    func suggest(_ text: String) async {
        guard !text.trimmed.isEmpty else { suggestions = Suggestions(); return }
        try? await Task.sleep(for: .milliseconds(180))
        guard !Task.isCancelled else { return }
        if let s = try? await YouTubeMusic.shared.suggestions(text) { suggestions = s }
    }
}

struct SearchView: View {
    @Environment(Router.self) private var router
    @State private var model = SearchModel()
    @State private var showingResults = false

    var body: some View {
        @Bindable var router = router
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if showingResults {
                    results
                } else if !router.searchText.trimmed.isEmpty {
                    suggestionList
                } else {
                    recent
                }
            }
            .padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.immediately)
        .background(Theme.bg0)
        .navigationTitle("Search")
        .searchable(text: $router.searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs, artists, albums")
        .onSubmit(of: .search) { submit(router.searchText) }
        .onChange(of: router.searchText) { _, text in
            if text.trimmed.isEmpty { showingResults = false }
            else if text.trimmed != model.submitted { showingResults = false }
        }
        .task(id: router.searchText) { await model.suggest(router.searchText) }
        .task(id: router.pendingSearch) {
            if let q = router.pendingSearch {
                router.searchText = q
                router.pendingSearch = nil
                submit(q)
            }
        }
    }

    private func submit(_ text: String) {
        guard !text.trimmed.isEmpty else { return }
        showingResults = true
        Task { await model.run(text) }
    }

    @ViewBuilder private var recent: some View {
        let searches = Library.shared.recentSearches
        if searches.isEmpty {
            MessageView(title: "Find something to play", message: "Search songs, artists, albums and playlists from YouTube Music.")
                .padding(.top, 24)
        } else {
            HStack {
                Text("Recent searches").font(Theme.headline)
                Spacer()
                Button("Clear") { Library.shared.recentSearches.removeAll(); Library.shared.save() }
                    .font(Theme.font(15, .medium)).foregroundStyle(Theme.accent)
            }
            .padding(.horizontal, Theme.gutter).padding(.vertical, 12)
            ForEach(searches, id: \.self) { q in
                Button { router.searchText = q; submit(q) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(Theme.fg2)
                        Text(q).font(Theme.font(17)).foregroundStyle(Theme.fg0)
                        Spacer()
                    }
                    .padding(.horizontal, Theme.gutter).padding(.vertical, 11).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var suggestionList: some View {
        ForEach(model.suggestions.texts, id: \.self) { text in
            Button { router.searchText = text; submit(text) } label: {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass").foregroundStyle(Theme.fg2)
                    Text(text).font(Theme.font(17)).foregroundStyle(Theme.fg0).lineLimit(1)
                    Spacer()
                    Image(systemName: "arrow.up.left").font(.system(size: 13)).foregroundStyle(Theme.fg3)
                }
                .padding(.horizontal, Theme.gutter).padding(.vertical, 11).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        if !model.suggestions.items.isEmpty {
            Divider().overlay(Theme.line).padding(.vertical, 6).padding(.leading, Theme.gutter)
            ForEach(model.suggestions.items) { item in
                if let song = item.song {
                    SongRow(song: song) { Player.shared.play([song]) }
                } else {
                    ItemRow(item: item) { openItem(item, router: router) }
                }
            }
        }
    }

    @ViewBuilder private var results: some View {
        filters.padding(.vertical, 10)
        if model.loading && model.page == nil {
            ProgressView().tint(Theme.fg2).frame(maxWidth: .infinity).padding(.top, 40)
        } else if let error = model.error {
            MessageView(title: "Search didn't work", message: error, action: ("Try again", { submit(router.searchText) }))
        } else if let page = model.page {
            if page.top == nil && page.shelves.isEmpty {
                MessageView(title: "No results", message: "Nothing matched \u{201C}\(model.submitted)\u{201D}. Try fewer words, or check the spelling.")
            }
            if let top = page.top {
                TopResult(item: top).padding(.horizontal, Theme.gutter).padding(.bottom, 18)
            }
            ForEach(Array(page.shelves.enumerated()), id: \.offset) { _, shelf in
                if !shelf.title.isEmpty && model.filter == .all {
                    Text(shelf.title).font(Theme.headline).padding(.horizontal, Theme.gutter).padding(.top, 14).padding(.bottom, 6)
                }
                ForEach(shelf.items) { item in
                    if let song = item.song {
                        SongRow(song: song) { openItem(item, in: shelf.items, router: router) }
                    } else {
                        ItemRow(item: item) { openItem(item, router: router) }
                    }
                }
            }
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(SearchFilter.allCases) { f in
                        let on = model.filter == f
                        Button {
                            model.filter = f
                            Task { await model.run(model.submitted) }
                        } label: {
                            Text(f.rawValue).font(Theme.font(14, .semibold)).foregroundStyle(on ? .black : Theme.fg0)
                                .padding(.horizontal, 14).padding(.vertical, 8)
                        }
                        .buttonStyle(.plain)
                        .glass(Capsule(), tint: on ? Theme.accent : nil, interactive: true)
                    }
                }
                .padding(.horizontal, Theme.gutter)
            }
        }
    }
}

/// The first answer, given room: a big cover and a play button.
struct TopResult: View {
    let item: MusicItem
    @Environment(Router.self) private var router

    var body: some View {
        Button { openItem(item, router: router) } label: {
            HStack(spacing: 14) {
                Artwork(url: item.thumbnail, cornerRadius: item.isArtist ? 44 : 10).frame(width: 88, height: 88)
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.title).font(Theme.font(20, .bold)).foregroundStyle(Theme.fg0).lineLimit(2)
                    Text(item.subtitle).font(Theme.caption).foregroundStyle(Theme.fg1).lineLimit(1)
                }
                Spacer()
                if item.song != nil {
                    Image(systemName: "play.fill").font(.system(size: 18)).foregroundStyle(.black)
                        .frame(width: 44, height: 44).background(Theme.accent, in: Circle())
                }
            }
            .padding(14)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}
