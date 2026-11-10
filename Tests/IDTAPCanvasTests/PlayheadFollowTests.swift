import XCTest
@testable import IDTAPCanvas

/// `followsPlayhead` pulls the view after a playhead that moved out of it, and only then: a
/// redraw or a viewport change (scroll bar, overview strip, [ ]) must leave the view where the
/// user put it, even with a paused playhead off screen.
final class PlayheadFollowTests: XCTestCase {

    private func makeView() -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 60)
        view.viewport = Viewport(timeStart: 0, timeEnd: 20, logFreqMin: 7, logFreqMax: 9)
        view.followsPlayhead = true
        view.playheadTime = 1
        return view
    }

    func testNavigatingAwayFromAPausedPlayheadSticks() {
        let view = makeView()
        var pushed: [Viewport] = []
        view.onViewportChange = { pushed.append($0) }
        let away = Viewport(timeStart: 30, timeEnd: 50, logFreqMin: 7, logFreqMax: 9)
        view.viewport = away
        view.redraw()
        view.playheadTime = 1          // the same time again: not a move
        XCTAssertEqual(view.viewport, away, "a redraw pulled the view back to the paused playhead")
        XCTAssertTrue(pushed.isEmpty, "the view pushed a viewport the user did not ask for: \(pushed)")
    }

    func testAPlayheadThatMovesOutOfViewIsFollowed() {
        let view = makeView()
        var pushed: [Viewport] = []
        view.onViewportChange = { pushed.append($0) }
        view.playheadTime = 35          // playing or seeking past the right edge
        XCTAssertTrue(view.viewport.containsTime(35), "the view did not follow the playhead: \(view.viewport)")
        XCTAssertEqual(pushed.count, 1)
    }

    func testAMovingPlayheadInsideTheViewDoesNotScroll() {
        let view = makeView()
        let before = view.viewport
        view.playheadTime = 5
        XCTAssertEqual(view.viewport, before)
    }

    func testFollowOffLeavesTheViewAlone() {
        let view = makeView()
        view.followsPlayhead = false
        let before = view.viewport
        view.playheadTime = 45
        XCTAssertEqual(view.viewport, before)
    }
}

/// While paused, a line marks the playhead's exact time (the block covers a whole second and
/// dotted lines fade), in every style but `.none`; it jumps with the playhead.
final class PausedPlayheadLineTests: XCTestCase {
    private func makeView(_ style: PlayheadStyle) -> TimelineView {
        let view = TimelineView(frame: CGRect(x: 0, y: 0, width: 1000, height: 400))
        view.limits = ViewportLimits(duration: 60)
        view.viewport = Viewport(timeStart: 0, timeEnd: 20, logFreqMin: 7, logFreqMax: 9)
        view.playheadStyle = style
        return view
    }

    func testPausedLineSitsAtTheExactTimeInEveryVisibleStyle() {
        for style in [PlayheadStyle.block, .dotted] {
            let view = makeView(style)
            view.showsPausedPlayheadLine = true
            view.playheadTime = 7.64
            let frame = try? XCTUnwrap(view.playheadLineFrame, "\(style): no line while paused")
            XCTAssertEqual(frame?.midX ?? -1, 382, accuracy: 1, "\(style): line not at 7.64 s")
        }
    }

    func testNoLineWhilePlayingOrWithStyleNone() {
        let playing = makeView(.block)
        playing.showsPausedPlayheadLine = false
        playing.playheadTime = 7.64
        XCTAssertNil(playing.playheadLineFrame)
        let none = makeView(.none)
        none.showsPausedPlayheadLine = true
        none.playheadTime = 7.64
        XCTAssertNil(none.playheadLineFrame)
    }

    func testLineHiddenWhenThePlayheadIsOffScreen() {
        let view = makeView(.block)
        view.showsPausedPlayheadLine = true
        view.playheadTime = 45
        view.followsPlayhead = false
        XCTAssertNil(view.playheadLineFrame)
    }
}
