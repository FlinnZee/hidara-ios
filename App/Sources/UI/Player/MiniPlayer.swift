import AVKit
import SwiftUI

/// The player pill above the tab bar: cover, title, play and next. A tap opens Now Playing.
struct MiniPlayer: View {
    @Environment(Router.self) private var router
    var inAccessory = false

    var body: some View {
        let player = Player.shared
        HStack(spacing: 10) {
            if let song = player.current {
                Artwork(url: song.thumbnail, cornerRadius: 6).frame(width: 36, height: 36)
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.fg0).lineLimit(1)
                    Text(player.error ?? song.artistLine).font(Theme.font(12)).foregroundStyle(player.error == nil ? Theme.fg1 : Theme.danger).lineLimit(1)
                }
                Spacer(minLength: 4)
                Group {
                    if player.isLoading && player.isPlaying {
                        ProgressView().tint(Theme.fg0).frame(width: 36, height: 36)
                    } else {
                        Button { player.toggle() } label: {
                            Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 20)).frame(width: 36, height: 36)
                        }
                    }
                    Button { player.next() } label: { Image(systemName: "forward.fill").font(.system(size: 17)).frame(width: 36, height: 36) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.fg0)
            } else {
                HidaraMark(color: Theme.fg2).frame(width: 18, height: 18).padding(.leading, 6)
                Text("Not playing").font(Theme.font(15, .medium)).foregroundStyle(Theme.fg2)
                Spacer()
            }
        }
        .padding(.leading, inAccessory ? 8 : 10)
        .padding(.trailing, 8)
        .frame(height: inAccessory ? nil : 56)
        .contentShape(Rectangle())
        .onTapGesture { if player.current != nil { router.nowPlaying = true } }
    }
}

/// AirPlay and Bluetooth output picker.
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(Theme.accent)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
