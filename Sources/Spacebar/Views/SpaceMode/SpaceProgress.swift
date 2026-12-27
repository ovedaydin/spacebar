import Foundation

/// Rank and achievements, worked out from the cleaning history each time and stored nowhere.
/// Nothing here rewards removing more than Spacebar suggests, and nothing expires.
struct SpaceProgress: Equatable {
    enum Rank: Int, CaseIterable {
        case cadet, pilot, navigator, commander, captain, admiral, keeper

        /// Bytes cleaned to reach it.
        var threshold: Int64 {
            switch self {
            case .cadet: return 0
            case .pilot: return 1_000_000_000
            case .navigator: return 5_000_000_000
            case .commander: return 20_000_000_000
            case .captain: return 50_000_000_000
            case .admiral: return 100_000_000_000
            case .keeper: return 250_000_000_000
            }
        }

        var title: String {
            switch self {
            case .cadet: return String(localized: "Cadet")
            case .pilot: return String(localized: "Pilot")
            case .navigator: return String(localized: "Navigator")
            case .commander: return String(localized: "Commander")
            case .captain: return String(localized: "Captain")
            case .admiral: return String(localized: "Admiral")
            case .keeper: return String(localized: "Keeper of the Stars")
            }
        }

        var next: Rank? { Rank(rawValue: rawValue + 1) }

        static func reached(with bytes: Int64) -> Rank {
            allCases.last { bytes >= $0.threshold } ?? .cadet
        }
    }

    enum Achievement: String, CaseIterable, Identifiable {
        case firstClean, smallStep, wayBack, caches, logs, explorer, autopilot, farewell

        var id: String { rawValue }

        var icon: String {
            switch self {
            case .firstClean: return "flag.fill"
            case .smallStep: return "leaf.fill"
            case .wayBack: return "arrow.uturn.backward"
            case .caches: return "archivebox.fill"
            case .logs: return "doc.text.fill"
            case .explorer: return "binoculars.fill"
            case .autopilot: return "gearshape.fill"
            case .farewell: return "hand.wave.fill"
            }
        }

        var title: String {
            switch self {
            case .firstClean: return String(localized: "First Contact")
            case .smallStep: return String(localized: "One Small Step")
            case .wayBack: return String(localized: "Way Back Home")
            case .caches: return String(localized: "Cache Sweeper")
            case .logs: return String(localized: "Captain's Log")
            case .explorer: return String(localized: "Deep Space Explorer")
            case .autopilot: return String(localized: "Autopilot")
            case .farewell: return String(localized: "Farewell, Old Friend")
            }
        }

        var detail: String {
            switch self {
            case .firstClean: return String(localized: "Finish your first clean")
            case .smallStep: return String(localized: "Clean less than 100 MB. Small cleans count too.")
            case .wayBack: return String(localized: "Move something to the Trash, where you can still put it back")
            case .caches: return String(localized: "Clean an app's cache")
            case .logs: return String(localized: "Clean old logs")
            case .explorer: return String(localized: "Clean something you found in Space Explorer")
            case .autopilot: return String(localized: "Let automatic cleaning do a clean")
            case .farewell: return String(localized: "Uninstall an app with its leftovers")
            }
        }

        func isEarned(by record: CleaningRecord) -> Bool {
            let removedSomething = !record.items.isEmpty || record.photos > 0
            guard removedSomething else { return false }
            switch self {
            case .firstClean: return true
            case .smallStep: return record.freedBytes + record.trashedBytes < 100_000_000
            case .wayBack: return record.items.contains { $0.trashed != nil }
            case .caches: return record.items.contains { $0.original.contains("/Library/Caches/") }
            case .logs: return record.items.contains { $0.original.contains("/Library/Logs/") }
            case .explorer: return record.source == .explorer
            case .autopilot: return record.source == .automatic
            case .farewell: return record.source == .uninstall
            }
        }
    }

    /// Everything deleted or moved to the Trash, in the cleans History remembers.
    let bytes: Int64
    let cleans: Int
    let earned: Set<Achievement>

    init(history: [CleaningRecord]) {
        bytes = history.reduce(0) { $0 + max(0, $1.freedBytes) + max(0, $1.trashedBytes) }
        cleans = history.count
        earned = Set(Achievement.allCases.filter { achievement in history.contains(where: achievement.isEarned) })
    }

    var rank: Rank { .reached(with: bytes) }

    /// How far to the next rank, 0 to 1 (1 at the top).
    var fraction: Double {
        guard let next = rank.next else { return 1 }
        return Double(bytes - rank.threshold) / Double(next.threshold - rank.threshold)
    }
}
