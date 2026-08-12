import Foundation

/// Keyboard speed stepping: predictable 0.1× increments, clamped to the
/// supported 0.5×–4.0× range, never wrapping. Values are snapped to two
/// decimals so repeated stepping can't accumulate floating-point drift.
public enum PlaybackSpeed {
    public static let minimum = 0.5
    public static let maximum = 4.0
    public static let step = 0.1

    public static func increased(from speed: Double) -> Double {
        clamp(snap(speed + step))
    }

    public static func decreased(from speed: Double) -> Double {
        clamp(snap(speed - step))
    }

    public static func clamp(_ speed: Double) -> Double {
        min(maximum, max(minimum, speed))
    }

    private static func snap(_ speed: Double) -> Double {
        (speed * 100).rounded() / 100
    }
}
