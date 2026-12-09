import Observation
import SwiftUI
import UserNotifications

/// hidara's maker can pause the apps for a while (an outage, a needed update). Phones follow the
/// "android" switch of the hold, since an iPhone is a phone too.
@MainActor
@Observable
final class AppHold {
    static let shared = AppHold()
    private(set) var title = ""
    private(set) var message = ""
    private(set) var active = false

    func check() async {
        guard case let (data, status)? = try? await HTTP.get(URL(string: CloudAPI.base + "/v1/hold")!), status == 200 else { return }
        apply(JSON.parse(data).at("hold"))
    }

    func apply(_ h: JSON) {
        let now = nowMs()
        let until = h.at("until").int64 ?? 0
        let upTo = h.at("upTo").str ?? ""
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        let coversThis = upTo.isEmpty || version.compare(upTo, options: .numeric) != .orderedDescending
        active = (h.at("off").bool ?? false) && (h.at("android").bool ?? true) && (until == 0 || until > now) && coversThis
        title = h.at("title").str?.nilIfBlank ?? "hidara is resting"
        message = h.at("message").str?.nilIfBlank ?? "It'll be back soon."
    }
}

struct HoldView: View {
    var body: some View {
        VStack(spacing: 16) {
            HidaraMark().frame(width: 64, height: 64)
            Text(AppHold.shared.title).font(Theme.font(26, .heavy)).multilineTextAlignment(.center)
            Text(AppHold.shared.message).font(Theme.body).foregroundStyle(Theme.fg1).multilineTextAlignment(.center)
            Button("Check again") { Task { await AppHold.shared.check() } }
                .font(Theme.font(16, .semibold)).glassButton(prominent: true).tint(Theme.accent).padding(.top, 8)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg0)
    }
}

/// A newer hidara for iPhone, when one is released on GitHub.
@MainActor
@Observable
final class Updates {
    static let shared = Updates()
    private(set) var latest: String?
    private(set) var page: URL?

    var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }
    var available: Bool { latest.map { $0.compare(current, options: .numeric) == .orderedDescending } ?? false }

    @ObservationIgnored private var checkedAt = Date.distantPast

    /// Asks again when hidara comes back to the screen, at most every 5 minutes.
    func checkSoon() {
        guard Date().timeIntervalSince(checkedAt) > 300 else { return }
        Task { await check() }
    }

    func check() async {
        checkedAt = Date()
        guard let json = await HTTP.json(URL(string: "https://api.github.com/repos/FlinnZee/hidara-ios/releases/latest")!,
                                         headers: ["Accept": "application/vnd.github+json", "User-Agent": "hidara-ios"]),
              let tag = json.at("tag_name").str else { return }
        latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        page = json.at("html_url").str.flatMap(URL.init(string:))
    }
}

struct UpdateBanner: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        let updates = Updates.shared
        if updates.available, let latest = updates.latest {
            Button { if let page = updates.page { openURL(page) } } label: {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.app.fill").font(.system(size: 22)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("hidara \(latest) is out").font(Theme.font(16, .semibold)).foregroundStyle(Theme.fg0)
                        Text("Refresh it in SideStore or AltStore, or install the new IPA.").font(Theme.caption).foregroundStyle(Theme.fg2)
                    }
                    Spacer()
                }
                .padding(14)
                .background(Theme.bg1, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Theme.gutter)
        }
    }
}

/// Quiet banners for messages while hidara is in the background (it stays awake while music plays).
/// No sound and no vibration, so a message never interrupts the music.
enum MessageAlerts {
    static func ask() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge]) { _, _ in }
    }

    /// One notification a message: `id` is the message's, so the same one never shows twice.
    static func show(id: String, title: String, body: String, thread: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.threadIdentifier = thread
        content.sound = nil
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: thread + "|" + id, content: content, trigger: nil))
    }

    /// The chat was read (here or on another device): its notifications go.
    static func clear(_ thread: String) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { shown in
            let ids = shown.filter { $0.request.content.threadIdentifier == thread }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }
}
