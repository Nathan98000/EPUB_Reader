import Foundation
import Testing
@testable import EPUBCore

/// The two-click read-confirmation invariant: a single click never confirms.
@Suite struct ClickToReadGateTests {
    private func pos(_ c: Int, _ b: Int, _ s: Int) -> TextPosition {
        TextPosition(chapterIndex: c, blockIndex: b, sentenceIndex: s)
    }

    @Test func singleClickOnlySelects() {
        let outcome = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0)
        #expect(!outcome.confirmed)
        #expect(outcome.pending == pos(0, 1, 2))
        // No confirmation means the caller never touches the player: the
        // semantic cursor and persisted position are untouched by design.
    }

    @Test func secondClickOnSameSentenceConfirms() {
        let first = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0)
        let second = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: first.pending, pendingAge: 1.5)
        #expect(second.confirmed)
        #expect(second.pending == nil)
    }

    @Test func differentSentenceRePendsInsteadOfConfirming() {
        let first = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0)
        let second = ClickToReadGate.handleClick(on: pos(0, 3, 0), pending: first.pending, pendingAge: 1.0)
        #expect(!second.confirmed)
        #expect(second.pending == pos(0, 3, 0)) // B replaces A; playback never jumps to A
    }

    @Test func differentChapterSameIndicesDoesNotConfirm() {
        let first = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0)
        let second = ClickToReadGate.handleClick(on: pos(4, 1, 2), pending: first.pending, pendingAge: 1.0)
        #expect(!second.confirmed)
        #expect(second.pending == pos(4, 1, 2))
    }

    @Test func expiredPendingRePendsInsteadOfConfirming() {
        let first = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0)
        let late = ClickToReadGate.handleClick(
            on: pos(0, 1, 2),
            pending: first.pending,
            pendingAge: ClickToReadGate.defaultTimeout + 1
        )
        #expect(!late.confirmed)
        #expect(late.pending == pos(0, 1, 2)) // starts a fresh selection
    }

    @Test func clearedPendingNeverConfirms() {
        // Navigation/transport cleared the pending selection (nil): the next
        // click is a fresh first click.
        let outcome = ClickToReadGate.handleClick(on: pos(0, 1, 2), pending: nil, pendingAge: 0.5)
        #expect(!outcome.confirmed)
    }
}
