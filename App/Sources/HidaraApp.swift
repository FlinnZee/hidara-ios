import SwiftUI

@main
struct HidaraApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
                .preferredColorScheme(.dark)
        }
    }
}

struct RootView: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.09, green: 0.07, blue: 0.17), .black],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 12) {
                Text("hidara")
                    .font(.custom("Unbounded", size: 44).weight(.light))
                    .foregroundStyle(.white)
                Text("for iPhone")
                    .font(.custom("Figtree", size: 17))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }
}
