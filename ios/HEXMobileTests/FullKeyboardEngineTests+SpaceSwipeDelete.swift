import UIKit
import XCTest
@testable import HEX

/// Settings › Labs › Swipe space to delete a word (`FullKeyboardEngine.swipesWordAway`).
extension FullKeyboardEngineTests {
    /// A finger down on the space bar, moved `dx` and `dy` pt in quarters, and let go.
    private func slideSpace(_ keys: FullKeyboardEngine, by dx: CGFloat, dy: CGFloat = 0, id: Int = 9) {
        let start = spaceCentre(keys)
        keys.touchBegan(id: id, at: start)
        for part in 1...4 {
            let way = CGFloat(part) / 4
            keys.touchMoved(id: id, to: CGPoint(x: start.x + dx * way, y: start.y + dy * way))
        }
        keys.touchEnded(id: id, at: CGPoint(x: start.x + dx, y: start.y + dy))
    }

    private func spaceCentre(_ keys: FullKeyboardEngine) -> CGPoint {
        let key = keys.layout.key(.space)!
        return CGPoint(x: key.frame.midX, y: key.frame.midY)
    }

    /// The engine on `field`, with the Lab on and the tests' clock.
    private func swipeDeleteEngine(_ field: FixtureTextTarget) -> FullKeyboardEngine {
        field.autocapitalizationType = UITextAutocapitalizationType.none
        let keys = FullKeyboardEngine(
            suggestionExecution: .immediate,
            target: field,
            autocorrect: AutocorrectEngine(learnedWords: LearnedWordsStore(defaults: defaults))
        )
        keys.width = 393
        keys.clock = { [unowned self] in self.now }
        keys.configureForField()
        keys.spaceSwipeDeletesWord = true
        return keys
    }

    /// The word goes as the finger passes 40 pt, not on the lift, with one tick; the rest of the
    /// slide deletes nothing more and the lift types no space. Each swipe takes one more word, and
    /// with nothing left a swipe does nothing.
    func testASwipeLeftAlongTheSpaceBarDeletesTheLastWord() {
        let field = FixtureTextTarget(text: "one two three")
        let keys = swipeDeleteEngine(field)
        var ticks = 0, edits = 0
        keys.onSelectionStep = { ticks += 1 }
        keys.onEdit = { edits += 1 }
        let start = spaceCentre(keys)

        keys.touchBegan(id: 1, at: start)
        keys.touchMoved(id: 1, to: CGPoint(x: start.x - 39, y: start.y))
        XCTAssertEqual(field.text, "one two three", "not far enough yet")
        keys.touchMoved(id: 1, to: CGPoint(x: start.x - 40, y: start.y + 6))
        XCTAssertEqual(field.text, "one two ", "before the finger lifts")
        XCTAssertEqual(ticks, 1)
        XCTAssertEqual(edits, 1, "one edit, so the strip and return key follow once")
        keys.touchMoved(id: 1, to: CGPoint(x: start.x - 130, y: start.y))
        keys.touchMoved(id: 1, to: CGPoint(x: start.x + 60, y: start.y))
        keys.touchEnded(id: 1, at: CGPoint(x: start.x + 60, y: start.y))
        XCTAssertEqual(field.text, "one two ", "one word a swipe, and no space on the lift")
        XCTAssertTrue(keys.touches.isEmpty)

        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "one ", "the space before the cursor goes with its word")
        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "")
        XCTAssertEqual(ticks, 3)
        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "", "an empty field stays as it is")
        XCTAssertEqual(ticks, 3, "and nothing ticks")

        // A finger so fast its only report past 40 pt is the lift.
        let late = swipeDeleteEngine(FixtureTextTarget(text: "one two"))
        late.touchBegan(id: 1, at: start)
        late.touchEnded(id: 1, at: CGPoint(x: start.x - 50, y: start.y))
        XCTAssertEqual(late.target.documentContextBeforeInput, "one ")
    }

    /// A tap, a drift short of 40 pt, a slide right and one more down than along are a space as
    /// ever; so is a slide left with the Lab off, its default.
    func testOnlyASwipeLeftDeletes() {
        for (dx, dy) in [(CGFloat(0), CGFloat(0)), (-24, 0), (-39, 0), (60, 0), (-45, 50)] {
            let field = FixtureTextTarget(text: "one two")
            slideSpace(swipeDeleteEngine(field), by: dx, dy: dy)
            XCTAssertEqual(field.text, "one two ", "\(dx), \(dy)")
        }
        let field = FixtureTextTarget(text: "one two")
        let keys = swipeDeleteEngine(field)
        keys.spaceSwipeDeletesWord = false
        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "one two ")
        XCTAssertFalse(engine.spaceSwipeDeletesWord, "off by default")
    }

    /// Words are delete's own slide's: the spaces and marks after a word go with it.
    func testASwipeLeftCountsWordsAsDeletesSlideDoes() {
        for (before, after) in [
            ("Hello, world. ", "Hello, "), ("say hi  ", "say "), ("(see below", "(see "), ("(see", "("),
            ("it's don’t", "it's "), ("line one\n", "line "), ("olá você", "olá "), ("ok 👍🏽", "ok "), ("?!", ""),
        ] {
            let field = FixtureTextTarget(text: before)
            slideSpace(swipeDeleteEngine(field), by: -60)
            XCTAssertEqual(field.text, after, before)
        }
    }

    /// A word under way goes as typed: the swipe is no space, so it autocorrects nothing.
    func testASwipeLeftNeverFinishesTheWordItDeletes() {
        engine.spaceSwipeDeletesWord = true
        type("so teh")
        slideSpace(engine, by: -60)
        XCTAssertEqual(target.text, "so ")
        type("we")
        XCTAssertEqual(target.text, "so we", "and typing goes on from there")
    }

    /// With two or more languages the swipe left deletes and the swipe right still switches, but
    /// not at the end of a slide that has deleted; a slip of less than 40 pt is still a space.
    func testWithTwoLanguagesTheSwipeLeftDeletesAndTheSwipeRightSwitches() {
        let field = FixtureTextTarget(text: "one two three")
        let keys = swipeDeleteEngine(field)
        var steps: [Int] = []
        keys.onLanguageSwipe = { steps.append($0) }
        keys.switchesLanguage = true
        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "one two ")
        XCTAssertEqual(steps, [])
        slideSpace(keys, by: 60)
        XCTAssertEqual(field.text, "one two ")
        XCTAssertEqual(steps, [-1])

        let start = spaceCentre(keys)
        keys.touchBegan(id: 1, at: start)
        keys.touchMoved(id: 1, to: CGPoint(x: start.x - 50, y: start.y))
        keys.touchMoved(id: 1, to: CGPoint(x: start.x + 50, y: start.y))
        keys.touchEnded(id: 1, at: CGPoint(x: start.x + 50, y: start.y))
        XCTAssertEqual(field.text, "one ")
        XCTAssertEqual(steps, [-1], "there and back deleted, and switches nothing")

        slideSpace(keys, by: -25)
        XCTAssertEqual(field.text, "one  ")
        XCTAssertEqual(steps, [-1])
    }

    /// Held first, the space bar is the trackpad, or with Hold space to dictate a dictation, and a
    /// slide left then deletes nothing; a finger that swiped and came to rest starts neither.
    func testAHeldSpaceBarNeverDeletesAndASwipeNeverHolds() {
        let field = FixtureTextTarget(text: "one two three")
        let keys = swipeDeleteEngine(field)
        let start = spaceCentre(keys)
        keys.touchBegan(id: 1, at: start)
        keys.holdSpace(forTouch: 1)
        XCTAssertTrue(keys.isTrackpadActive)
        keys.touchMoved(id: 1, to: CGPoint(x: start.x - 60, y: start.y))
        keys.touchEnded(id: 1, at: CGPoint(x: start.x - 60, y: start.y))
        XCTAssertEqual(field.text, "one two three")
        XCTAssertLessThan(field.cursorIndex, 13, "the cursor moved")
        field.adjustTextPosition(byCharacterOffset: 13)
        keys.textDidChange()

        var dictated = 0
        keys.onHoldSpaceDictate = { dictated += 1 }
        keys.holdSpaceDictates = true
        keys.touchBegan(id: 2, at: start)
        keys.holdSpace(forTouch: 2)
        keys.touchMoved(id: 2, to: CGPoint(x: start.x - 60, y: start.y))
        keys.touchEnded(id: 2, at: CGPoint(x: start.x - 60, y: start.y))
        XCTAssertEqual(field.text, "one two three")
        XCTAssertEqual(dictated, 1)

        for dictates in [true, false] {
            keys.holdSpaceDictates = dictates
            keys.touchBegan(id: 3, at: start)
            keys.touchMoved(id: 3, to: CGPoint(x: start.x - 45, y: start.y))
            keys.touchMoved(id: 3, to: start)
            keys.holdSpace(forTouch: 3)
            XCTAssertFalse(keys.isTrackpadActive)
            keys.touchEnded(id: 3, at: start)
        }
        XCTAssertEqual(field.text, "one ")
        XCTAssertEqual(dictated, 1)
    }

    /// Typing fast: a key that goes down while the space bar is held types the space first, and a
    /// slide of that thumb afterwards deletes nothing. After a swipe's delete it types no space.
    func testARolloverAroundASwipeLeft() {
        let field = FixtureTextTarget(text: "one two")
        let keys = swipeDeleteEngine(field)
        keys.autocorrect.isEnabled = false
        let start = spaceCentre(keys), left = CGPoint(x: start.x - 60, y: start.y)
        let x = keys.layout.key(.character("x"))!.frame, onX = CGPoint(x: x.midX, y: x.midY)
        keys.touchBegan(id: 1, at: start)
        keys.touchBegan(id: 2, at: onX)
        keys.touchMoved(id: 1, to: left)
        keys.touchEnded(id: 1, at: left)
        keys.touchEnded(id: 2, at: onX)
        XCTAssertEqual(field.text, "one two x")

        keys.touchBegan(id: 3, at: start)
        keys.touchMoved(id: 3, to: left)
        XCTAssertEqual(field.text, "one two ")
        keys.touchBegan(id: 4, at: onX)
        keys.touchEnded(id: 4, at: onX)
        keys.touchEnded(id: 3, at: left)
        XCTAssertEqual(field.text, "one two x")
    }

    /// A selection goes alone, as with delete, not with the word before it; the next swipe, right
    /// after, takes that word whole.
    func testASwipeLeftDeletesASelectionAlone() {
        let field = SwipeDeleteField(text: "one two ")
        field.selectedText = "three"
        let keys = swipeDeleteEngine(field)
        var ticks = 0
        keys.onSelectionStep = { ticks += 1 }
        slideSpace(keys, by: -60)
        XCTAssertNil(field.selectedText)
        XCTAssertEqual(field.text, "one two ")
        XCTAssertEqual(ticks, 1)
        slideSpace(keys, by: -60)
        XCTAssertEqual(field.text, "one ")
    }

    /// Web views still show the text from before an edit for a moment: a second quick swipe counts
    /// from what the first left. A host that shows nothing at a line's start still has the line
    /// break before it, which goes as one press of delete takes it.
    func testASwipeLeftWhereTheHostShowsOldTextOrNone() {
        let slow = SwipeDeleteField(text: "a three seventeen")
        slow.shown = "a three seventeen"
        let keys = swipeDeleteEngine(slow)
        slideSpace(keys, by: -60)
        XCTAssertEqual(slow.text, "a three ")
        slideSpace(keys, by: -60)
        XCTAssertEqual(slow.text, "a ")

        let line = SwipeDeleteField(text: "one two\n")
        line.shown = ""
        slideSpace(swipeDeleteEngine(line), by: -60)
        XCTAssertEqual(line.text, "one two")
    }

    /// On the key plane, right after Swipe typing too: the swipe starts no trail, and takes a word
    /// just swiped.
    func testASwipeLeftOnTheKeyPlaneAfterASwipedWord() throws {
        let (field, plane) = try swipeKeyboard("one ")
        plane.engine.spaceSwipeDeletesWord = true
        swipe("hello", on: plane)
        XCTAssertEqual(field.text, "one hello")
        let start = spaceCentre(plane.engine)
        for id in 1...2 {
            plane.began(id: id, sample: sample(start))
            plane.moved(id: id, sample: sample(CGPoint(x: start.x - 25, y: start.y)))
            plane.moved(id: id, sample: sample(CGPoint(x: start.x - 60, y: start.y)))
            XCTAssertFalse(plane.engine.isSwiping)
            plane.ended(id: id, sample: sample(CGPoint(x: start.x - 60, y: start.y)))
            XCTAssertEqual(field.text, id == 1 ? "one " : "")
        }
    }
}

/// A field with a selection that delete takes, or one that shows something other than its text
/// before the cursor (`shown`).
private final class SwipeDeleteField: FixtureTextTarget {
    var shown: String?

    override var documentContextBeforeInput: String? { shown ?? super.documentContextBeforeInput }

    override func deleteBackward() {
        if selectedText != nil {
            selectedText = nil
        } else {
            super.deleteBackward()
        }
    }
}
