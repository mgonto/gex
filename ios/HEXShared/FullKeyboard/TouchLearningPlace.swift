import CoreGraphics
import Foundation

/// Settings › Labs › Learn folded and unfolded separately (off by default, shown on a foldable
/// iPhone only): the two places an iPhone Duo's taps are learned in, one for each screen.
/// Each has its own tap averages in Learn how I type's journal
/// (`TypingJournalSnapshot.placeKeys`) and its own Adaptive touch file
/// (`AdaptiveTouch.fileName(for:)`), and reads and updates only those. Every other iPhone,
/// and the Duo with the switch off, has no place: one shared learning, as before.
nonisolated enum TouchLearningPlace: String, CaseIterable, Sendable {
    /// The Duo folded: its cover screen, either way up.
    case folded
    /// The Duo unfolded: its inner screen, upright or turned, split or joined.
    case unfolded

    /// The most taps on a letter that what was learned before the switch counts as in a
    /// place's own average (`TypingJournalTaps.keys(in:)`). Both places start from it, and
    /// a place's own taps on a letter weigh as much once there are this many.
    static let inheritedTaps = 60
}

extension KeyboardPosture {
    /// The place this posture's taps are learned in with Labs › Learn folded and unfolded
    /// separately on; nil on an iPhone that doesn't fold. The posture is the screen the
    /// keyboard's window is on (`KeyboardPosture.current`), not the hinge's angle: a Duo
    /// half open counts as the screen iOS shows the keyboard on.
    var learningPlace: TouchLearningPlace? {
        switch self {
        case .phone: nil
        case .cover: .folded
        case .unfoldedWide, .unfoldedTall: .unfolded
        }
    }
}

extension TypingJournalKeyStats {
    mutating func add(_ other: TypingJournalKeyStats) {
        count += other.count
        dx += other.dx
        dy += other.dy
    }
}

/// Learn how I type's tap averages by letter: the shared ones, and each learning place's own
/// (`TouchLearningPlace.rawValue`, then the letter).
nonisolated struct TypingJournalTaps: Equatable, Sendable {
    var shared: [String: TypingJournalKeyStats] = [:]
    var places: [String: [String: TypingJournalKeyStats]] = [:]

    var isEmpty: Bool { shared.isEmpty && places.values.allSatisfy(\.isEmpty) }

    /// One more tap (or several, summed) on `letter`: in `place`'s own averages, or with no
    /// place in the shared ones. Never both.
    mutating func add(_ stats: TypingJournalKeyStats, to letter: String, in place: TouchLearningPlace?) {
        if let place {
            places[place.rawValue, default: [:]][letter, default: TypingJournalKeyStats()].add(stats)
        } else {
            shared[letter, default: TypingJournalKeyStats()].add(stats)
        }
    }

    mutating func add(_ other: TypingJournalTaps) {
        for (letter, stats) in other.shared {
            shared[letter, default: TypingJournalKeyStats()].add(stats)
        }
        for (place, letters) in other.places {
            for (letter, stats) in letters {
                places[place, default: [:]][letter, default: TypingJournalKeyStats()].add(stats)
            }
        }
    }

    /// The averages the keys read in `place`. With no place, the shared ones as they are.
    /// In a place, its own taps on top of what was learned before the switch, which counts
    /// as at most `TouchLearningPlace.inheritedTaps` taps a letter at its average: nothing
    /// learned is thrown away, both places start from it, and each moves to where its own
    /// taps land as they come. The other place's taps are never read.
    func keys(in place: TouchLearningPlace?) -> [String: TypingJournalKeyStats] {
        guard let place else { return shared }
        var out = places[place.rawValue] ?? [:]
        for (letter, before) in shared where before.count > 0 {
            let taps = min(before.count, TouchLearningPlace.inheritedTaps)
            let scale = Double(taps) / Double(before.count)
            out[letter, default: TypingJournalKeyStats()].add(
                TypingJournalKeyStats(count: taps, dx: before.dx * scale, dy: before.dy * scale)
            )
        }
        return out
    }
}

extension TypingJournalSnapshot {
    var taps: TypingJournalTaps {
        get { TypingJournalTaps(shared: keys, places: placeKeys) }
        set {
            keys = newValue.shared
            placeKeys = newValue.places
        }
    }
}

extension AdaptiveTouch {
    /// Adaptive touch's file for `place`; with no place, the one it always had.
    nonisolated static func fileName(for place: TouchLearningPlace?) -> String {
        place.map { "adaptive-touch-v2-\($0.rawValue).bin" } ?? fileName
    }

    /// Where `place`'s file is kept, beside the shared one (`defaultURL`).
    nonisolated static func defaultURL(for place: TouchLearningPlace?) -> URL? {
        defaultURL.map { $0.deletingLastPathComponent().appendingPathComponent(fileName(for: place)) }
    }
}

@MainActor
extension FullKeyboardEngine {
    /// Where this keyboard's taps are learned now: the Duo's screen with Labs › Learn folded
    /// and unfolded separately on, else nowhere of its own (the shared learning).
    var learningPlace: TouchLearningPlace? {
        learnsPosturesApart ? posture.learningPlace : nil
    }
}
