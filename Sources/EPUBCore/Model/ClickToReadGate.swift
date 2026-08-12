import Foundation

/// Two-click read confirmation: a single click can never move the playback
/// position. The first click marks a sentence as the *pending* selection
/// (ephemeral UI state — never persisted, never affecting playback); only a
/// second click on the same sentence, within the timeout, confirms it as the
/// new reading position. Clicking anywhere else re-pends instead.
public enum ClickToReadGate {
    public static let defaultTimeout: TimeInterval = 10

    public struct Outcome: Sendable, Equatable {
        /// The pending selection after this click (nil when confirmed).
        public var pending: TextPosition?
        /// True when this click confirmed the pending sentence: the caller
        /// should now move the cursor and begin reading there.
        public var confirmed: Bool
    }

    public static func handleClick(
        on position: TextPosition,
        pending: TextPosition?,
        pendingAge: TimeInterval,
        timeout: TimeInterval = defaultTimeout
    ) -> Outcome {
        if let pending, pending == position, pendingAge >= 0, pendingAge <= timeout {
            return Outcome(pending: nil, confirmed: true)
        }
        // First click, a different sentence, or an expired pending selection:
        // (re)select without touching playback.
        return Outcome(pending: position, confirmed: false)
    }
}
