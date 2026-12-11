import SwiftUI

/// The green of "online", the same as the system's.
let onlineGreen = Color(hex: 0x30D158)

/// A count on a row: unread messages, requests waiting.
struct Badge: View {
    let count: Int
    var body: some View {
        Text(count > 99 ? "99+" : "\(count)").font(Theme.font(12, .bold)).foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2).background(Theme.accent, in: Capsule())
    }
}

/// A round picture of someone, their initial when there's none, and a green dot when they're online.
struct Avatar: View {
    let person: Person
    var size: CGFloat = 44
    var online: Bool? = nil

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if person.isHidara {
                // hidara's own posts carry its mark: from the app itself, so it shows on old messages and offline too
                Circle().fill(Theme.accent).frame(width: size, height: size)
                    .overlay(HidaraMark(color: .white).frame(width: size * 0.52, height: size * 0.52))
            } else if person.avatarURL != nil {
                Artwork(url: person.avatarURL, cornerRadius: size / 2, placeholder: "person.fill").frame(width: size, height: size)
            } else {
                let letter = (person.name.trimmed.isEmpty ? person.handle ?? "?" : person.name).prefix(1).uppercased()
                Circle().fill(Theme.bg2).frame(width: size, height: size)
                    .overlay(Text(letter).font(Theme.font(size * 0.4, .bold)).foregroundStyle(Theme.fg1))
            }
            if online == true {
                let dot = max(size * 0.28, 10)
                Circle().fill(onlineGreen).frame(width: dot, height: dot).overlay(Circle().stroke(Theme.bg0, lineWidth: max(dot * 0.18, 2)))
            }
        }
        .frame(width: size, height: size)
    }
}

/// "Maker", "Staff" or "hidara", after a name.
struct BadgeMark: View {
    let badge: String

    private var word: String? {
        switch badge {
        case "maker": return "Maker"
        case "staff": return "Staff"
        case "official": return "hidara"
        default: return nil
        }
    }

    var body: some View {
        if let word {
            Text(word).font(Theme.font(11, .bold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                .padding(.horizontal, 7).padding(.vertical, 1.5).background(Theme.accent, in: Capsule())
        }
    }
}

/// A name with its badge, on one line.
struct NameLine: View {
    let person: Person
    var font: Font = Theme.rowTitle
    var color: Color = Theme.fg0

    var body: some View {
        HStack(spacing: 6) {
            Text(person.name).font(font).foregroundStyle(color).lineLimit(1)
            if let badge = person.badge { BadgeMark(badge: badge) }
            RoleMarks(roles: person.roleList)
            if person.isOld { OgMark() }
        }
    }
}

/// One person in a list: picture, name, a line under it, and actions at the end.
struct PersonRow<Trailing: View>: View {
    let person: Person
    var detail: String? = nil
    var online = false
    var divider = false
    let onTap: () -> Void
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Avatar(person: person, size: 42, online: online)
            VStack(alignment: .leading, spacing: 2) {
                NameLine(person: person)
                if let detail, !detail.isEmpty {
                    Text(detail).font(Theme.caption).foregroundStyle(online ? Theme.fg1 : Theme.fg2).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            trailing
        }
        .padding(.leading, 14).padding(.trailing, 10).padding(.vertical, 9)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, 68) }
        }
    }
}

extension PersonRow where Trailing == EmptyView {
    init(person: Person, detail: String? = nil, online: Bool = false, divider: Bool = false, onTap: @escaping () -> Void) {
        self.init(person: person, detail: detail, online: online, divider: divider, onTap: onTap) { EmptyView() }
    }
}

/// Rows in one rounded card, under a small heading.
struct SocialGroup<Content: View>: View {
    var header: String? = nil
    var footer: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let header {
                Text(header).font(Theme.font(13, .semibold)).foregroundStyle(Theme.fg2).textCase(.uppercase)
                    .padding(.horizontal, 30)
            }
            VStack(spacing: 0) { content }
                .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
            if let footer {
                Text(footer).font(Theme.font(12)).foregroundStyle(Theme.fg2).padding(.horizontal, 30)
            }
        }
        .padding(.bottom, 22)
    }
}

/// A row of a group: a coloured glyph, a title with a line under it, and what's at its end.
struct SocialRow<Trailing: View>: View {
    let title: String
    var icon: String? = nil
    var iconColor: Color = Theme.accent
    var subtitle: String? = nil
    var value: String? = nil
    var titleColor: Color = Theme.fg0
    var chevron = false
    var divider = true
    var onTap: (() -> Void)? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            if let icon {
                Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30).background(iconColor, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.font(16)).foregroundStyle(titleColor)
                if let subtitle { Text(subtitle).font(Theme.font(12)).foregroundStyle(Theme.fg2) }
            }
            Spacer(minLength: 8)
            if let value { Text(value).font(Theme.font(15)).foregroundStyle(Theme.fg2).lineLimit(1) }
            trailing
            if chevron { Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.fg3) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .onTapGesture { onTap?() }
        .overlay(alignment: .bottom) {
            if divider { Rectangle().fill(Theme.line).frame(height: 0.5).padding(.leading, icon == nil ? 14 : 56) }
        }
    }
}

extension SocialRow where Trailing == EmptyView {
    init(title: String, icon: String? = nil, iconColor: Color = Theme.accent, subtitle: String? = nil, value: String? = nil,
         titleColor: Color = Theme.fg0, chevron: Bool = false, divider: Bool = true, onTap: (() -> Void)? = nil) {
        self.init(title: title, icon: icon, iconColor: iconColor, subtitle: subtitle, value: value, titleColor: titleColor,
                  chevron: chevron, divider: divider, onTap: onTap) { EmptyView() }
    }
}

/// A rounded pill button: filled for the main action, quiet for the others.
struct SocialButton: View {
    let title: String
    var filled = true
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.font(14, .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize()
                .padding(.horizontal, 16).padding(.vertical, 8)
                .background(filled ? Theme.accent : Theme.bg3, in: Capsule())
        }
        .buttonStyle(PressDip())
        .opacity(enabled ? 1 : 0.4)
        .disabled(!enabled)
    }
}

/// "5 minutes ago", "yesterday": how long since a moment.
func ago(_ at: Int64) -> String {
    let seconds = max(0, Double(nowMs() - at) / 1000)
    if seconds < 60 { return "just now" }
    let format = RelativeDateTimeFormatter()
    format.unitsStyle = .full
    return format.localizedString(fromTimeInterval: -seconds).lowercased()
}

/// What a friend is up to, in a few words: the song when it's playing, else when they were last here.
func activityLine(_ presence: Presence?, lastSong: String?, lastActive: Int64?) -> String {
    if let p = presence, p.online {
        if let song = p.song { return p.playing ? "\(song.title) · \(song.artistLine)" : "Paused · \(song.title)" }
        return "Online"
    }
    let active = presence?.lastActive ?? lastActive
    if let lastSong, let active, active > 0 { return "Played \(ago(active)) · \(lastSong)" }
    if let active, active > 0 { return "Active \(ago(active))" }
    return "Offline"
}

/// A line that shows for a moment over everything: a request arrived, a code was copied.
struct NoticeBanner: ViewModifier {
    @State private var shown: Social.Notice?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let shown {
                    Text(shown.text).font(Theme.font(14, .semibold)).foregroundStyle(.white).multilineTextAlignment(.center)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .glass(Capsule(), tint: Theme.bg2.opacity(0.6))
                        .padding(.horizontal, 24).padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .onTapGesture { withAnimation(.snappy) { self.shown = nil } }
                }
            }
            .onChange(of: Social.shared.notice) { _, notice in
                guard let notice else { return }
                withAnimation(.snappy) { shown = notice }
                Task {
                    try? await Task.sleep(for: .seconds(3.2))
                    if shown == notice { withAnimation(.snappy) { shown = nil } }
                }
            }
    }
}

/// Report a person or one of their messages: a reason, a note, sent to hidara.
struct ReportSheet: View {
    let person: Person
    var messageId: String? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var reason = "spam"
    @State private var note = ""
    @State private var working = false
    @State private var error: String?

    static let reasons = [("spam", "Spam"), ("harassment", "Harassment or bullying"), ("hate", "Hate"), ("sexual", "Sexual content"),
                          ("impersonation", "Pretending to be someone"), ("self-harm", "Self-harm"), ("other", "Something else")]

    var body: some View {
        NavigationStack {
            Form {
                Picker("What's wrong", selection: $reason) {
                    ForEach(Self.reasons, id: \.0) { Text($0.1).tag($0.0) }
                }
                .pickerStyle(.inline)
                Section("Anything to add (optional)") {
                    TextField("", text: $note, axis: .vertical).lineLimit(3...6)
                        .onChange(of: note) { _, text in if text.count > 500 { note = String(text.prefix(500)) } }
                }
                if let error { Text(error).foregroundStyle(Theme.danger) }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.bg1)
            .navigationTitle(messageId != nil ? "Report this message" : "Report @\(person.handle ?? person.name)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send report") {
                        working = true
                        Task {
                            do {
                                try await Social.shared.report(person.id, reason: reason, note: note, messageId: messageId)
                                dismiss()
                                Social.shared.say("Thanks. hidara will look at it.")
                            } catch {
                                self.error = error.localizedDescription
                            }
                            working = false
                        }
                    }
                    .disabled(working)
                }
            }
            .tint(Theme.accent)
        }
        .presentationDetents([.large])
        .preferredColorScheme(.dark)
    }
}
