import Foundation
import Testing
@testable import MacMonIndicator

@Suite struct StatusTipTests {
    private let shown = TipHover.delay

    @Test func appearsOnlyAfterTheDelay() {
        var h = TipHover()
        h.enter(now: 0)
        _ = h.update(over: true, now: shown - 0.1)
        #expect(!h.visible)
        _ = h.update(over: true, now: shown)
        #expect(h.visible)
    }

    /// The bug this replaces: the mouse is gone, and nothing ever reported it leaving.
    @Test func goesAwayOnceTheMouseIsElsewhereWithoutAnExitEvent() {
        var h = TipHover()
        h.enter(now: 0)
        _ = h.update(over: true, now: shown)
        let watching = h.update(over: false, now: shown + 0.1)
        #expect(!watching)
        #expect(!h.visible)
    }

    @Test func neverAppearsWhenTheMouseLeftDuringTheDelay() {
        var h = TipHover()
        h.enter(now: 0)
        let watching = h.update(over: false, now: shown + 5)
        #expect(!watching)
        #expect(!h.visible)
    }

    @Test func aNewHoverWaitsTheFullDelayAgain() {
        var h = TipHover()
        h.enter(now: 0)
        _ = h.update(over: true, now: shown)
        _ = h.update(over: false, now: shown + 1)
        h.enter(now: 100)
        _ = h.update(over: true, now: 100 + shown - 0.1)
        #expect(!h.visible)
    }

    @Test func openingTheMenuHidesItUntilTheMouseLeaves() {
        var h = TipHover()
        h.enter(now: 0)
        _ = h.update(over: true, now: shown)
        h.menuOpen = true
        #expect(!h.visible)
        h.menuOpen = false
        _ = h.update(over: true, now: shown + 10)
        #expect(!h.visible)
        _ = h.update(over: false, now: shown + 11)
        h.enter(now: 50)
        _ = h.update(over: true, now: 50 + shown)
        #expect(h.visible)
    }

    @Test func aHoverThatStartsWhileTheMenuIsOpenStaysHidden() {
        var h = TipHover()
        h.menuOpen = true
        h.enter(now: 0)
        h.menuOpen = false
        _ = h.update(over: true, now: shown + 1)
        #expect(!h.visible)
    }
}
