import SwiftUI
import UIKit

@main
struct ChadAudioApp: App {
    @StateObject private var store = AppStore()
    @Environment(\.scenePhase) private var phase

    init() {
        // bigger image cache for covers (AsyncImage uses URLSession.shared → URLCache.shared)
        URLCache.shared = URLCache(memoryCapacity: 64 * 1024 * 1024, diskCapacity: 300 * 1024 * 1024)
        let tab = UITabBarAppearance()
        tab.configureWithTransparentBackground()
        tab.backgroundEffect = UIBlurEffect(style: .systemUltraThinMaterialDark)
        tab.backgroundColor = UIColor.black.withAlphaComponent(0.35)
        tab.shadowColor = UIColor.white.withAlphaComponent(0.08) // subtle top hairline
        UITabBar.appearance().standardAppearance = tab
        UITabBar.appearance().scrollEdgeAppearance = tab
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
        }
    }
}
