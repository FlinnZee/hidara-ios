import SwiftUI

/// Languages lyrics can be translated into, as on desktop: code to name.
let lyricLanguages: [(String, String)] = [
    ("en", "English"), ("si", "Sinhala"), ("ta", "Tamil"), ("hi", "Hindi"), ("es", "Spanish"), ("fr", "French"), ("de", "German"),
    ("ja", "Japanese"), ("ko", "Korean"), ("pt", "Portuguese"), ("ru", "Russian"), ("ar", "Arabic"), ("zh-CN", "Chinese"),
]

/// The language translations go into: the chosen one when it's on the list, else English.
@MainActor
func translateTarget() -> String {
    let chosen = AppSettings.shared.lyricsLanguage
    if lyricLanguages.contains(where: { $0.0 == chosen }) { return chosen }
    return lyricLanguages.first { $0.0.split(separator: "-").first.map(String.init) == chosen }?.0 ?? "en"
}

/// What goes under each line: the romanisation and the translation, each when it's turned on
/// and has something to say.
@MainActor
func lyricExtras(_ song: Song, _ lyrics: Lyrics?) async -> [String?] {
    let settings = AppSettings.shared
    let lines = lyrics?.lines ?? []
    let translate = settings.lyricsTranslate, romanise = settings.lyricsRomanise
    guard !lines.isEmpty, translate || romanise else { return [] }
    let found = await LyricsTranslator.shared.extras(key: "\(song.id):\(lyrics?.source ?? "")", lines: lines, to: translateTarget())
    return lines.indices.map { i in
        var parts: [String] = []
        if romanise {
            // Offline, romanising still works on the phone itself
            let latin = found != nil ? (found?.romanised[safe: i] ?? nil)
                : (LyricsTranslator.needsRomanising(lines[i]) ? LyricsTranslator.offline(lines[i]) : nil)
            if let latin { parts.append(latin) }
        }
        if translate, let translated = found?.translated[safe: i] ?? nil { parts.append(translated) }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

struct QueueView: View {
    var body: some View {
        let player = Player.shared
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Up next").font(Theme.font(20, .bold)).foregroundStyle(.white)
                Spacer()
                GlassGroup(spacing: 8) {
                    HStack(spacing: 8) {
                        GlassIcon(systemName: "shuffle", size: 36, tint: player.shuffled ? Theme.accent.opacity(0.6) : nil) { player.toggleShuffle() }
                        GlassIcon(systemName: player.repeatMode == .one ? "repeat.1" : "repeat", size: 36,
                                  tint: player.repeatMode != .off ? Theme.accent.opacity(0.6) : nil) { player.cycleRepeat() }
                    }
                }
            }
            List {
                ForEach(Array(player.upNext.enumerated()), id: \.offset) { offset, song in
                    HStack(spacing: 12) {
                        Artwork(url: song.thumbnail, cornerRadius: 5).frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(song.title).font(Theme.font(15, .semibold)).foregroundStyle(.white).lineLimit(1)
                            Text(song.artistLine).font(Theme.font(13)).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { player.jump(to: player.index + 1 + offset) }
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                    .listRowSeparator(.hidden)
                }
                .onMove { from, to in player.moveInQueue(from: from, to: to) }
                .onDelete { set in set.sorted(by: >).forEach { player.removeFromQueue(at: player.index + 1 + $0) } }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.editMode, .constant(.inactive))
        }
    }
}

/// Translate, romanise, share: the lyrics' own options, from the button over them.
struct LyricsOptionsSheet: View {
    let onShare: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        @Bindable var settings = AppSettings.shared
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $settings.lyricsTranslate) {
                        Label { Text("Translate") } icon: { Image(systemName: "translate").foregroundStyle(Color(hex: 0x0A84FF)) }
                    }
                    Picker(selection: Binding(get: { translateTarget() }, set: { settings.lyricsLanguage = $0; settings.lyricsTranslate = true })) {
                        ForEach(lyricLanguages, id: \.0) { Text($0.1).tag($0.0) }
                    } label: {
                        Label { Text("Translate into") } icon: { Image(systemName: "globe").foregroundStyle(Color(hex: 0x30B0C7)) }
                    }
                } footer: {
                    Text("A translation under each line, when the song is in another language.")
                }
                Section {
                    Toggle(isOn: $settings.lyricsRomanise) {
                        Label { Text("Romanise") } icon: { Image(systemName: "textformat.abc").foregroundStyle(Color(hex: 0xFF9F0A)) }
                    }
                } footer: {
                    Text("Lines in other scripts also in Latin letters, to sing along.")
                }
                Section {
                    Button {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: onShare)
                    } label: {
                        Label { Text("Share lyrics").foregroundStyle(Theme.fg0) } icon: {
                            Image(systemName: "square.and.arrow.up").foregroundStyle(Color(hex: 0xFF375F))
                        }
                    }
                } footer: {
                    Text("Pick lines and share them as a picture. Or hold a line.")
                }
            }
            .navigationTitle("Lyrics")
            .navigationBarTitleDisplayMode(.inline)
            .tint(Theme.accent)
        }
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
    }
}

/// Where the lyrics come from, and a nudge when they run early or late.
struct LyricsSourceSheet: View {
    let song: Song
    let current: String?
    let offsetMs: Int
    let onLyrics: (Lyrics) -> Void
    let onOffset: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var shownOffset = 0
    @State private var missing: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Timing") {
                    HStack {
                        Text("Timing \(String(format: "%+.2f", Double(shownOffset) / 1000)) s").monospacedDigit()
                        Spacer()
                        Button("Earlier") { nudge(-250) }.buttonStyle(.borderless)
                        Button("Later") { nudge(250) }.buttonStyle(.borderless).padding(.leading, 12)
                    }
                }
                Section {
                    Button {
                        Task {
                            let preference = LyricsSource(rawValue: AppSettings.shared.lyricsSource) ?? .auto
                            onLyrics(await LyricsService.shared.get(song, preference: preference, refresh: true).lyrics)
                        }
                        dismiss()
                    } label: {
                        Label { Text("Search again").foregroundStyle(Theme.fg0) } icon: {
                            Image(systemName: "arrow.clockwise").foregroundStyle(Color(hex: 0x0A84FF))
                        }
                    }
                    ForEach(LyricsSource.allCases.filter { $0 != .auto }) { source in
                        Button {
                            Task {
                                let found = await LyricsService.shared.from(song, source: source)
                                if found == .none {
                                    missing = "\(source.label) has no lyrics for this song"
                                } else {
                                    onLyrics(found)
                                    dismiss()
                                }
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.label).foregroundStyle(Theme.fg0)
                                    Text(source.timing).font(Theme.caption).foregroundStyle(Theme.fg2)
                                }
                                Spacer()
                                if current == source.rawValue { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                            }
                        }
                    }
                } header: {
                    Text("Get them from")
                } footer: {
                    Text(missing ?? "Auto asks every source at once and keeps the best timing it finds: word by word first, then line by line.")
                        .foregroundStyle(missing == nil ? Theme.fg2 : Theme.danger)
                }
            }
            .navigationTitle("Lyrics source")
            .navigationBarTitleDisplayMode(.inline)
            .tint(Theme.accent)
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
        .onAppear { shownOffset = offsetMs }
    }

    private func nudge(_ by: Int) {
        shownOffset += by
        onOffset(shownOffset)
    }
}

extension LyricsSource {
    var timing: String {
        switch self {
        case .betterlyrics, .lyricsplus, .simpmusic, .unison: return "Timed word by word"
        case .youtube: return "Words only, no timing"
        default: return "Timed line by line"
        }
    }
}

/// Pick up to four lines and share them as a picture: the cover's colours, the lines big, the
/// song under them. Opens with `start` picked.
struct LyricShareSheet: View {
    let song: Song
    let lyrics: Lyrics?
    let extras: [String?]
    let start: Int
    @Environment(\.dismiss) private var dismiss
    @State private var picked: Set<Int> = []
    @State private var withExtras = true
    @State private var cover: UIImage?

    private static let most = 4

    var body: some View {
        let lines = lyrics?.lines ?? []
        let chosen = picked.sorted().compactMap { i -> (String, String?)? in
            guard lines.indices.contains(i) else { return nil }
            return (lines[i], withExtras ? (extras[safe: i] ?? nil) : nil)
        }
        let hasExtras = picked.contains { (extras[safe: $0] ?? nil) != nil }
        NavigationStack {
            VStack(spacing: 12) {
                Text("Pick up to four lines").font(Theme.caption).foregroundStyle(Theme.fg2)
                ZStack {
                    if !chosen.isEmpty {
                        LyricCard(song: song, lines: chosen, cover: cover)
                            .frame(width: 1080, height: 1350)
                            .scaleEffect(230 / 1350)
                            .frame(width: 184, height: 230)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .frame(height: 230)
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(lines.enumerated()), id: \.offset) { i, line in
                            if !line.trimmed.isEmpty {
                                let on = picked.contains(i)
                                Button {
                                    if on { picked.remove(i) } else if picked.count < Self.most { picked.insert(i) }
                                } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20)).foregroundStyle(on ? Theme.accent : Theme.bg3)
                                        Text(line).font(Theme.font(16, on ? .bold : .medium)).foregroundStyle(on ? Theme.fg0 : Theme.fg1)
                                    }
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparator(.hidden)
                                .id(i)
                            }
                        }
                    }
                    .listStyle(.plain)
                    .onAppear { if start >= 0 { proxy.scrollTo(start, anchor: .center) } }
                }
                if hasExtras {
                    Toggle("Include translation", isOn: $withExtras).tint(Theme.accent).padding(.horizontal, 20)
                }
                Button {
                    if let image = LyricCard(song: song, lines: chosen, cover: cover).render() {
                        dismiss()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { presentShare([image, "\(song.title) · \(song.artistLine)"]) }
                    }
                } label: {
                    Text("Share").font(Theme.font(17, .bold)).foregroundStyle(chosen.isEmpty ? Theme.fg2 : .black)
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(chosen.isEmpty ? Theme.bg1 : .white, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(chosen.isEmpty)
                .padding(.horizontal, 16).padding(.bottom, 8)
            }
            .navigationTitle("Share lyrics")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
        .task {
            if lines.indices.contains(start), !lines[start].trimmed.isEmpty { picked = [start] }
            if let url = song.thumbURL { cover = await ImageCache.shared.image(for: url) }
        }
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The lyric card: the cover blown up and blurred under a dark wash, the song along the top,
/// the lines as big as they fit, signed at the bottom.
struct LyricCard: View {
    let song: Song
    let lines: [(String, String?)]
    var cover: UIImage? = nil

    var body: some View {
        let count = lines.reduce(0) { $0 + $1.0.count + ($1.1?.count ?? 0) / 2 }
        let size: CGFloat = count > 220 ? 48 : count > 150 ? 58 : count > 90 ? 70 : 84
        ZStack {
            Color(red: 12 / 255, green: 12 / 255, blue: 16 / 255)
            if let cover {
                Image(uiImage: cover).resizable().scaledToFill().frame(width: 1080, height: 1350).blur(radius: 90).clipped()
            }
            LinearGradient(colors: [.black.opacity(0.4), .black.opacity(0.6), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 32) {
                    if let cover {
                        Image(uiImage: cover).resizable().scaledToFill().frame(width: 150, height: 150)
                            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(song.title).font(Theme.font(46, .heavy)).lineLimit(1)
                        Text(song.artistLine).font(Theme.font(38, .medium)).opacity(0.7).lineLimit(1)
                    }
                }
                Spacer(minLength: 40)
                VStack(alignment: .leading, spacing: 34) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(line.0).font(Theme.font(size, .heavy)).tracking(-size * 0.015).fixedSize(horizontal: false, vertical: true)
                            if let extra = line.1 {
                                Text(extra).font(Theme.font(size * 0.46, .semibold)).opacity(0.7).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                Spacer(minLength: 40)
                Text("hidara").font(.custom("Unbounded", size: 34)).opacity(0.6)
            }
            .foregroundStyle(.white)
            .padding(96)
            .frame(width: 1080, height: 1350, alignment: .topLeading)
        }
        .frame(width: 1080, height: 1350)
        .clipped()
    }

    @MainActor
    func render() -> UIImage? {
        let renderer = ImageRenderer(content: self)
        renderer.scale = 1
        return renderer.uiImage
    }
}

/// The system share sheet, from wherever the person is.
@MainActor
func presentShare(_ items: [Any]) {
    guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
          var top = scene.windows.first(where: \.isKeyWindow)?.rootViewController else { return }
    while let presented = top.presentedViewController { top = presented }
    top.present(UIActivityViewController(activityItems: items, applicationActivities: nil), animated: true)
}
