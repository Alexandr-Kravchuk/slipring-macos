/// The label on the user's own screens. Never part of the picture that the call gets.
import AppKit

/// Main thread only.
final class Label {
    init(corner: Settings.Corner, monitor: String) {}

    /// Hides itself when there is nothing to say. `calm` is for a muted mic: no need to be careful.
    func show(_ headline: String, _ lines: [String], calm: Bool) {}
}
