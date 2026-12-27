import AppKit
import SpacebarCore
import SwiftUI

/// Cleaning as a small game: the disk is a sun, cleanup categories are planets, and what can be
/// cleaned orbits them as junk.
///
/// It has no way of its own to remove anything. Targeting junk changes the same selection as the
/// lists do, and the Clean button opens the same confirmation as everywhere else.
struct SpaceModeView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Keeps the clean's report back while its explosions play.
    @Binding var holdsReport: Bool

    /// The category being visited; nil shows the whole system.
    @State private var place: String?
    @State private var pointedAt: SpaceTarget?
    @State private var pending: PendingClean?
    /// What the last clean was asked to remove here, to match its report with.
    @State private var asked: [CleanItem] = []
    /// Why the last clean skipped things.
    @State private var notes: [URL: String] = [:]
    @State private var notice: String?
    @State private var noticeCount = 0
    @State private var progress = SpaceProgress(history: [])
    @State private var showsRank = false

    var body: some View {
        GeometryReader { proxy in
            let panel = min(280, max(216, proxy.size.width * 0.33))
            ZStack {
                SpaceSceneView(world: SpaceWorld(model: model, place: place, outcome: outcome, notes: notes),
                               insets: NSEdgeInsets(top: 62, left: 0, bottom: place == nil ? 40 : 112, right: panel + 12),
                               reduceMotion: reduceMotion, pointedAt: pointedAt,
                               onPoint: { if pointedAt != $0 { pointedAt = $0 } }, onPick: pick, onKey: key)
                    .accessibilityHidden(true)
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        topBar
                        if model.dryRun { dryRunTag }
                        Spacer(minLength: 0).allowsHitTesting(false)
                        if let notice { noticeTag(notice) }
                        bottomBar
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    SpacePanel(place: place, stops: stops, notes: notes, pointedAt: $pointedAt, visit: visit, toggle: toggle)
                        .frame(width: panel)
                        .frame(maxHeight: .infinity)
                        .spacePlate()
                }
                .padding(12)
                // Always light text on dark plates: space is dark in both appearances.
                .environment(\.colorScheme, .dark)
            }
        }
        .background(Color.black)
        .navigationTitle("Space Mode")
        .cleanConfirmation($pending, model: model)
        .onAppear { progress = SpaceProgress(history: model.cleaningHistory) }
        .onDisappear { holdsReport = false }
        .onChange(of: model.cleaningHistory.first?.id) { _ in updateProgress() }
        .onChange(of: model.cleaning) { cleaning in cleaning ? cleaningStarted() : cleaningEnded() }
        // The category being visited can go away (a deleted rule).
        .onChange(of: model.rules) { _ in if let place, model.category(place) == nil { self.place = nil } }
        .onReceive(NotificationCenter.default.publisher(for: DebugSnapshot.segmentNotification)) { note in
            // Debug hook: "segment:space:<category id>" flies to a planet, "segment:space:" back.
            if let text = note.object as? String, text.hasPrefix("space:") { visit(text == "space:" ? nil : String(text.dropFirst(6))) }
        }
    }

    // MARK: Getting around

    /// Every category, the ones with something to clean first. The order of the list and the arrow keys.
    private var stops: [String] {
        func rank(_ id: String) -> Int {
            switch SpaceWorld.state(of: id, model: model) {
            case .littered: return 0
            case .scanning: return 1
            case .uncharted: return 2
            case .clear: return 3
            }
        }
        return model.categories.map { (id: $0.id, rank: rank($0.id), bytes: model.total($0.id)) }
            .enumerated()
            .sorted { ($0.element.rank, -$0.element.bytes, $0.offset) < ($1.element.rank, -$1.element.bytes, $1.offset) }
            .map(\.element.id)
    }

    private func visit(_ id: String?) {
        guard id == nil || model.category(id!) != nil, id != place else { return }
        // Coming back, the planet you left stays marked.
        pointedAt = id == nil ? place.map(SpaceTarget.planet) : nil
        notes = [:]
        notice = nil
        place = id
        if let id, let category = model.category(id) { announce(category.name) }
    }

    private func pick(_ target: SpaceTarget) {
        switch target {
        case .planet(let id): visit(id)
        case .junk(let url): if let item = item(url) { toggle(item) }
        }
    }

    private func item(_ url: URL) -> CleanItem? { place.flatMap { model.items($0).first { $0.url == url } } }

    /// Targets a piece of junk, or lets it go again. This is the app's own selection.
    private func toggle(_ item: CleanItem) {
        guard item.isSelectable else { return say("\(item.name): \(SpaceWorld.lockReason(item))") }
        model.setSelected(!model.selection.contains(item.url), items: [item])
        notes[item.url] = nil
    }

    private func key(_ key: SpaceSceneView.Key) {
        switch key {
        case .back: visit(nil)
        case .previous: step(-1)
        case .next: step(1)
        case .open, .toggle: if let pointedAt { pick(pointedAt) } else { step(1) }
        }
    }

    private func step(_ by: Int) {
        let all: [SpaceTarget] = place.map { place in model.items(place).sorted { $0.size > $1.size }.map { .junk($0.url) } } ?? stops.map { .planet($0) }
        guard !all.isEmpty else { return }
        let index = pointedAt.flatMap(all.firstIndex).map { ($0 + by + all.count) % all.count } ?? 0
        pointedAt = all[index]
        switch all[index] {
        case .planet(let id): announce(model.category(id)?.name ?? "")
        case .junk(let url): announce(item(url)?.name ?? "")
        }
    }

    // MARK: Cleaning

    /// What the scene should play, taken from the report. Reports about something else don't count.
    private var outcome: SpaceWorld.Outcome? {
        guard let report = model.report, !asked.isEmpty, !model.showingCachedResults, !report.emptiedTrash, report.restoredItems.isEmpty,
              report.deletedBytes + report.trashedBytes > 0 || report.photosCount > 0 else { return nil }
        return SpaceWorld.Outcome(id: report.id, simulated: report.dryRun, removed: Set(report.removed))
    }

    private func cleaningStarted() {
        notes = [:]
        notice = nil
        holdsReport = !reduceMotion && !asked.isEmpty
    }

    private func cleaningEnded() {
        guard let report = model.report, !asked.isEmpty else { holdsReport = false; return }
        let removed = Set(report.removed)
        for item in asked where !removed.contains(item.url) {
            if let skip = report.skipped.first(where: { $0.name == item.name }) { notes[item.url] = String(localized: "Skipped: \(skip.reason)") }
        }
        let count = report.dryRun ? asked.count : asked.filter { removed.contains($0.url) }.count
        if report.dryRun {
            say(String(localized: "Simulation only. Nothing was removed."))
        } else if count > 0 {
            say(String(localized: "Cleared \(count) pieces of junk"))
        }
        guard holdsReport else { return finishCleaning() }
        DispatchQueue.main.asyncAfter(deadline: .now() + SpaceEngine.showLength(pieces: count)) { finishCleaning() }
    }

    private func finishCleaning() {
        holdsReport = false
        asked = []
    }

    private func updateProgress() {
        let before = progress.rank
        progress = SpaceProgress(history: model.cleaningHistory)
        if progress.rank.rawValue > before.rawValue { say(String(localized: "New rank: \(progress.rank.title)")) }
    }

    // MARK: Messages

    private func say(_ text: String) {
        notice = text
        noticeCount += 1
        let current = noticeCount
        announce(text)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if noticeCount == current { notice = nil } }
    }

    private func announce(_ text: String) {
        guard let window = NSApp.mainWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: HUD

    private var topBar: some View {
        HStack(alignment: .center, spacing: 10) {
            if let place, let category = model.category(place) {
                Button { visit(nil) } label: {
                    Label("Back", systemImage: "chevron.left").labelStyle(.iconOnly).frame(width: 22, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Back to the solar system (Esc)")
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.name).font(.headline).lineLimit(1)
                    Text(model.results[place] == nil ? SpaceWorld.caption(.uncharted, bytes: 0) : ByteFormat.string(model.total(place)))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                SafetyTag(safety: category.safety).fixedSize()
            } else {
                Button { showsRank.toggle() } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "star.circle.fill").font(.title2).foregroundStyle(Color(red: 1, green: 0.78, blue: 0.36))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(progress.rank.title).font(.headline).lineLimit(1)
                            ProgressView(value: progress.fraction).progressViewStyle(.linear).controlSize(.small)
                                .tint(Color(red: 1, green: 0.66, blue: 0.3)).frame(width: 110)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Your rank and achievements")
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text("Rank: \(progress.rank.title)"))
                .accessibilityAction { showsRank.toggle() }
                .popover(isPresented: $showsRank, arrowEdge: .bottom) { SpaceRankView(progress: progress) }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .spacePlate()
    }

    private var dryRunTag: some View {
        Label("Dry Run: nothing gets removed", systemImage: "eye")
            .font(.callout.weight(.medium))
            .foregroundStyle(Color(red: 0.5, green: 0.9, blue: 1))
            .padding(.horizontal, 10).padding(.vertical, 5)
            .spacePlate()
    }

    private func noticeTag(_ text: String) -> some View {
        Text(text).font(.callout.weight(.medium)).lineLimit(3)
            .padding(.horizontal, 12).padding(.vertical, 7)
            .spacePlate()
            .transition(.opacity)
    }

    @ViewBuilder private var bottomBar: some View {
        if let place, let category = model.category(place) {
            if !model.items(place).isEmpty { cleanBar(category) }
        } else {
            Text("Click a planet to fly there. Drag to look around, scroll to zoom.")
                .font(.callout).foregroundStyle(Color.white.opacity(0.85)).lineLimit(2)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .spacePlate()
        }
    }

    private func cleanBar(_ category: CleanCategory) -> some View {
        let targets = model.selectedItems(category.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label("\(targets.count) targeted · \(ByteFormat.string(targets.reduce(0) { $0 + $1.size }))", systemImage: "scope")
                    .font(.headline.monospacedDigit())
                Spacer(minLength: 8)
                Text(category.mode == .permanent ? "Cleaning deletes these immediately." : "Cleaning moves these to the Trash.")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.trailing)
            }
            HStack(spacing: 8) {
                if !model.suggestedItems(category).isEmpty {
                    Button("Target Suggested") { model.selectSuggested(category) }
                        .help("Target just what Spacebar suggests cleaning here")
                }
                Button("Clear Targets") { model.setSelected(false, items: model.items(category.id)) }
                    .disabled(targets.isEmpty)
                Spacer(minLength: 8)
                if model.cleaning { ProgressView().controlSize(.small) }
                // Opens the confirmation; only that can start a clean.
                Button(model.dryRun ? "Simulate Clean" : "Clean") {
                    asked = targets
                    pending = PendingClean(pairs: targets.map { ($0, category) })
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.80, green: 0.32, blue: 0.06))
                .disabled(targets.isEmpty || model.cleaning)
            }
        }
        .padding(12)
        .spacePlate()
    }
}

extension View {
    /// The dark see-through plate behind everything in the HUD.
    func spacePlate() -> some View {
        background(Color(red: 0.03, green: 0.045, blue: 0.09).opacity(0.86), in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).strokeBorder(Color(red: 0.45, green: 0.62, blue: 1).opacity(0.24)))
    }
}
