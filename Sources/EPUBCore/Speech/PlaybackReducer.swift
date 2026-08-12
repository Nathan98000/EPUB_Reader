import Foundation

/// Pure playback state machine.
///
/// Everything that can change playback state is an `Event`; every engine
/// action the app must take is returned as an `Effect`. The machine owns the
/// **single authoritative cursor** and an explicit **generation** counter:
/// each new utterance belongs to a generation, and any event that makes prior
/// utterances obsolete (navigation, voice/rate change, stop) bumps it.
/// `utteranceFinished` events carrying a stale generation are ignored — this
/// is the invariant that prevents cancelled utterances from advancing
/// playback, and it is directly unit-tested.
///
/// The reducer is deliberately ignorant of AVSpeechSynthesizer, the speech
/// queue, and chapter policies: callers resolve targets to *speakable*
/// positions and decide what "next" means before dispatching.
public struct PlaybackReducer: Sendable {
    public enum State: String, Sendable {
        case stopped, playing, paused
    }

    /// Complete machine state. A value type: snapshots compare cheaply and
    /// tests can assert on the whole thing.
    public struct Snapshot: Sendable, Equatable {
        public var state: State = .stopped
        public var cursor: TextPosition?
        /// Generation of the utterance currently allowed to advance playback.
        public var generation: Int = 0
        /// True when a paused utterance can be resumed in place.
        public var resumable: Bool = false

        public init() {}
    }

    public enum Event: Sendable, Equatable {
        case play
        /// Engine could not resume a paused utterance; restart the sentence.
        case resumeFailed
        case pause
        /// Stop speaking but keep the cursor (pause-at-cursor semantics).
        case stop
        /// Move the cursor. Playing keeps playing from the new cursor;
        /// paused/stopped reposition silently (play/pause state is preserved).
        case navigate(to: TextPosition)
        /// Move the cursor and start playing (Read From Here).
        case playFrom(TextPosition)
        /// Voice or rate changed; any active utterance must be rebuilt.
        case settingsRequireRestart
        /// The utterance of `generation` finished naturally. `next` is the
        /// caller-resolved next speakable position (nil = end of content).
        case utteranceFinished(generation: Int, next: TextPosition?)
    }

    public enum Effect: Sendable, Equatable {
        /// Speak the sentence at the cursor; the utterance carries `generation`.
        case speak(at: TextPosition, generation: Int)
        case resumeEngine
        case pauseEngine
        case stopEngine
        case none
    }

    public init() {}

    public func reduce(_ snapshot: Snapshot, _ event: Event) -> (Snapshot, Effect) {
        var s = snapshot
        switch event {
        case .play:
            guard s.state != .playing else { return (s, .none) }
            if s.state == .paused, s.resumable {
                // Resume the in-flight utterance; its generation stays valid.
                s.state = .playing
                return (s, .resumeEngine)
            }
            guard let cursor = s.cursor else { return (s, .none) }
            s.state = .playing
            s.resumable = false
            s.generation += 1
            return (s, .speak(at: cursor, generation: s.generation))

        case .resumeFailed:
            guard s.state == .playing, let cursor = s.cursor else { return (s, .none) }
            s.resumable = false
            s.generation += 1
            return (s, .speak(at: cursor, generation: s.generation))

        case .pause:
            guard s.state == .playing else { return (s, .none) }
            s.state = .paused
            s.resumable = true
            return (s, .pauseEngine)

        case .stop:
            guard s.cursor != nil else { return (s, .stopEngine) }
            s.state = s.state == .stopped ? .stopped : .paused
            s.resumable = false
            s.generation += 1
            return (s, .stopEngine)

        case .navigate(let target):
            s.cursor = target
            s.resumable = false
            s.generation += 1
            if s.state == .playing {
                return (s, .speak(at: target, generation: s.generation))
            }
            // Repositioning while paused/stopped silences any lingering audio
            // and preserves the play/pause state.
            return (s, .stopEngine)

        case .playFrom(let target):
            s.cursor = target
            s.state = .playing
            s.resumable = false
            s.generation += 1
            return (s, .speak(at: target, generation: s.generation))

        case .settingsRequireRestart:
            switch s.state {
            case .playing:
                guard let cursor = s.cursor else { return (s, .none) }
                s.generation += 1
                s.resumable = false
                return (s, .speak(at: cursor, generation: s.generation))
            case .paused:
                // The paused utterance has the old voice/rate; discard it but
                // stay paused. Play restarts the sentence with new settings.
                s.resumable = false
                s.generation += 1
                return (s, .stopEngine)
            case .stopped:
                return (s, .none)
            }

        case .utteranceFinished(let generation, let next):
            // THE invariant: only the active generation may advance playback.
            guard generation == s.generation else { return (s, .none) }
            guard s.state == .playing else { return (s, .none) }
            guard let next else {
                s.state = .stopped
                s.resumable = false
                s.generation += 1
                return (s, .stopEngine)
            }
            s.cursor = next
            s.generation += 1
            return (s, .speak(at: next, generation: s.generation))
        }
    }
}
