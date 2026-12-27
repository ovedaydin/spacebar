import Darwin
import Foundation

/// What a folder holds, with everything the file searches need in one system call for many entries.
struct FolderEntry {
    enum Kind { case file, folder, link, other }

    let name: String
    let kind: Kind
    let device: Int32
    let inode: UInt64
    let links: UInt32
    /// Length in bytes, and the space it takes on disk.
    let size: Int64
    let allocated: Int64
    let created: Date?
    let modified: Date?
    fileprivate let flags: UInt32
    /// Same number, same contents: files that are still exact APFS clones. 0 when it shares nothing.
    let cloneID: UInt64

    var isHidden: Bool { name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0 }
    /// Stored in the cloud only: reading it would download it.
    var isCloudOnly: Bool { flags & BulkScanner.sfDataless != 0 }
    var sharesBlocks: Bool { cloneID != 0 }
    /// Another volume, or the second path to the same folder.
    fileprivate func leaves(_ device: Int32) -> Bool { self.device != device || flags & BulkScanner.sfFirmlink != 0 }
}

/// Lists folders with `getattrlistbulk`. Keeps its buffer, so use one per thread.
final class FolderReader {
    private static let size = 128 * 1024
    private let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
    deinit { buffer.deallocate() }

    /// nil when the folder can't be read, or any part of it unless `allowingGaps`.
    func entries(_ path: String, allowingGaps: Bool = false) -> [FolderEntry]? {
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        typealias Scan = BulkScanner
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = Scan.cmnReturnedAttrs | Scan.cmnName | Scan.cmnError | Scan.cmnDevID | Scan.cmnObjType
            | UInt32(ATTR_CMN_CRTIME) | Scan.cmnModTime | Scan.cmnFlags | Scan.cmnFileID
        request.fileattr = Scan.fileLinkCount | Scan.fileAllocSize | UInt32(ATTR_FILE_DATALENGTH)
        request.forkattr = Scan.cmnExtCloneID | Scan.cmnExtFlags

        var result: [FolderEntry] = []
        while true {
            let count = getattrlistbulk(fd, &request, buffer, Self.size, UInt64(FSOPT_NOFOLLOW) | Scan.optionExtended)
            if count == 0 { return result }
            if count < 0 {
                if errno == EINTR { continue }
                return allowingGaps ? result : nil
            }
            var entry = buffer
            for _ in 0..<Int(count) {
                let length = Int(entry.load(as: UInt32.self))
                defer { entry += length }
                var field = entry + 4
                func take<T>(_ type: T.Type, if present: Bool = true) -> T? {
                    guard present else { return nil }
                    defer { field += MemoryLayout<T>.size }
                    return field.loadUnaligned(as: type)
                }
                // In the order the system packs them; anything a file system doesn't have is left out.
                let returned = take(attribute_set_t.self)!
                let common = returned.commonattr, file = returned.fileattr, extended = returned.forkattr
                if let error = take(UInt32.self, if: common & Scan.cmnError != 0), error != 0 {
                    if allowingGaps { continue }
                    return nil
                }
                let nameField = field
                guard let name = take(attrreference_t.self, if: common & Scan.cmnName != 0) else { return nil }
                let device = take(Int32.self, if: common & Scan.cmnDevID != 0) ?? 0
                let type = take(UInt32.self, if: common & Scan.cmnObjType != 0) ?? 0
                let created = take(timespec.self, if: common & UInt32(ATTR_CMN_CRTIME) != 0)
                let modified = take(timespec.self, if: common & Scan.cmnModTime != 0)
                let flags = take(UInt32.self, if: common & Scan.cmnFlags != 0) ?? 0
                let inode = take(UInt64.self, if: common & Scan.cmnFileID != 0) ?? 0
                let links = take(UInt32.self, if: file & Scan.fileLinkCount != 0) ?? 1
                let allocated = take(Int64.self, if: file & Scan.fileAllocSize != 0) ?? 0
                let size = take(Int64.self, if: file & UInt32(ATTR_FILE_DATALENGTH) != 0) ?? 0
                let cloneID = take(UInt64.self, if: extended & Scan.cmnExtCloneID != 0) ?? 0
                let extendedFlags = take(UInt64.self, if: extended & Scan.cmnExtFlags != 0) ?? 0
                result.append(FolderEntry(
                    name: String(cString: (nameField + Int(name.attr_dataoffset)).assumingMemoryBound(to: CChar.self)),
                    kind: type == Scan.objTypeReg ? .file : type == Scan.objTypeDir ? .folder : type == VLNK.rawValue ? .link : .other,
                    device: device, inode: inode, links: links, size: size, allocated: allocated,
                    created: created.map { Date(timeIntervalSince1970: Scan.seconds($0)) },
                    modified: modified.map { Date(timeIntervalSince1970: Scan.seconds($0)) },
                    flags: flags, cloneID: extendedFlags & Scan.efMayShareBlocks != 0 ? cloneID : 0))
            }
        }
    }
}

/// Goes through a folder tree with several threads: many times faster than `FileManager`'s
/// enumerator, which looks up every file on its own.
enum FolderWalk {
    struct Folder {
        let path: String
        /// 0 for the folder the walk starts in.
        let depth: Int
        let entries: [FolderEntry]
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
        func path(_ entry: FolderEntry) -> String { path == "/" ? "/" + entry.name : path + "/" + entry.name }
        func url(_ entry: FolderEntry) -> URL { URL(fileURLWithPath: path(entry), isDirectory: entry.kind == .folder) }
    }

    /// Calls `visit` for every folder that can be read; it returns the subfolders to go
    /// into. Links and
    /// other volumes are never entered. `visit` runs on several threads at once, in no fixed order.
    static func walk(_ root: URL, cancel: CancelToken?, visit: @escaping (Folder) -> [FolderEntry]) {
        let condition = NSCondition()
        var pending = [(path: root.path, depth: 0)]
        var active = 0
        ResourceBudget.onThreads { _ in
            let reader = FolderReader()
            var visited = 0
            condition.lock()
            defer { condition.unlock() }
            while true {
                visited += 1
                if visited % 64 == 0 {
                    // Before taking a folder: the walk's other threads wait for the ones taken.
                    condition.unlock()
                    ResourceBudget.yieldSlot()
                    condition.lock()
                }
                if cancel?.isCancelled == true { pending.removeAll() }
                guard let next = pending.popLast() else {
                    if active == 0 { return condition.broadcast() }
                    ResourceBudget.idle(condition)
                    continue
                }
                active += 1
                condition.unlock()
                let subfolders: [(path: String, depth: Int)] = autoreleasepool {
                    var info = stat()
                    guard let entries = reader.entries(next.path, allowingGaps: true), lstat(next.path, &info) == 0 else { return [] }
                    let folder = Folder(path: next.path, depth: next.depth, entries: entries)
                    return visit(folder).filter { !$0.leaves(info.st_dev) }.map { (folder.path($0), next.depth + 1) }
                }
                condition.lock()
                pending += subfolders
                active -= 1
                if !subfolders.isEmpty || active == 0 { condition.broadcast() }
            }
        }
    }

    /// Whether Finder shows this folder as one file (an app, a photo library). Only names with an
    /// extension are looked up, as the lookup is slow.
    static func isPackage(_ entry: FolderEntry, in folder: Folder) -> Bool {
        guard entry.kind == .folder, entry.name.dropFirst().contains(".") else { return false }
        return (try? folder.url(entry).resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
}

/// Reads and compares file contents without going through `FileHandle`.
enum FileContents {
    private static let chunk = 1 << 20

    /// Streams the file. false when it can't be opened or read to the end.
    static func read(_ path: String, _ body: (UnsafeRawBufferPointer) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: chunk, alignment: 16)
        defer { buffer.deallocate() }
        while let count = fill(buffer, fd) {
            if count == 0 { return true }
            body(UnsafeRawBufferPointer(rebasing: buffer[..<count]))
        }
        return false
    }

    /// The first and last 64 KB (the whole file when it isn't bigger than that).
    static func readEnds(_ path: String, _ body: (UnsafeRawBufferPointer) -> Void) -> Bool {
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let part = 64 * 1024
        let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: part, alignment: 16)
        defer { buffer.deallocate() }
        guard let head = fill(buffer, fd) else { return false }
        body(UnsafeRawBufferPointer(rebasing: buffer[..<head]))
        let end = lseek(fd, 0, SEEK_END)
        guard end > part else { return true }
        lseek(fd, max(off_t(part), end - off_t(part)), SEEK_SET)
        guard let tail = fill(buffer, fd) else { return false }
        body(UnsafeRawBufferPointer(rebasing: buffer[..<tail]))
        return true
    }

    /// Whether both files have exactly the same bytes. false when either can't be read.
    static func areEqual(_ a: String, _ b: String, size: Int64) -> Bool {
        let left = open(a, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard left >= 0 else { return false }
        defer { close(left) }
        let right = open(b, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard right >= 0 else { return false }
        defer { close(right) }
        // One byte more than the size, so small files end after one read.
        let length = Int(min(Int64(chunk), max(size, 0) + 1))
        let first = UnsafeMutableRawBufferPointer.allocate(byteCount: length, alignment: 16)
        let second = UnsafeMutableRawBufferPointer.allocate(byteCount: length, alignment: 16)
        defer { first.deallocate(); second.deallocate() }
        while true {
            guard let x = fill(first, left), let y = fill(second, right), x == y else { return false }
            if memcmp(first.baseAddress!, second.baseAddress!, x) != 0 { return false }
            if x < length { return true }
        }
    }

    /// Fills the buffer unless the file ends first. nil on a read error.
    private static func fill(_ buffer: UnsafeMutableRawBufferPointer, _ fd: Int32) -> Int? {
        var total = 0
        while total < buffer.count {
            let count = Darwin.read(fd, buffer.baseAddress! + total, buffer.count - total)
            if count == 0 { break }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            total += count
        }
        return total
    }
}

extension ResourceBudget {
    /// Runs `work` on as many threads as one scan may use and waits for all of them.
    /// Don't start another scan inside `work`: it would wait for the threads this one holds.
    static func onThreads(_ work: @escaping (Int) -> Void) {
        let done = DispatchGroup()
        for index in 0..<threads {
            done.enter()
            let thread = Thread {
                workerSlots.wait()
                work(index)
                workerSlots.signal()
                done.leave()
            }
            thread.qualityOfService = .utility
            thread.start()
        }
        done.wait()
    }

    /// `items.map(transform)` on several threads.
    static func map<T, R>(_ items: [T], _ transform: @escaping (T) -> R) -> [R] {
        guard items.count > 1 else { return items.map(transform) }
        var results = [R?](repeating: nil, count: items.count)
        var next = 0
        let lock = NSLock()
        onThreads { _ in
            while true {
                lock.lock()
                let index = next
                next += 1
                lock.unlock()
                guard index < items.count else { return }
                let result = autoreleasepool { transform(items[index]) }
                lock.lock()
                results[index] = result
                lock.unlock()
                yieldSlot()
            }
        }
        return results.map { $0! }
    }
}
