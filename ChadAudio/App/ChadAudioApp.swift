import SwiftUI
import UIKit

@main
struct ChadAudioApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var phase

    init() {
        // bigger image cache for covers (AsyncImage uses URLSession.shared → URLCache.shared)
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        // iOS 26 brings its own floating glass tab bar; an appearance of ours would switch it off
        if #unavailable(iOS 26) {
            let tab = UITabBarAppearance()
            tab.configureWithTransparentBackground()
            tab.backgroundEffect = UIBlurEffect(style: .systemChromeMaterialDark)
            UITabBar.appearance().standardAppearance = tab
            UITabBar.appearance().scrollEdgeAppearance = tab
        }
        let nav = UINavigationBarAppearance()
        nav.configureWithTransparentBackground()
        UINavigationBar.appearance().standardAppearance = nav
        UINavigationBar.appearance().scrollEdgeAppearance = nav
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environmentObject(store.clock)
                .preferredColorScheme(.dark)
                .tint(store.accentInk)
        }
        .onChange(of: phase) { _, p in
            if p != .active { store.saveNow() }
            // a Live Activity can only be started in front: try again when the app comes back
            if p == .active { store.nowPlaying.update() }
        }
    }
}
