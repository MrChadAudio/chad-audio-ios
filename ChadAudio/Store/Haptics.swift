import UIKit

/// Short vibrations for taps (play/pause, skip, like, modes …) – makes the app feel more solid.
/// Can be switched off in Settings → Wiedergabe → Haptisches Feedback.
enum Haptics {
    /// same key as the @AppStorage toggle in Settings
    static var enabled: Bool { UserDefaults.standard.object(forKey: "haptics") as? Bool ?? true }

    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let selection = UISelectionFeedbackGenerator()
    private static let notify = UINotificationFeedbackGenerator()

    /// play / pause
    static func tap() { guard enabled else { return }; medium.impactOccurred() }
    /// skip, add to queue
    static func soft() { guard enabled else { return }; light.impactOccurred() }
    /// mode, shuffle, repeat switches
    static func select() { guard enabled else { return }; selection.selectionChanged() }
    /// like
    static func like() { guard enabled else { return }; rigid.impactOccurred(intensity: 0.9) }
    /// saved / created
    static func success() { guard enabled else { return }; notify.notificationOccurred(.success) }
}
