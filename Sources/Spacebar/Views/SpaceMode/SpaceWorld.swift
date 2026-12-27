import Foundation
import SpacebarCore

/// What the 3D scene shows, as plain values. The view makes one from the model whenever something
/// changes; the scene compares it with the last one and animates the difference.
struct SpaceWorld: Equatable {
    enum PlanetState: Equatable {
        /// Not scanned yet.
        case uncharted
        case scanning
        /// Scanned, nothing found.
        case clear
        case littered
    }

    struct Planet: Equatable, Identifiable {
        let id: String
        let name: String
        let caption: String
        let bytes: Int64
        let state: PlanetState
        var isPlanet = false
    }

    enum JunkState: Equatable { case idle, targeted, locked }

    struct Junk: Equatable, Identifiable {
        let id: URL
        let name: String
        let caption: String
        let bytes: Int64
        let state: JunkState
    }

    /// What a finished clean did. Real cleans list what the report says was removed;
    /// a dry run removed nothing, so nothing may disappear.
    struct Outcome: Equatable {
        let id: UUID
        let simulated: Bool
        let removed: Set<URL>
    }

    /// Everything but the Trash, which floats around the sun instead.
    var planets: [Planet] = []
    var diskName = ""
    var diskCaption = ""
    /// Used part of the startup disk, 0 to 1.
    var diskUsed: Double = 0
    var trashName = ""
    var trashCaption = ""
    var trashBytes: Int64 = 0
    /// The place being visited: a category id ("trash" is at the sun), or nil for the whole system.
    var place: String?
    /// Largest first, at most `SpaceLayout.maxJunk`.
    var junk: [Junk] = []
    var outcome: Outcome?

    static let trashID = "trash"
}

extension SpaceWorld {
    /// `notes`: why the last clean skipped an item, shown instead of its size.
    @MainActor
    init(model: AppModel, place: String?, outcome: Outcome? = nil, notes: [URL: String] = [:]) {
        self.place = place
        self.outcome = outcome
        var planets = model.categories.filter { $0.id != Self.trashID }.map { category -> Planet in
            let state = Self.state(of: category.id, model: model)
            let bytes = model.total(category.id)
            return Planet(id: category.id, name: category.name, caption: Self.caption(state, bytes: bytes),
                          bytes: bytes, state: state)
        }
        // The largest finds are the big planets; the rest wait on the outer belt.
        let largest = planets.filter { $0.state == .littered || $0.bytes > 0 }
            .sorted { $0.bytes > $1.bytes }.prefix(SpaceLayout.maxPlanets).map(\.id)
        for index in planets.indices where largest.contains(planets[index].id) { planets[index].isPlanet = true }
        self.planets = planets

        diskName = Self.diskName
        if let space = model.space {
            diskCaption = String(localized: "\(ByteFormat.string(space.available)) available")
            diskUsed = Double(space.total - space.available) / Double(max(1, space.total))
        }
        trashName = model.category(Self.trashID)?.name ?? ""
        let known = model.results[Self.trashID] != nil
        trashBytes = known ? model.total(Self.trashID) : model.trashBytes ?? 0
        trashCaption = known || trashBytes > 0 ? ByteFormat.string(trashBytes) : Self.caption(.uncharted, bytes: 0)

        if let place {
            junk = model.items(place).sorted { $0.size > $1.size }.prefix(SpaceLayout.maxJunk).map { item in
                Junk(id: item.url, name: item.name, caption: notes[item.url] ?? (item.isSelectable ? ByteFormat.string(item.size) : Self.lockReason(item)),
                     bytes: item.size,
                     state: !item.isSelectable ? .locked : model.selection.contains(item.url) ? .targeted : .idle)
            }
        }
    }

    @MainActor
    static func state(of id: String, model: AppModel) -> PlanetState {
        // A rescan keeps showing the last results until the new ones are in.
        guard model.results[id] != nil else { return model.scanning.contains(id) ? .scanning : .uncharted }
        return model.items(id).isEmpty ? .clear : .littered
    }

    static func caption(_ state: PlanetState, bytes: Int64) -> String {
        switch state {
        case .uncharted: return String(localized: "Uncharted")
        case .scanning: return String(localized: "Scanning…")
        case .clear: return String(localized: "All clear")
        case .littered: return ByteFormat.string(bytes)
        }
    }

    /// Why an item can't be targeted.
    static func lockReason(_ item: CleanItem) -> String {
        if let reason = item.lockedReason { return reason }
        if let owner = item.owner { return String(localized: "\(Cleaner.appName(owner)) is running. Quit it first.") }
        return String(localized: "In use")
    }

    /// Read once: asking the file system on every update would be wasteful.
    private static let diskName: String = (try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey]))?
        .volumeLocalizedName ?? "Macintosh HD"
}
