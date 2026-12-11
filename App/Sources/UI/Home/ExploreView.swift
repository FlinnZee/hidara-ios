import SwiftUI

struct ExploreView: View {
    var body: some View {
        ScrollView {
            ExploreContent()
                .padding(.vertical, 8)
                .padding(.bottom, 24)
        }
        .background(Theme.bg0)
        .navigationTitle("Explore")
    }
}

/// What's new, moods and genres, charts: shown in Search before anything is typed (the tab bar has
/// room for five, and the leaderboard took Explore's place there).
struct ExploreContent: View {
    @Environment(Router.self) private var router
    @State private var page: ExplorePage?
    @State private var error: String?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 28) {
                if let page {
                    GlassGroup(spacing: 10) {
                        HStack(spacing: 10) {
                            ForEach(page.shortcuts) { c in
                                Button { router.open(.category(c.browseId, c.params, c.title)) } label: {
                                    Text(c.title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                                }
                                .buttonStyle(.plain)
                                .glass(RoundedRectangle(cornerRadius: 14, style: .continuous), interactive: true)
                            }
                        }
                    }
                    .padding(.horizontal, Theme.gutter)
                    if !page.moods.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            SectionHeader(title: "Moods & genres") { router.open(.moods) }
                            CategoryGrid(categories: Array(page.moods.prefix(12)))
                        }
                    }
                    ForEach(Array(page.shelves.enumerated()), id: \.offset) { _, shelf in ShelfRow(shelf: shelf) }
                } else if let error {
                    MessageView(title: "Explore didn't load", message: error, action: ("Try again", { Task { await load() } }))
                } else {
                    LoadingRows()
                }
        }
        .task { if page == nil { await load() } }
    }

    private func load() async {
        do { page = try await YouTubeMusic.shared.explore(); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Mood and genre tiles in two rows that scroll sideways, each with its own colour stripe.
struct CategoryGrid: View {
    let categories: [Category]
    @Environment(Router.self) private var router

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHGrid(rows: [GridItem(.fixed(48)), GridItem(.fixed(48))], spacing: 10) {
                ForEach(categories) { CategoryTile(category: $0) }
            }
            .padding(.horizontal, Theme.gutter)
        }
    }
}

struct CategoryTile: View {
    let category: Category
    @Environment(Router.self) private var router

    var body: some View {
        Button { router.open(.category(category.browseId, category.params, category.title)) } label: {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 2).fill(Color(hex: category.color ?? 0xFF7A45)).frame(width: 4)
                Text(category.title).font(Theme.font(14, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 10).padding(.leading, 8).padding(.trailing, 12)
            .frame(width: 170, height: 48)
            .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

struct CategoryView: View {
    let browseId: String
    let params: String?
    let title: String

    var body: some View {
        Loader(load: { try await YouTubeMusic.shared.categoryPage(browseId, params: params) }) { shelves in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(Array(shelves.enumerated()), id: \.offset) { _, shelf in
                        if shelf.items.allSatisfy({ $0.song != nil }) && shelf.items.count >= 8 { QuickPicks(shelf: shelf) } else { ShelfRow(shelf: shelf) }
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .navigationTitle(title)
    }
}

struct MoodsView: View {
    var body: some View {
        Loader(load: { try await YouTubeMusic.shared.moodsAndGenres() }) { groups in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(Array(groups.enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.0).font(Theme.headline).padding(.horizontal, Theme.gutter)
                            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                                ForEach(group.1) { c in CategoryTile(category: c).frame(maxWidth: .infinity) }
                            }
                            .padding(.horizontal, Theme.gutter)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
        }
        .navigationTitle("Moods & genres")
    }
}
