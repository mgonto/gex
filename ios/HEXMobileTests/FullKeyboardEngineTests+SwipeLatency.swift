import QuartzCore
import UIKit
import XCTest
@testable import HEX

extension FullKeyboardEngineTests {
    /// What a swipe costs at the key plane with the keys' own language alone, and with one and
    /// two more read beside it (Settings › Labs › Swipe in all languages reads the path once
    /// per language). Prints `GONTEX-BENCH-SWIPE`, one line per number of languages: the whole
    /// gesture and the lift that decodes it, in milliseconds, how many of the words its
    /// languages have came out right, and a checksum of everything typed, so two builds are
    /// compared for speed only once they type the same words. Half the words are Spanish, so
    /// English alone is held to the English half.
    func testSwipeLatencyWithOneTwoAndThreeLanguages() throws {
        let english = [
            "thanks", "tomorrow", "because", "people", "should", "morning", "really", "between", "another", "question",
            "together", "important", "something", "already", "weekend", "through", "little", "always", "problem", "meeting",
        ]
        let spanish = [
            "gracias", "porque", "entonces", "también", "ahora", "trabajo", "siempre", "bueno", "quiero", "tiempo",
            "mucho", "después", "nosotros", "pregunta", "semana", "familia", "nunca", "puede", "tenemos", "nada",
        ]
        let words = zip(english, spanish).flatMap { [$0, $1] }
        func percentile(_ sorted: [Double], _ p: Double) -> Double {
            sorted[min(sorted.count - 1, max(0, Int((Double(sorted.count - 1) * p).rounded())))]
        }
        for others: [KeyboardLanguage] in [[], [.spanish], [.spanish, .french]] {
            let (field, plane) = try multilingualSwipeKeyboard(others: others)
            var gesture: [Double] = []
            var lift: [Double] = []
            var typed: [String] = []
            for round in 0..<6 {
                for word in words {
                    while field.hasText { field.deleteBackward() }
                    plane.engine.textDidChange()
                    let points = SwipePath.through(word, keys: plane.engine.swipeKeys)
                    let start = CACurrentMediaTime()
                    swipe(points: points, on: plane, lift: false)
                    let lifting = CACurrentMediaTime()
                    plane.ended(id: 50, sample: sample(points[points.count - 1]))
                    let end = CACurrentMediaTime()
                    // The first round loads and warms; it says what was typed.
                    if round == 0 {
                        typed.append(field.text.trimmingCharacters(in: .whitespaces))
                    } else {
                        gesture.append((end - start) * 1_000)
                        lift.append((end - lifting) * 1_000)
                    }
                }
            }
            gesture.sort()
            lift.sort()
            var checksum: UInt64 = 0xcbf2_9ce4_8422_2325
            for byte in typed.joined(separator: "|").utf8 {
                checksum = (checksum ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
            }
            let known = Set(others.isEmpty ? english : words)
            let right = zip(typed, words).filter { known.contains($0.1) && $0.0.lowercased() == $0.1 }.count
            print(String(
                format: "GONTEX-BENCH-SWIPE languages=%d swipes=%d right=%d/%d gesture_p50_ms=%.3f gesture_p95_ms=%.3f lift_p50_ms=%.3f lift_p95_ms=%.3f checksum=%016llx",
                others.count + 1, gesture.count, right, known.count,
                percentile(gesture, 0.5), percentile(gesture, 0.95), percentile(lift, 0.5), percentile(lift, 0.95), checksum
            ))
            XCTAssertGreaterThanOrEqual(right, known.count - 2, "\(others.count + 1) languages typed \(typed)")
        }
    }
}
