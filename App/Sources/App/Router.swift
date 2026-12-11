import Observation
import SwiftUI

enum AppTab: Hashable { case home, explore, search, library, friends, ranks }
enum NowPlayingMode: Hashable { case cover, lyrics, queue }

/// Where the person is: the tab, each tab's page stack, and Now Playing.
@MainActor
@Observable
final class Router {
    var tab: AppTab = .home
    var home: [Route] = []
    var explore: [Route] = []
    var friends: [Route] = []
    var search: [Route] = []
    var library: [Route] = []
    var ranks: [Route] = []
    var nowPlaying = false
    var mode: NowPlayingMode = .cover
    var soundOpen = false
    var searchText = ""
    /// Set to run a search from outside the search field (demo routes, "Search music").
    var pendingSearch: String?

    /// A chat or a Jam's room is open: the tab bar is away and the page has the whole screen.
    var inRoom: Bool {
        let path: [Route]
        switch tab {
        case .home: path = home
        case .explore: path = explore
        case .friends: path = friends
        case .search: path = search
        case .library: path = library
        case .ranks: path = ranks
        }
        if case .chat = path.last { return true }
        return path.last == .jam
    }

    /// Opens a page on the current tab (and closes Now Playing first, when it's open).
    func open(_ route: Route) {
        nowPlaying = false
        switch tab {
        case .home: home.append(route)
        case .explore: explore.append(route)
        case .friends: friends.append(route)
        case .search: search.append(route)
        case .library: library.append(route)
        case .ranks: ranks.append(route)
        }
    }
}
