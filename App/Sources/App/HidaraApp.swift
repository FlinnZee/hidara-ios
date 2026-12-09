import CoreText
import SwiftUI

@main
struct HidaraApp: App {
    init() {
        _ = Player.shared
        _ = Cloud.shared
        // Large titles in Figtree ExtraBold, like the Android app's page titles
        let wght = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
        let descriptor = UIFontDescriptor(fontAttributes: [.family: "Figtree", wght: [0x7767_6874: 800]])
        let appearance = UINavigationBar.appearance()
        appearance.largeTitleTextAttributes = [.font: UIFont(descriptor: descriptor, size: 34)]
        appearance.titleTextAttributes = [.font: UIFont(descriptor: UIFontDescriptor(fontAttributes: [.family: "Figtree", wght: [0x7767_6874: 700]]), size: 17)]
    }

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
