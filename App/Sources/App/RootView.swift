import SwiftUI

struct RootView: View {
    @State private var router = Router()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                NavigationStack(path: $router.home) { HomeView().withRoutes() }
            }
            Tab("Friends", systemImage: "person.2.fill", value: AppTab.friends) {
                NavigationStack(path: $router.friends) { FriendsView().withRoutes() }
            }
            .badge(Social.shared.totalUnread)
            // The leaderboard in its own place, not inside Friends
            Tab("Ranks", systemImage: "trophy.fill", value: AppTab.ranks) {
                NavigationStack(path: $router.ranks) { BoardsView().withRoutes() }
            }
            Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                NavigationStack(path: $router.library) { LibraryView().withRoutes() }
            }
            Tab(value: AppTab.search, role: .search) {
                NavigationStack(path: $router.search) { SearchView().withRoutes() }
            }
        }
        .tint(Theme.accent)
        .modifier(PlayerAccessory())
        .sheet(isPresented: $router.nowPlaying) {
            NowPlayingView()
                .presentationDragIndicator(.hidden)
                .presentationBackground(.black)
        }
        .modifier(NoticeBanner())
        .modifier(MilestoneCelebration())
        .modifier(RankCelebration())
        .environment(router)
        .preferredColorScheme(.dark)
        .onChange(of: phase) { _, now in
            if now == .active {
                Cloud.shared.resumed()
                Handoff.shared.check(playingHere: Player.shared.isPlaying)
                Social.shared.connect()
                Updates.shared.checkSoon()
                Task { await YouTubeAccount.shared.sync() }
            }
            if now == .background {
                if !Player.shared.isPlaying { Player.shared.restSoon() }
                Player.shared.saveListen()
                Player.shared.saveQueue()
                Library.shared.save()
                Social.shared.flush()
            }
        }
        .overlay { if AppHold.shared.active { HoldView().ignoresSafeArea() } }
        // A newer version on the website: nothing else until it's updated (never in screenshots for CI)
        .overlay { if Updates.shared.available && UserDefaults.standard.string(forKey: "screen") == nil { UpdateGate() } }
        .fullScreenCover(isPresented: Binding(get: { !AppSettings.shared.welcomed && UserDefaults.standard.string(forKey: "screen") == nil },
                                              set: { if !$0 { AppSettings.shared.welcomed = true } })) { WelcomeView() }
        .task {
            await AppHold.shared.check()
            await Updates.shared.check()
            JamDriver.shared.watch()
            Social.shared.connect()
            DemoRoute.run(router)
        }
    }
}

private extension View {
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { RouteView(route: $0) }
    }
}

/// The mini player: the tab bar's bottom accessory on iOS 26 (it rides the Liquid Glass bar and
/// shrinks into it while scrolling), a glass pill above the tab bar before that.
private struct PlayerAccessory: ViewModifier {
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory(isEnabled: Player.shared.current != nil && !router.inRoom) { MiniPlayer(inAccessory: true) }
        } else if #available(iOS 26.0, *) {
            content
                .tabBarMinimizeBehavior(.onScrollDown)
                .tabViewBottomAccessory { MiniPlayer(inAccessory: true) }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if Player.shared.current != nil, !router.inRoom {
                    MiniPlayer()
                        .glass(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .padding(.horizontal, 10)
                        .padding(.bottom, 54)
                }
            }
        }
    }
}
