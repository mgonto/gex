import UIKit
import XCTest
@testable import HEX

/// A thumb aimed at delete that comes down on the letter beside or above it
/// (`FullKeyboardEngine.slideOntoDelete`, `SwipeTyping.deleteRescue`).
extension FullKeyboardEngineTests {
    private func line(from a: CGPoint, to b: CGPoint, step: CGFloat = 4) -> [CGPoint] {
        let count = max(1, Int((hypot(b.x - a.x, b.y - a.y) / step).rounded(.up)))
        return (0...count).map { i in
            let t = CGFloat(i) / CGFloat(count)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    /// A thumb aimed at delete that comes down on the edge of the letter beside it (m) or
    /// above it (l) and settles onto delete's keycap pressed delete. Before, the touch stayed
    /// the letter's: lifting typed "m" or "l", and with Swipe typing on a longer slide drew a
    /// swipe from m to delete, so delete seemed not to answer.
    func testAPressThatLandsBesideDeleteAndSlidesOntoItDeletes() throws {
        var (field, plane) = try swipeKeyboard("hello")
        var layout = plane.engine.layout
        var delete = try XCTUnwrap(layout.key(.delete)), m = try XCTUnwrap(layout.key(.character("m")))
        let onDelete = CGPoint(x: delete.frame.midX, y: delete.frame.midY)
        swipe(points: line(from: CGPoint(x: m.hitFrame.maxX - 2, y: m.frame.midY), to: onDelete), on: plane)
        XCTAssertEqual(field.text, "hell", "from m's edge")
        XCTAssertTrue(plane.engine.touches.isEmpty)
        tap(.delete, on: plane)
        XCTAssertEqual(field.text, "hel", "and delete still taps after")

        (field, plane) = try swipeKeyboard("hello")
        layout = plane.engine.layout
        delete = try XCTUnwrap(layout.key(.delete))
        m = try XCTUnwrap(layout.key(.character("m")))
        swipe(points: line(from: CGPoint(x: m.frame.midX, y: m.frame.midY), to: CGPoint(x: delete.frame.midX, y: delete.frame.midY)), on: plane)
        XCTAssertEqual(field.text, "hell", "from the middle of m, a swipe's length away")

        (field, plane) = try swipeKeyboard("hello")
        layout = plane.engine.layout
        delete = try XCTUnwrap(layout.key(.delete))
        let l = try XCTUnwrap(layout.key(.character("l")))
        let above = CGPoint(x: min(l.frame.maxX - 2, delete.frame.midX), y: l.hitFrame.maxY - 2)
        swipe(points: line(from: above, to: CGPoint(x: delete.frame.midX, y: delete.frame.midY)), on: plane)
        XCTAssertEqual(field.text, "hell", "from l's lower edge")
    }

    /// The letters beside delete still type and still start and end swipes.
    func testLettersBesideDeleteStillTypeAndSwipe() throws {
        var (field, plane) = try swipeKeyboard("hello ")
        tap(.character("m"), on: plane)
        XCTAssertEqual(field.text, "hello m")

        (field, plane) = try swipeKeyboard("hello ")
        let m = try XCTUnwrap(plane.engine.layout.key(.character("m")))
        let centre = CGPoint(x: m.frame.midX, y: m.frame.midY)
        swipe(points: line(from: centre, to: CGPoint(x: centre.x + 7, y: centre.y + 3), step: 2), on: plane)
        XCTAssertEqual(field.text, "hello m", "a tap that wobbles toward delete")

        for word in ["make", "more", "my", "many", "them", "from", "seem", "will", "all"] {
            (field, plane) = try swipeKeyboard()
            swipe(word, on: plane)
            XCTAssertEqual(field.text, word)
        }

        // A swipe that overshoots its last letter onto delete's edge is still its word.
        (field, plane) = try swipeKeyboard()
        var points = SwipePath.through("them", keys: plane.engine.swipeKeys)
        let delete = try XCTUnwrap(plane.engine.layout.key(.delete))
        points += line(from: points[points.count - 1], to: CGPoint(x: delete.frame.minX + 3, y: points[points.count - 1].y)).dropFirst()
        swipe(points: points, on: plane)
        XCTAssertEqual(field.text, "them")
    }
}
