import SwiftUI

@main
struct HidaraApp: App {
    var body: some Scene {
        WindowGroup {
            ZStack {
                Theme.bg0.ignoresSafeArea()
                VStack(spacing: 12) {
                    Text("hidara").font(Theme.wordmark.weight(.light)).foregroundStyle(.white)
                    Text("for iPhone").font(Theme.body).foregroundStyle(Theme.fg1)
                }
            }
            .preferredColorScheme(.dark)
            .task { _ = Player.shared; _ = Cloud.shared }
        }
    }
}
