import SwiftUI

/// Roles hidara's admin hands out, as the app shows them. The account server decides what each may
/// do (cloudflare/account/roles.js); the app only offers what the server allows. The desktop
/// (src/shared/roles.ts) and Android (ui/social/Roles.kt) apps have the same list; change them together.
enum Roles {
    struct Info {
        let label: String
        let bg: Color
        let fg: Color
        let icon: String?
        let can: Set<String>
        var muteHours = 0
    }

    static let order = ["leader", "mod", "helper", "artist", "vip", "og"]
    static let all: [String: Info] = [
        "leader": Info(label: "Leader", bg: Color(hex: 0x4A3A10), fg: Color(hex: 0xF2C14E), icon: "crown.fill",
                       can: ["images", "links", "delete", "mute", "ban", "everyone"], muteHours: 168),
        "mod": Info(label: "Mod", bg: Color(hex: 0x12392B), fg: Color(hex: 0x4ADE80), icon: "checkmark.shield.fill",
                    can: ["images", "links", "delete", "mute"], muteHours: 24),
        "helper": Info(label: "Helper", bg: Color(hex: 0x0F3540), fg: Color(hex: 0x5AD1E6), icon: "lifepreserver.fill",
                       can: ["images", "links", "mute"], muteHours: 1),
        "artist": Info(label: "Artist", bg: Color(hex: 0x33194A), fg: Color(hex: 0xC084FC), icon: "music.mic", can: ["images", "links"]),
        "vip": Info(label: "VIP", bg: Color(hex: 0x4A1530), fg: Color(hex: 0xF472B6), icon: "diamond.fill", can: ["images"]),
        "og": Info(label: "OG", bg: .clear, fg: Theme.accent, icon: nil, can: []),
    ]

    private static let badgeRank = ["maker": 100, "official": 100, "staff": 90]
    private static let roleRank = ["leader": 50, "mod": 40, "helper": 20, "artist": 20, "vip": 15, "og": 10]

    static func known(_ roles: [String]) -> [String] { order.filter(roles.contains) }

    static func rank(_ badge: String?, _ roles: [String]) -> Int {
        max(badgeRank[badge ?? ""] ?? 0, known(roles).map { roleRank[$0] ?? 0 }.max() ?? 0)
    }

    /** Whether someone's badge or roles let them do something: "images", "links", "delete", "mute", "ban". */
    static func can(_ badge: String?, _ roles: [String], _ what: String) -> Bool {
        badgeRank[badge ?? ""] != nil || known(roles).contains { all[$0]?.can.contains(what) == true }
    }

    static func muteLimit(_ badge: String?, _ roles: [String]) -> Int {
        badgeRank[badge ?? ""] != nil ? 24 * 30 : known(roles).map { all[$0]?.muteHours ?? 0 }.max() ?? 0
    }

    /// Only on people who rank lower, never on hidara's own.
    static func outranks(_ myBadge: String?, _ myRoles: [String], _ theirBadge: String?, _ theirRoles: [String]) -> Bool {
        badgeRank[theirBadge ?? ""] == nil && rank(myBadge, myRoles) > rank(theirBadge, theirRoles)
    }
}

/// Each role someone holds, as its own badge after their name (OG shows through OgMark).
struct RoleMarks: View {
    let roles: [String]

    var body: some View {
        ForEach(Roles.known(roles).filter { $0 != "og" }, id: \.self) { id in
            if let info = Roles.all[id] {
                HStack(spacing: 3) {
                    if let icon = info.icon { Image(systemName: icon).font(.system(size: 9, weight: .bold)) }
                    Text(info.label).font(Theme.font(11, .bold)).lineLimit(1)
                }
                .fixedSize()
                .foregroundStyle(info.fg)
                .padding(.horizontal, 7).padding(.vertical, 1.5)
                .background(info.bg, in: Capsule())
                .accessibilityLabel("\(info.label) in the hidara community")
            }
        }
    }
}

/// Roles seen in what the server sent, for chats kept on this phone from before it said so.
enum RolesSeen {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var map: [String: [String]] =
        (UserDefaults.standard.dictionary(forKey: "social.roles") as? [String: [String]]) ?? [:]

    static func note(_ id: String, _ roles: [String]) {
        lock.lock()
        defer { lock.unlock() }
        guard map[id] ?? [] != roles else { return }
        if roles.isEmpty { map[id] = nil } else { map[id] = roles }
        UserDefaults.standard.set(map, forKey: "social.roles")
    }

    static func of(_ id: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return map[id] ?? []
    }
}
