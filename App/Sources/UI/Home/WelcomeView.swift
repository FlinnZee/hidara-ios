import SwiftUI

/// The first run: what hidara is, and who makes it.
struct WelcomeView: View {
    @State private var page = 0

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(hex: 0x2A1405), .black], startPoint: .top, endPoint: .center).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                HidaraMark().frame(width: 56, height: 56)
                if page == 0 {
                    Text("hidara").font(.custom("Unbounded", size: 44).weight(.semibold))
                    Text("Music that looks like it sounds.").font(Theme.font(26, .heavy))
                    Text("Stream anything on YouTube Music with synced lyrics, sound effects and mixes made from what you play. Free, no ads.")
                        .font(Theme.body).foregroundStyle(Theme.fg1)
                } else {
                    Text("Meet the maker").font(Theme.font(30, .heavy))
                    Text("hidara is made by NiMAA for ZynTECH, in Sri Lanka, for music lovers everywhere.")
                        .font(Theme.body).foregroundStyle(Theme.fg1)
                    Text("Already on YouTube Music? Sign in later in Settings to bring your likes and playlists.")
                        .font(Theme.caption).foregroundStyle(Theme.fg2)
                }
                Spacer()
                Button {
                    if page == 0 { page = 1 } else { AppSettings.shared.welcomed = true }
                } label: {
                    Text(page == 0 ? "Next" : "Start listening").font(Theme.font(17, .semibold)).frame(maxWidth: .infinity).padding(.vertical, 8)
                }
                .glassButton(prominent: true).tint(Theme.accent)
            }
            .padding(28)
            .animation(.easeOut(duration: 0.3), value: page)
        }
        .preferredColorScheme(.dark)
    }
}
