import Foundation
import ActivityKit
import AppIntents

// Shared by the app and its Live Activity extension: what the Dynamic Island shows and what its buttons do.

struct ChadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var title: String
        var artist: String
        /** PlayMode raw value: normal, slowed, speed */
        var mode: String
        var playing: Bool
        /** the song's glow colour, 0…255 */
        var tint: [Double]
        /** a tiny JPEG of the cover (a Live Activity may carry 4 KB in all) */
        var art: Data?
    }
}

/** the app sets this at launch; the buttons of the island call it in the app's process */
@MainActor
enum LiveModeBridge {
    static var handler: ((String) -> Void)?
}

/** a button in the Dynamic Island or on the lock screen: switch the mode ("normal", "slowed", "speed") or "toggle" play */
struct LiveActionIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Chad Audio"
    static var openAppWhenRun: Bool = false
    static var isDiscoverable: Bool = false

    @Parameter(title: "Action")
    var action: String

    init() { action = "normal" }
    init(_ action: String) { self.action = action }

    func perform() async throws -> some IntentResult {
        let a = action
        await MainActor.run { LiveModeBridge.handler?(a) }
        return .result()
    }
}
