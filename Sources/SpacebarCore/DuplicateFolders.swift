import CryptoKit
import Foundation

/// Whole folders that are copies of each other (old project copies, "Photos (1)", backups of
/// backups). Fingerprints are built bottom-up from names, sizes and subfolders; candidates are then
/// compared byte by byte, and only space that deleting would really free counts (APFS clones don't).
enum DuplicateFolders {
    struct Group {
        let keep: URL
        let copies: [(url: URL, freed: Int64)]
    }

    static let skipped: Set<String> = ["Library", "node_modules", ".git", "Pods", "DerivedData", ".build", "build", "target"]

    static func find(home: URL, minSize: Int64 = 50_000_000, cancel: CancelToken? = nil) -> [Group] {
        // List everything first (in parallel), then fingerprint in memory.
        struct Child { let name: String, isFolder: Bool, size: Int64 }
        let lock = NSLock()
        var tree: [String: [Child]] = [:]
        FolderWalk.walk(home, cancel: cancel) { folder in
            var children: [Child] = []
            var subfolders: [FolderEntry] = []
            for entry in folder.entries where !entry.isHidden {
                if entry.kind == .folder {
                    guard !skipped.contains(entry.name), !FolderWalk.isPackage(entry, in: folder) else { continue }
                    subfolders.append(entry)
                    children.append(Child(name: entry.name, isFolder: true, size: 0))
                } else if entry.kind != .link {
                    children.append(Child(name: entry.name, isFolder: false, size: entry.size))
                }
            }
            children.sort { $0.name < $1.name }
            lock.withLock { tree[folder.path] = children }
            return subfolders
        }

        var bySignature: [Data: [(url: URL, size: Int64)]] = [:]
        // A folder's fingerprint covers its files (name and size) and its subfolders' fingerprints,
        // so equal fingerprints mean equal trees.
        func fingerprint(_ folder: String, depth: Int) -> (Data, Int64)? {
            guard cancel?.isCancelled != true, let children = tree[folder] else { return nil }
            var hasher = SHA256()
            var total: Int64 = 0
            for child in children {
                if child.isFolder {
                    guard let (sub, size) = fingerprint(folder + "/" + child.name, depth: depth + 1) else { continue }
                    hasher.update(data: Data("d:\(child.name):".utf8)); hasher.update(data: sub)
                    total += size
                } else {
                    hasher.update(data: Data("f:\(child.name):\(child.size);".utf8))
                    total += child.size
                }
            }
            let signature = Data(hasher.finalize())
            if depth > 0 && total >= minSize {
                bySignature[signature, default: []].append((URL(fileURLWithPath: folder, isDirectory: true), total))
            }
            return (signature, total)
        }
        _ = fingerprint(home.path, depth: 0)

        let homePath = home.path
        var groups: [Group] = []
        var reported: [String] = []
        // Largest first, so a duplicate folder's subfolders aren't reported again. A folder holding only
        // another folder is as large as that one: then the outer one (shorter path) goes first.
        func order(_ members: [(url: URL, size: Int64)]) -> (Int64, Int) { (-members[0].size, members.map(\.url.path.count).min() ?? 0) }
        for members in bySignature.values.filter({ $0.count > 1 }).sorted(by: { order($0) < order($1) }) {
            if cancel?.isCancelled == true { break }
            let fresh = members.filter { member in
                let path = member.url.path
                // Under a reported folder, or around one of the same size (larger ones came earlier).
                return !reported.contains { path == $0 || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }
            }
            guard fresh.count > 1 else { continue }
            // Same names and sizes can still differ in content: split into truly identical clusters.
            var clusters: [[URL]] = []
            for member in fresh {
                if let index = clusters.firstIndex(where: { sameContents($0[0], member.url) }) {
                    clusters[index].append(member.url)
                } else {
                    clusters.append([member.url])
                }
            }
            for cluster in clusters where cluster.count > 1 {
                let ranked = cluster.sorted { score($0, home: homePath) < score($1, home: homePath) }
                let copies = ranked.dropFirst().compactMap { url -> (url: URL, freed: Int64)? in
                    let freed = reclaimable(url)
                    return freed >= minSize / 2 ? (url, freed) : nil // mostly clones: deleting frees little
                }
                guard !copies.isEmpty else { continue }
                groups.append(Group(keep: ranked[0], copies: copies))
                reported += [ranked[0].path] + copies.map(\.url.path)
            }
        }
        return groups
    }

    /// Which copy to keep: not in Downloads, shallowest, then the one without "copy" or "(1)" in its name.
    static func score(_ url: URL, home: String) -> (Int, Int, Int) {
        let inDownloads = url.path.hasPrefix(home + "/Downloads/") ? 1 : 0
        let name = url.lastPathComponent.lowercased()
        let looksLikeCopy = name.contains("copy") || name.contains("kopya") || name.contains("kopie") || name.contains("copia")
            || name.range(of: #"\(\d+\)$|\s\d+$"#, options: .regularExpression) != nil ? 1 : 0
        return (inDownloads, url.pathComponents.count, looksLikeCopy)
    }

    /// The same files with the same bytes, hidden ones included: a copy with its own .env, unpushed
    /// commits or one extra file isn't a duplicate. Finder's .DS_Store doesn't count.
    static func sameContents(_ a: URL, _ b: URL) -> Bool {
        let reader = FolderReader()
        func listing(_ path: String) -> [FolderEntry]? {
            reader.entries(path)?.filter { $0.name != ".DS_Store" }.sorted { $0.name < $1.name }
        }
        // Names, kinds and sizes first: most differences show without reading a file.
        var files: [(a: String, b: String, size: Int64)] = []
        var folders = [(a.path, b.path)]
        while let (left, right) = folders.popLast() {
            guard let x = listing(left), let y = listing(right), x.count == y.count else { return false }
            for (one, two) in zip(x, y) {
                guard one.name == two.name, one.kind == two.kind else { return false }
                let paths = (left + "/" + one.name, right + "/" + two.name)
                switch one.kind {
                case .folder: folders.append(paths)
                case .link:
                    guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: paths.0),
                          target == (try? FileManager.default.destinationOfSymbolicLink(atPath: paths.1)) else { return false }
                case .file:
                    guard one.size == two.size, !one.isCloudOnly, !two.isCloudOnly else { return false }
                    // Untouched clones have the same contents by definition.
                    if one.sharesBlocks, one.cloneID == two.cloneID, one.device == two.device { continue }
                    files.append((paths.0, paths.1, one.size))
                case .other: return false
                }
            }
        }
        let lock = NSLock()
        var same = true
        _ = ResourceBudget.map(files) { file in
            guard lock.withLock({ same }) else { return }
            if !FileContents.areEqual(file.a, file.b, size: file.size) { lock.withLock { same = false } }
        }
        return same
    }

    /// What deleting the folder would free: each file's private blocks (clones share theirs).
    static func reclaimable(_ folder: URL) -> Int64 {
        let lock = NSLock()
        var total: Int64 = 0
        FolderWalk.walk(folder, cancel: nil) { folder in
            let bytes = folder.entries.filter { $0.kind == .file }.reduce(Int64(0)) {
                $0 + ($1.sharesBlocks ? DuplicateFinder.reclaimableBytes(folder.path($1), allocated: $1.allocated) : $1.allocated)
            }
            lock.withLock { total += bytes }
            return folder.entries.filter { $0.kind == .folder }
        }
        return total
    }
}
