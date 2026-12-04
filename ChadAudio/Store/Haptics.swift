import UIKit

/// Short vibrations for every touch (buttons, rows, tabs, sliders) plus stronger ones for key
/// actions (play/pause, like, saved). Can be switched off in Settings → Wiedergabe → Haptisches Feedback.
enum Haptics {
    /// same key as the @AppStorage toggle in Settings
    static var enabled: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notify = UINotificationFeedbackGenerator()

    /// when the last light tick fired – a light action right after a button press is skipped,
    /// so one tap never buzzes twice
    private static var lastTouch = Date.distantPast
    private static var justTouched: Bool { Date().timeIntervalSince(lastTouch) < 0.35 }

    /// any button / row / tab touch – very subtle
    static func touch() {
        guard enabled else { return }
        lastTouch = Date()
        light.impactOccurred(intensity: 0.55)
    }
    /// slider steps
    static func tick() { guard enabled else { return }; selection.selectionChanged() }
    /// beat mode of the game: a drum hit, the drop
    static func drum() { guard enabled else { return }; light.impactOccurred(intensity: 0.8) }
    static func boom() { guard enabled else { return }; heavy.impactOccurred() }
    /// play / pause
    static func tap() { guard enabled else { return }; medium.impactOccurred() }
    /// skip, add to queue, start a song
    static func soft() { guard enabled, !justTouched else { return }; light.impactOccurred() }
    /// mode, shuffle, repeat switches
    static func select() { guard enabled, !justTouched else { return }; selection.selectionChanged() }
    /// like
    static func like() { guard enabled else { return }; rigid.impactOccurred(intensity: 0.9) }
    /// saved / created
    static func success() { guard enabled else { return }; notify.notificationOccurred(.success) }
}
