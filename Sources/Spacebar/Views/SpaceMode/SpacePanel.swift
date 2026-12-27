import AppKit
import SpacebarCore
import SwiftUI

/// The list beside the scene: every planet, or everything around the one being visited.
/// It does all that clicking in the scene does, for VoiceOver and the keyboard.
struct SpacePanel: View {
    @EnvironmentObject private var model: AppModel
    let place: String?
    let stops: [String]
    let notes: [URL: String]
    @Binding var pointedAt: SpaceTarget?
    let visit: (String?) -> Void
    let toggle: (CleanItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let place, let category = model.category(place) {
                planet(category)
            } else {
                system
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 11))
    }

    // MARK: The whole system

    private var system: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Star Chart").font(.headline).accessibilityAddTraits(.isHeader)
                if let space = model.space {
                    Text("\(ByteFormat.string(space.available)) available of \(ByteFormat.string(space.total))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            Divider()
            list(stops.map { SpaceTarget.planet($0) }) { target in
                if case .planet(let id) = target, let category = model.category(id) { stop(category) }
            }
        }
    }

    private func stop(_ category: CleanCategory) -> some View {
        let state = SpaceWorld.state(of: category.id, model: model)
        return Button { visit(category.id) } label: {
            HStack(spacing: 8) {
                Image(systemName: category.icon).frame(width: 18).foregroundStyle(tint(state))
                Text(category.name).lineLimit(1)
                Spacer(minLength: 4)
                Text(SpaceWorld.caption(state, bytes: model.total(category.id)))
                    .font(.caption.monospacedDigit()).foregroundStyle(tint(state)).lineLimit(1).layoutPriority(1)
            }
            .spaceRow(pointed: pointedAt == .planet(category.id))
        }
        .buttonStyle(.plain)
        .onHover { point(.planet(category.id), $0) }
        .accessibilityHint(Text("Fly to this planet"))
    }

    private func tint(_ state: SpaceWorld.PlanetState) -> Color {
        switch state {
        case .littered: return Color(red: 1, green: 0.78, blue: 0.45)
        case .scanning: return Color(red: 0.45, green: 1, blue: 0.9)
        case .uncharted: return Color(red: 0.55, green: 0.82, blue: 1)
        case .clear: return Color(red: 0.5, green: 0.95, blue: 0.6)
        }
    }

    // MARK: One planet

    @ViewBuilder private func planet(_ category: CleanCategory) -> some View {
        let items = model.items(category.id).sorted { $0.size > $1.size }
        VStack(alignment: .leading, spacing: 6) {
            Text(category.summary).font(.callout).foregroundStyle(Color.white.opacity(0.85)).fixedSize(horizontal: false, vertical: true)
            if items.count > SpaceLayout.maxJunk {
                Text("The \(SpaceLayout.maxJunk) largest are in orbit. \(items.count - SpaceLayout.maxJunk) more are only in this list.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if category.needsFullDiskAccess && model.fullDiskAccess != true {
                Text("macOS hides this location from apps without Full Disk Access.").font(.caption).foregroundStyle(.orange)
                Button("Open System Settings") { FullDiskAccess.openSettings() }.controlSize(.small)
            }
            Button { NotificationCenter.default.post(name: GuideNavigation.openCategory, object: category.id) } label: {
                Label("Open as a List", systemImage: "list.bullet")
            }
            .controlSize(.small)
            .help("Leave Space Mode and open this category's page")
        }
        .padding(12)
        Divider()
        if model.results[category.id] == nil {
            survey(category)
        } else if items.isEmpty {
            VStack(spacing: 8) {
                Image(systemName: "leaf.circle.fill").font(.system(size: 34)).foregroundStyle(tint(.clear))
                Text("Nothing to clean here").foregroundStyle(Color.white.opacity(0.85))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let byURL = Dictionary(items.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
            list(items.map { SpaceTarget.junk($0.url) }) { target in
                if case .junk(let url) = target, let item = byURL[url] { junk(item, in: category) }
            }
        }
    }

    /// An uncharted planet: nothing is known until it's scanned.
    private func survey(_ category: CleanCategory) -> some View {
        VStack(spacing: 12) {
            if model.scanning.contains(category.id) {
                ProgressView("Scanning…")
            } else {
                Text(category.onDemand ? "This scan reads your personal folders, so macOS may ask for permission."
                     : "Run a scan to see what can be cleaned.")
                    .foregroundStyle(Color.white.opacity(0.85)).multilineTextAlignment(.center)
                Button("Scan \(category.name)") { model.scan(category) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func junk(_ item: CleanItem, in category: CleanCategory) -> some View {
        let targeted = model.selection.contains(item.url)
        let orange = Color(red: 1, green: 0.62, blue: 0.3)
        return Button { toggle(item) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: !item.isSelectable ? "lock.fill" : targeted ? "scope" : "circle")
                    .frame(width: 16).foregroundStyle(targeted ? orange : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    if let note = notes[item.url] {
                        Text(note).font(.caption).foregroundStyle(orange).lineLimit(6)
                    } else if !item.isSelectable {
                        Text(SpaceWorld.lockReason(item)).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    } else if model.isSuggested(item, in: category) {
                        Text("Suggested").font(.caption).foregroundStyle(tint(.clear))
                    } else if let detail = item.detail {
                        Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }
                Spacer(minLength: 4)
                Text(ByteFormat.string(item.size)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).layoutPriority(1)
            }
            .spaceRow(pointed: pointedAt == .junk(item.url))
        }
        .buttonStyle(.plain)
        .onHover { point(.junk(item.url), $0) }
        .help(item.url.isFileURL ? item.url.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") : item.name)
        .accessibilityAddTraits(targeted ? .isSelected : [])
        .accessibilityHint(!item.isSelectable ? Text(SpaceWorld.lockReason(item))
                           : targeted ? Text("Selected. Activate to deselect.") : Text("Activate to select."))
        .contextMenu {
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }.disabled(!item.url.isFileURL)
        }
    }

    // MARK: Shared

    private func point(_ target: SpaceTarget, _ inside: Bool) {
        if inside { pointedAt = target } else if pointedAt == target { pointedAt = nil }
    }

    /// Follows the arrow keys and what's pointed at in the scene.
    private func list<Row: View>(_ targets: [SpaceTarget], @ViewBuilder row: @escaping (SpaceTarget) -> Row) -> some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) { ForEach(targets, id: \.self) { row($0) } }.padding(6)
            }
            .onChange(of: pointedAt) { target in if let target { scroll.scrollTo(target) } }
        }
    }
}

private extension View {
    func spaceRow(pointed: Bool) -> some View {
        padding(.horizontal, 7).padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.4, green: 0.65, blue: 1).opacity(pointed ? 0.24 : 0), in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
    }
}

/// Rank and achievements. Everything here is worked out from History.
struct SpaceRankView: View {
    let progress: SpaceProgress

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(progress.rank.title).font(.title3.weight(.semibold))
                ProgressView(value: progress.fraction)
                if let next = progress.rank.next {
                    Text("\(ByteFormat.string(progress.bytes)) cleaned. \(next.title) starts at \(ByteFormat.string(next.threshold)).")
                } else {
                    Text("\(ByteFormat.string(progress.bytes)) cleaned. That's the highest rank.")
                }
                Text("Counts what the cleans in History deleted or moved to the Trash. There's no hurry: clean when it's worth it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            ForEach(SpaceProgress.Achievement.allCases) { achievement in
                let earned = progress.earned.contains(achievement)
                HStack(spacing: 10) {
                    Image(systemName: earned ? achievement.icon : "circle.dashed")
                        .frame(width: 22).foregroundStyle(earned ? Color.orange : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(achievement.title).fontWeight(earned ? .medium : .regular)
                        Text(achievement.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue(earned ? Text("Earned") : Text("Not earned yet"))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(16)
        .frame(width: 330)
    }
}
