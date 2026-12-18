import UIKit
import XCTest
@testable import HEX

/// Settings › Labs › Learn folded and unfolded separately (`TouchLearningPlace`) and Swipe
/// with touch learning (`FullKeyboardEngine.swipeKeys`).
extension FullKeyboardEngineTests {
    private func learningFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TouchLearningPlaces-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Puts `keys` on one of the Duo's screens (or back on an iPhone's), at that screen's width.
    private func fold(_ keys: FullKeyboardEngine, to posture: KeyboardPosture) {
        keys.performBatchUpdates {
            keys.posture = posture
            switch posture {
            case .phone: (keys.width, keys.windowInset) = (393, 0)
            case .cover: (keys.width, keys.windowInset) = (466, 0)
            case .unfoldedTall: (keys.width, keys.windowInset) = (655, 7)
            case .unfoldedWide: (keys.width, keys.windowInset) = (801, 75)
            }
        }
    }

    /// Admits `taps` labelled taps landing `dx`, `dy` key pitches off each key's drawn centre,
    /// over `sessions` keyboard sessions: enough for a profile to be in use.
    private func land(_ touch: AdaptiveTouch, dx: CGFloat, dy: CGFloat = 0, taps: Int = 240, sessions: Int = 3) throws {
        let geometry = try XCTUnwrap(touch.geometry)
        for n in 0..<taps {
            if n % max(1, taps / sessions) == 0 { touch.beginSession() }
            let slot = n % geometry.letters.count
            let frame = geometry.frames[slot]
            touch.admit(
                slot: slot,
                point: CGPoint(x: frame.midX + dx * geometry.pitch.width, y: frame.midY + dy * geometry.pitch.height),
                quality: AdaptiveTouch.weakQuality
            )
        }
    }

    private func assertSameOffsets(
        _ a: [Character: CGVector], _ b: [Character: CGVector], _ message: String, line: UInt = #line
    ) {
        XCTAssertEqual(a.keys.sorted(), b.keys.sorted(), message, line: line)
        for (letter, offset) in a {
            XCTAssertEqual(b[letter]?.dx ?? .infinity, offset.dx, accuracy: 0.01, "\(message) (\(letter))", line: line)
            XCTAssertEqual(b[letter]?.dy ?? .infinity, offset.dy, accuracy: 0.01, "\(message) (\(letter))", line: line)
        }
    }

    /// A place is the screen the keyboard is on, and only a Duo with the switch on has one:
    /// every other iPhone, and the Duo with it off, keeps the one shared learning.
    func testALearningPlaceIsTheDuosScreenAndOnlyWithItsSwitchOn() {
        XCTAssertNil(KeyboardPosture.phone.learningPlace, "an iPhone that doesn't fold has one learning")
        XCTAssertEqual(KeyboardPosture.cover.learningPlace, .folded)
        XCTAssertEqual(KeyboardPosture.unfoldedWide.learningPlace, .unfolded)
        XCTAssertEqual(KeyboardPosture.unfoldedTall.learningPlace, .unfolded)
        // The posture is read from the screen the keyboard is on, so there is nothing in between.
        XCTAssertEqual(KeyboardPosture.current(screenSize: CGSize(width: 466, height: 678), isFoldable: true).learningPlace, .folded)
        XCTAssertEqual(KeyboardPosture.current(screenSize: CGSize(width: 678, height: 466), isFoldable: true).learningPlace, .folded)
        XCTAssertEqual(KeyboardPosture.current(screenSize: CGSize(width: 951, height: 669), isFoldable: true).learningPlace, .unfolded)
        XCTAssertEqual(KeyboardPosture.current(screenSize: CGSize(width: 669, height: 951), isFoldable: true).learningPlace, .unfolded)
        XCTAssertNil(KeyboardPosture.current(screenSize: CGSize(width: 951, height: 669), isFoldable: false).learningPlace)

        let settings = FullKeyboardSettings(defaults: defaults)
        XCTAssertFalse(settings.learnsPosturesApart, "off until turned on")
        XCTAssertFalse(settings.swipeReadsTouchLearning, "off until turned on")
        XCTAssertFalse(FullKeyboardSettings(defaults: nil).learnsPosturesApart)
        XCTAssertFalse(FullKeyboardSettings(defaults: nil).swipeReadsTouchLearning)
        settings.learnsPosturesApart = true
        settings.swipeReadsTouchLearning = true
        XCTAssertEqual(defaults.object(forKey: "experiments.learnPosturesApart") as? Bool, true)
        XCTAssertEqual(defaults.object(forKey: "experiments.swipeTouchLearning") as? Bool, true)

        XCTAssertFalse(engine.learnsPosturesApart)
        XCTAssertFalse(engine.swipeReadsTouchLearning)
        for posture in [KeyboardPosture.phone, .cover, .unfoldedWide, .unfoldedTall] {
            fold(engine, to: posture)
            engine.learnsPosturesApart = false
            XCTAssertNil(engine.learningPlace, "off: one shared learning")
            engine.learnsPosturesApart = true
            XCTAssertEqual(engine.learningPlace, posture.learningPlace)
        }
    }

    /// Learn how I type's tap averages: a tap learned in a place is in that place's averages
    /// and nowhere else, in memory and in the file.
    func testLearnHowITypeKeepsFoldedAndUnfoldedTapsApart() throws {
        let folder = try learningFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = TypingJournalSettings(defaults: defaults)
        let journal = TypingJournal(directory: folder, settings: settings)
        let e = try XCTUnwrap(engine.layout.key(.character("e")))
        let right = CGPoint(x: e.frame.midX + 0.2 * e.frame.width, y: e.frame.midY)
        let left = CGPoint(x: e.frame.midX - 0.2 * e.frame.width, y: e.frame.midY)
        for _ in 0..<30 { journal.recordTap(on: e, at: right, in: .folded) }
        for _ in 0..<40 { journal.recordTap(on: e, at: left, in: .unfolded) }

        XCTAssertEqual(journal.currentKeys(in: .folded)["e"]?.count, 30)
        XCTAssertEqual(journal.currentKeys(in: .folded)["e"]?.meanOffset.dx ?? 0, 0.2, accuracy: 1e-6)
        XCTAssertEqual(journal.currentKeys(in: .unfolded)["e"]?.count, 40)
        XCTAssertEqual(journal.currentKeys(in: .unfolded)["e"]?.meanOffset.dx ?? 0, -0.2, accuracy: 1e-6)
        XCTAssertNil(journal.currentKeys["e"], "the shared averages take no tap learned in a place")
        XCTAssertNil(journal.currentKeys(in: nil)["e"])

        journal.flush()
        let stored = TypingJournal.load(from: folder.appendingPathComponent(TypingJournal.fileName))
        XCTAssertEqual(stored.placeKeys["folded"]?["e"]?.count, 30)
        XCTAssertEqual(stored.placeKeys["unfolded"]?["e"]?.count, 40)
        XCTAssertTrue(stored.keys.isEmpty)
        XCTAssertEqual(stored.tapCount, 70, "Typing insights counts every tap, wherever it was learned")

        // Opened again, each place goes on where it was, and a tap with no place is the shared one.
        let reopened = TypingJournal(directory: folder, settings: settings)
        reopened.recordTap(on: e, at: right, in: .folded)
        reopened.recordTap(on: e, at: left)
        XCTAssertEqual(reopened.current.placeKeys["folded"]?["e"]?.count, 31)
        XCTAssertEqual(reopened.current.placeKeys["unfolded"]?["e"]?.count, 40)
        XCTAssertEqual(reopened.current.keys["e"]?.count, 1)
    }

    /// What was learned before the switch is not thrown away: both places start from it, as at
    /// most `inheritedTaps` taps a letter, and each moves to where its own taps land. Neither
    /// reads the other's taps, and the shared averages stay as they were for the switch off.
    func testEachPlaceStartsFromWhatWasLearnedBeforeAndItsOwnTapsTakeOver() throws {
        var taps = TypingJournalTaps()
        taps.add(TypingJournalKeyStats(count: 500, dx: 100, dy: -50), to: "e", in: nil)
        taps.add(TypingJournalKeyStats(count: 12, dx: 1.2, dy: 0), to: "q", in: nil)
        let inherited = try XCTUnwrap(taps.keys(in: .folded)["e"])
        XCTAssertEqual(inherited.count, TouchLearningPlace.inheritedTaps)
        XCTAssertEqual(inherited.meanOffset.dx, 0.2, accuracy: 1e-9)
        XCTAssertEqual(inherited.meanOffset.dy, -0.1, accuracy: 1e-9)
        XCTAssertEqual(taps.keys(in: .unfolded)["e"], inherited, "both places start from it")
        XCTAssertEqual(taps.keys(in: .folded)["q"]?.count, 12, "a letter with few taps keeps them all")

        // As many taps of the place's own, landing on the other side, weigh as much.
        let own = TouchLearningPlace.inheritedTaps
        taps.add(TypingJournalKeyStats(count: own, dx: -0.2 * Double(own), dy: 0.1 * Double(own)), to: "e", in: .folded)
        let half = try XCTUnwrap(taps.keys(in: .folded)["e"])
        XCTAssertEqual(half.count, 2 * own)
        XCTAssertEqual(half.meanOffset.dx, 0, accuracy: 1e-9)
        XCTAssertEqual(half.meanOffset.dy, 0, accuracy: 1e-9)
        // Nine times as many more, and the place reads its own landing: (12 - 120) / 660.
        taps.add(TypingJournalKeyStats(count: 9 * own, dx: -0.2 * Double(9 * own), dy: 0), to: "e", in: .folded)
        XCTAssertEqual(try XCTUnwrap(taps.keys(in: .folded)["e"]).meanOffset.dx, -108.0 / 660.0, accuracy: 1e-9)

        XCTAssertEqual(taps.keys(in: .unfolded)["e"], inherited, "the other place read none of it")
        XCTAssertEqual(taps.keys(in: nil)["e"], TypingJournalKeyStats(count: 500, dx: 100, dy: -50), "nor did what was learned before")

        // The decoder's centres follow: folded lands left now, unfolded still right.
        let layout = engine.layout
        XCTAssertLessThan(try XCTUnwrap(TypingDecoder.offsets(from: taps.keys(in: .folded), layout: layout)["e"]).dx, 0)
        XCTAssertGreaterThan(try XCTUnwrap(TypingDecoder.offsets(from: taps.keys(in: .unfolded), layout: layout)["e"]).dx, 0)
        XCTAssertGreaterThan(try XCTUnwrap(TypingDecoder.offsets(from: taps.keys(in: nil), layout: layout)["e"]).dx, 0)
    }

    /// The journal's file gains `placeKeys` only once a place has learned something, and one
    /// written before still loads.
    func testAJournalThatNeverLearnedAPlaceIsWrittenAsBefore() throws {
        var snapshot = TypingJournalSnapshot()
        snapshot.keys["e"] = TypingJournalKeyStats(count: 3, dx: 0.3, dy: 0)
        let plain = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: Any])
        XCTAssertEqual(Set(plain.keys), ["keys", "corrections", "dictationFixes", "dictationOutcomes"])

        snapshot.placeKeys["folded"] = ["e": TypingJournalKeyStats(count: 1, dx: 0.1, dy: 0)]
        XCTAssertEqual(snapshot.tapCount, 4)
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(TypingJournalSnapshot.self, from: data), snapshot)

        let old = Data(#"{"keys":{"e":{"count":3,"dx":0.3,"dy":0}},"corrections":[]}"#.utf8)
        let loaded = try JSONDecoder().decode(TypingJournalSnapshot.self, from: old)
        XCTAssertTrue(loaded.placeKeys.isEmpty)
        XCTAssertEqual(loaded.keys["e"]?.count, 3)
    }

    /// The keys hand each tap to the place they are in: an iPhone's and a Duo's with the
    /// switch off go to the shared averages, the Duo's with it on to its screen's own.
    func testATapTeachesOnlyTheScreenItLandedOn() throws {
        let folder = try learningFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let journal = TypingJournal(directory: folder, settings: TypingJournalSettings(defaults: defaults))
        engine.journal = journal
        engine.learnsPosturesApart = true
        type("hello ")
        XCTAssertEqual(journal.current.keys["l"]?.count, 2, "an iPhone that doesn't fold: the shared averages, switch or not")
        XCTAssertTrue(journal.current.placeKeys.isEmpty)

        fold(engine, to: .cover)
        type("hello ")
        XCTAssertEqual(journal.current.placeKeys["folded"]?["l"]?.count, 2)
        XCTAssertNil(journal.current.placeKeys["unfolded"])
        fold(engine, to: .unfoldedTall)
        type("hello hello ")
        XCTAssertEqual(journal.current.placeKeys["unfolded"]?["l"]?.count, 4)
        XCTAssertEqual(journal.current.placeKeys["folded"]?["l"]?.count, 2, "unfolded taps never reach the folded averages")
        XCTAssertEqual(journal.current.keys["l"]?.count, 2, "what was learned before stays as it was")

        engine.learnsPosturesApart = false
        type("hello ")
        XCTAssertEqual(journal.current.keys["l"]?.count, 4, "off: the Duo's taps are the shared averages' again")
        XCTAssertEqual(journal.current.placeKeys["unfolded"]?["l"]?.count, 4)
    }

    /// Adaptive touch: each place has its own file. Both start as the shared file was, so the
    /// profile learned on a screen goes on there, and what one screen learns afterwards
    /// changes neither the other's file nor the shared one. A reset drops them all.
    func testAdaptiveTouchKeepsAFileForEachPlaceAndBothStartFromTheSharedOne() throws {
        let folder = try learningFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let settings = AdaptiveTouchSettings(defaults: defaults)
        XCTAssertEqual(AdaptiveTouch.fileName(for: nil), AdaptiveTouch.fileName, "no place: the file it always had")
        XCTAssertEqual(AdaptiveTouch.defaultURL(for: nil), AdaptiveTouch.defaultURL)
        let sharedURL = folder.appendingPathComponent(AdaptiveTouch.fileName(for: nil))
        let foldedURL = folder.appendingPathComponent(AdaptiveTouch.fileName(for: .folded))
        let unfoldedURL = folder.appendingPathComponent(AdaptiveTouch.fileName(for: .unfolded))
        XCTAssertEqual(Set([sharedURL, foldedURL, unfoldedURL]).count, 3)
        XCTAssertEqual(
            AdaptiveTouch.defaultURL(for: .folded)?.deletingLastPathComponent(), AdaptiveTouch.defaultURL?.deletingLastPathComponent()
        )

        // Before the switch: one file, taught on the cover screen by thumbs that land right.
        fold(engine, to: .cover)
        let before = AdaptiveTouch(storage: .file(sharedURL), settings: settings)
        engine.adaptiveTouch = before
        try land(before, dx: 0.2)
        XCTAssertTrue(before.isActive)
        let learnedFolded = before.offsets(for: engine.layout)
        XCTAssertGreaterThan(try XCTUnwrap(learnedFolded["e"]).dx, 0)
        before.save()
        AdaptiveTouch.waitForWrites()
        let sharedData = try Data(contentsOf: sharedURL)

        // Folded goes on from it, and has its own file from its first save.
        let folded = AdaptiveTouch(storage: .file(foldedURL), settings: settings, place: .folded, inheriting: sharedURL)
        engine.adaptiveTouch = folded
        assertSameOffsets(folded.offsets(for: engine.layout), learnedFolded, "nothing learned is thrown away")
        XCTAssertFalse(FileManager.default.fileExists(atPath: foldedURL.path))
        folded.save()
        AdaptiveTouch.waitForWrites()
        XCTAssertEqual(try Data(contentsOf: foldedURL).count, AdaptiveTouchModel.byteCount)

        // Unfolded starts from the same file, which holds nothing for its key plane, and
        // learns its own: thumbs that land left.
        fold(engine, to: .unfoldedTall)
        let unfolded = AdaptiveTouch(storage: .file(unfoldedURL), settings: settings, place: .unfolded, inheriting: sharedURL)
        engine.adaptiveTouch = unfolded
        XCTAssertTrue(unfolded.offsets(for: engine.layout).isEmpty, "no profile for this screen yet")
        try land(unfolded, dx: -0.2)
        XCTAssertTrue(unfolded.isActive)
        let learnedUnfolded = unfolded.offsets(for: engine.layout)
        XCTAssertLessThan(try XCTUnwrap(learnedUnfolded["e"]).dx, 0)
        unfolded.save()
        AdaptiveTouch.waitForWrites()

        // Each file holds its own screen's learning; the shared one is as it was.
        XCTAssertEqual(try Data(contentsOf: sharedURL), sharedData, "the shared file is left as it was")
        let foldedAgain = AdaptiveTouch(storage: .file(foldedURL), settings: settings, place: .folded, inheriting: sharedURL)
        XCTAssertTrue(foldedAgain.offsets(for: engine.layout).isEmpty, "the folded file never learned the inner screen")
        fold(engine, to: .cover)
        engine.adaptiveTouch = foldedAgain
        assertSameOffsets(foldedAgain.offsets(for: engine.layout), learnedFolded, "unfolded taps never reach the folded file")
        fold(engine, to: .unfoldedTall)
        let unfoldedAgain = AdaptiveTouch(storage: .file(unfoldedURL), settings: settings, place: .unfolded, inheriting: sharedURL)
        engine.adaptiveTouch = unfoldedAgain
        assertSameOffsets(unfoldedAgain.offsets(for: engine.layout), learnedUnfolded, "the inner screen's own file")

        // Reset touch learning: a place's file from before it is dropped, and the shared
        // file from before it is not inherited again.
        settings.requestReset()
        unfoldedAgain.applyResetIfNeeded()
        XCTAssertFalse(FileManager.default.fileExists(atPath: unfoldedURL.path))
        let foldedAfterReset = AdaptiveTouch(storage: .file(foldedURL), settings: settings, place: .folded, inheriting: sharedURL)
        XCTAssertTrue(foldedAfterReset.model.contexts.allSatisfy { $0.geometry == 0 })
        XCTAssertFalse(FileManager.default.fileExists(atPath: foldedURL.path))
        let neverSaved = AdaptiveTouch(storage: .file(unfoldedURL), settings: settings, place: .unfolded, inheriting: sharedURL)
        XCTAssertTrue(neverSaved.model.contexts.allSatisfy { $0.geometry == 0 }, "a reset is never undone by the shared file")
    }

    /// Without Full Access the averages live in memory only: each place still has its own,
    /// kept while the keyboard is on the other screen.
    func testWithoutFullAccessEachPlaceKeepsItsOwnAveragesInMemory() {
        let settings = AdaptiveTouchSettings(defaults: defaults)
        settings.isEnabled = false
        XCTAssertNil(AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false))
        settings.isEnabled = true
        defer {
            settings.isEnabled = false
            _ = AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false)
        }
        let shared = AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false)
        XCTAssertEqual(shared?.storage, .memory)
        XCTAssertNil(shared?.place)
        XCTAssertTrue(AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false) === shared, "no place: the one it always had")

        let folded = AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false, place: .folded)
        XCTAssertEqual(folded?.place, .folded)
        XCTAssertFalse(folded === shared)
        let unfolded = AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false, place: .unfolded)
        XCTAssertEqual(unfolded?.place, .unfolded)
        XCTAssertFalse(unfolded === folded)
        XCTAssertTrue(
            AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false, place: .folded) === folded,
            "folded again: the cover screen's averages, as they were"
        )
        XCTAssertTrue(AdaptiveTouch.sharedIfEnabled(settings: settings, persistent: false, place: .unfolded) === unfolded)
        XCTAssertTrue(AdaptiveTouch.current === unfolded)
    }

    /// Labs › Swipe with touch learning: off, a swipe is read against the keys as drawn,
    /// whatever was learned; on, against the centres the tap decoder reads taps with, so a
    /// path through where the thumbs land reads as its word, and reads better than against
    /// the drawn centres.
    func testSwipeTypingReadsYourCentresOnlyWithItsSwitchOn() throws {
        let (field, plane) = try swipeKeyboard()
        let keys = plane.engine
        let stock = keys.swipeKeys
        XCTAssertEqual(stock, TypingDecoder.Keys(layout: keys.layout))

        // Learn how I type's offsets: this thumb lands low on the top row.
        var offsets: [Character: CGVector] = [:]
        for letter in "qwertyuiop" { offsets[letter] = CGVector(dx: 0, dy: 0.35 * stock.pitch.height) }
        keys.tapOffsets = offsets
        let learned = try XCTUnwrap(TypingDecoder.Keys(layout: keys.layout, offsets: offsets))
        XCTAssertEqual(keys.autocorrect.decoderKeys, learned, "the tap decoder reads them")
        XCTAssertEqual(keys.swipeKeys, stock, "off: Swipe typing reads the drawn keys")

        keys.swipeReadsTouchLearning = true
        XCTAssertEqual(keys.swipeKeys, learned, "on: the centres the tap decoder reads")
        XCTAssertEqual(try XCTUnwrap(keys.swipeKeys.centres["e"]).y, try XCTUnwrap(stock.centres["e"]).y + 0.35 * stock.pitch.height, accuracy: 0.001)
        XCTAssertEqual(keys.swipeKeys.centres["h"], stock.centres["h"], "a key with nothing learned stays where it is drawn")
        XCTAssertTrue(SwipeDecoder.isStandardQwerty(learned), "still QWERTY to the swipe decoder")

        // The same path, through where this thumb lands on h, e, l, o, read both ways.
        let path = SwipePath.through("hello", keys: learned)
        let decoder = SwipeDecoder(model: try XCTUnwrap(TypingDecoderModel.bundled("en")))
        let withLearning = decoder.decode(path, keys: learned, limit: 8)
        let asDrawn = decoder.decode(path, keys: stock, limit: 8)
        XCTAssertEqual(withLearning.first?.text, "hello")
        let fit = try XCTUnwrap(withLearning.first { $0.text == "hello" }).geo
        if let drawn = asDrawn.first(where: { $0.text == "hello" }) {
            XCTAssertLessThan(fit, drawn.geo, "the path fits the word better against the learned centres")
        }

        // And the key plane types it.
        swipe(points: path, on: plane)
        XCTAssertEqual(field.text, "hello")
        keys.tapOffsets = [:]
        XCTAssertEqual(keys.swipeKeys, stock, "nothing learned: the drawn keys, switch or not")
    }

    /// The same with Adaptive touch: once a profile is in use its centres are the tap
    /// decoder's, and with the switch on the swipe's too. Whatever a profile holds inside
    /// its bounds, the swipe decoder still takes the keys for QWERTY.
    func testSwipeTypingReadsAdaptiveTouchsCentresWithItsSwitchOn() throws {
        let (_, plane) = try swipeKeyboard()
        let keys = plane.engine
        let stock = keys.swipeKeys
        let touch = AdaptiveTouch(storage: .memory, settings: AdaptiveTouchSettings(defaults: defaults))
        keys.adaptiveTouch = touch
        keys.swipeReadsTouchLearning = true
        XCTAssertEqual(keys.swipeKeys, stock, "no profile in use yet: the drawn keys")
        try land(touch, dx: 0.2, dy: 0.15)
        XCTAssertTrue(touch.isActive)
        let personal = try XCTUnwrap(keys.autocorrect.decoderKeys)
        XCTAssertNotEqual(personal, stock)
        XCTAssertEqual(keys.swipeKeys, personal, "on: Adaptive touch's centres")
        XCTAssertGreaterThan(try XCTUnwrap(keys.swipeKeys.centres["e"]).x, try XCTUnwrap(stock.centres["e"]).x)
        XCTAssertTrue(SwipeDecoder.isStandardQwerty(personal))
        keys.swipeReadsTouchLearning = false
        XCTAssertEqual(keys.swipeKeys, stock, "off: the drawn keys")

        // The furthest a profile can pull two keys of one row apart: one thumb a bound low, the other a bound high.
        var extreme: [Character: CGVector] = [:]
        let bound = CGFloat(AdaptiveTouchModel.boundY) * stock.pitch.height
        for (letter, centre) in stock.centres {
            extreme[letter] = CGVector(dx: 0, dy: centre.x < keys.layout.touchAreaFrame.midX ? bound : -bound)
        }
        XCTAssertTrue(SwipeDecoder.isStandardQwerty(try XCTUnwrap(TypingDecoder.Keys(layout: keys.layout, offsets: extreme))))
    }
}
