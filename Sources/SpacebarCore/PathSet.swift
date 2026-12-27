import Foundation

/// A set of paths that answers "is this inside one of them?" by walking up the path, so checking
/// thousands of items against thousands of changed folders stays instant.
public struct PathSet: Sendable {
    private let paths: Set<String>
    /// Every folder above one of `paths`.
    private let ancestors: Set<String>

    public init(_ paths: some Sequence<String>) {
        self.paths = Set(paths)
        var ancestors = Set<String>()
        for path in self.paths {
            var current = path
            while let parent = Self.parent(current), ancestors.insert(parent).inserted { current = parent }
        }
        self.ancestors = ancestors
    }

    /// The deepest member that is `path` or a folder above it.
    public func nearest(_ path: String) -> String? {
        paths.contains(path) ? path : enclosing(path)
    }

    /// The deepest member strictly above `path`.
    public func enclosing(_ path: String) -> String? {
        var current = path
        while let parent = Self.parent(current) {
            if paths.contains(parent) { return parent }
            current = parent
        }
        return nil
    }

    /// Whether `path` is a member, inside one, or holds one.
    public func touches(_ path: String) -> Bool { ancestors.contains(path) || nearest(path) != nil }

    /// Whether `path` is a member or a folder with one inside.
    public func isOrHolds(_ path: String) -> Bool { paths.contains(path) || ancestors.contains(path) }

    private static func parent(_ path: String) -> String? {
        guard let slash = path.utf8.lastIndex(of: UInt8(ascii: "/")), slash != path.startIndex else { return nil }
        return String(path[..<slash])
    }
}
