import Darwin
import Foundation

private let fm = FileManager.default

/// What Claude Code, Codex and Antigravity leave behind. Only throwaway files are suggested, and only
/// once they've been idle for a week. Conversations are listed for review and never suggested.
/// Settings, sign-ins, memories, skills and plugins aren't listed at all.
struct AICodingTools {
    typealias Candidate = CleanCategory.Candidate

    let home: URL
    /// Claude Code's temporary folder: scratch files and task output, one folder per session.
    var temporary = Self.claudeTemporary
    var now = Date()
    /// Programs that are running, by path.
    var running = Self.runningPrograms()
    let measure: ([URL]) -> [SizeTotals]

    static let claudeTemporary = URL(fileURLWithPath: "/private/tmp/claude-\(getuid())", isDirectory: true)

    /// Smaller leftovers aren't worth a row.
    private static let minJunk: Int64 = 1 << 20
    private static let minConversation: Int64 = 20 << 20
    private static let idleDays = 7.0

    func candidates() -> [Candidate] { claude() + codex() + antigravity() }

    // MARK: Claude Code

    private func claude() -> [Candidate] {
        // <project>/<session> or s/<session>
        let sessions = folders(in: temporary).filter { $0.lastPathComponent != "bash-edit-diff" }.flatMap { folders(in: $0) }
        var result = junk(sessions, kind: .aiToolTemp) { url in
            let project = url.deletingLastPathComponent().lastPathComponent
            return project == "s" ? String(localized: "Claude scratch files")
                : String(localized: "Claude scratch files (\(projectName(project)))")
        }
        result += claudeVersions()
        for config in folders(in: home, named: ".claude") {
            result += junk(list(config.appendingPathComponent("debug"))) { _ in String(localized: "Claude debug log") }
            for project in folders(in: config.appendingPathComponent("projects")) {
                let name = projectName(project.lastPathComponent)
                // `memory` is what Claude learned about the project, not a conversation.
                result += conversations(list(project).filter { $0.lastPathComponent != "memory" }) { _ in
                    String(localized: "Claude conversation (\(name))")
                }
            }
            result += conversations(folders(in: config.appendingPathComponent("file-history"))) { _ in
                String(localized: "Claude undo history")
            }
        }
        return result
    }

    /// Updates leave the previous versions (about 300 MB each) in place.
    private func claudeVersions() -> [Candidate] {
        let versions = list(home.appendingPathComponent(".local/share/claude/versions"))
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        let current = home.appendingPathComponent(".local/bin/claude").resolvingSymlinksInPath().lastPathComponent
        // Without knowing which one is in use, all of them stay. The newest may be an update about to be used.
        guard versions.contains(where: { $0.lastPathComponent == current }) else { return [] }
        return versions.dropLast().filter { $0.lastPathComponent != current }.map { url in
            let path = url.resolvingSymlinksInPath().path
            let inUse = running.contains { $0 == path || $0.hasPrefix(path + "/") }
            return Candidate(url: url, name: String(localized: "Claude Code \(url.lastPathComponent)"),
                             detail: String(localized: "Old version · replaced by \(current)"),
                             suggested: inUse ? nil : true,
                             lockedReason: inUse ? String(localized: "Still running") : nil)
        }
    }

    /// "-Users-me-Documents-app" → "Documents-app": Claude names project folders after their path.
    private func projectName(_ folder: String) -> String {
        let prefix = String(home.path.map { $0.isLetter || $0.isNumber ? $0 : "-" }) + "-"
        return folder.hasPrefix(prefix) ? String(folder.dropFirst(prefix.count)) : folder
    }

    // MARK: Codex

    private func codex() -> [Candidate] {
        folders(in: home, named: ".codex").flatMap { config -> [Candidate] in
            // Copies of plugin repositories left by updates.
            let clones = folders(in: config.appendingPathComponent(".tmp")).filter { $0.lastPathComponent.hasPrefix("git-") }
            var result = junk(clones) { _ in String(localized: "Codex temporary files") }
            result += junk(list(config.appendingPathComponent("log"))) { _ in String(localized: "Codex log") }
            // sessions/<year>/<month>/<day>: thousands of small files, so one row per month.
            let months = folders(in: config.appendingPathComponent("sessions")).flatMap { folders(in: $0) }
            result += conversations(months) { month in
                String(localized: "Codex conversations (\(month.deletingLastPathComponent().lastPathComponent)-\(month.lastPathComponent))")
            }
            result += conversations([config.appendingPathComponent("archived_sessions")]) { _ in
                String(localized: "Codex archived conversations")
            }
            result += conversations(folders(in: config.appendingPathComponent("generated_images"))) { _ in
                String(localized: "Codex generated images")
            }
            return result
        }
    }

    // MARK: Antigravity

    private func antigravity() -> [Candidate] {
        ["antigravity", "antigravity-cli"].flatMap { name -> [Candidate] in
            let root = home.appendingPathComponent(".gemini/\(name)")
            let logs = ["log", "crashes"].flatMap { list(root.appendingPathComponent($0)) }
            return junk(logs) { _ in String(localized: "Antigravity log") }
                + conversations(["conversations", "brain"].flatMap { list(root.appendingPathComponent($0)) }) { _ in
                    String(localized: "Antigravity conversation")
                }
        }
    }

    // MARK: Helpers

    /// Files the tool doesn't need again: suggested once nothing in them changed for a week.
    private func junk(_ urls: [URL], kind: ItemKind = .file, name: (URL) -> String) -> [Candidate] {
        measured(urls, atLeast: Self.minJunk).map { url, size, used in
            let idle = now.timeIntervalSince(used) > Self.idleDays * 86400
            return Candidate(url: url, name: name(url), date: used,
                             detail: idle ? String(localized: "Temporary · not used for a week or more")
                                 : String(localized: "Temporary · used recently, a session may still need it"),
                             knownSize: size, kind: kind, lastUsed: used, suggested: idle ? true : nil)
        }
    }

    /// The user's own history: never suggested, and locked while it may be in use.
    private func conversations(_ urls: [URL], name: (URL) -> String) -> [Candidate] {
        measured(urls, atLeast: Self.minConversation).map { url, size, used in
            Candidate(url: url, name: name(url), date: used,
                      detail: String(localized: "Your history · can't be reopened or resumed once removed"),
                      knownSize: size, lastUsed: used,
                      lockedReason: now.timeIntervalSince(used) < 86400 ? String(localized: "Used in the last day") : nil)
        }
    }

    private func measured(_ urls: [URL], atLeast minimum: Int64) -> [(url: URL, size: Int64, used: Date)] {
        let urls = urls.filter { !isLink($0) && fm.fileExists(atPath: $0.path) }
        guard !urls.isEmpty else { return [] }
        return zip(urls, measure(urls)).compactMap { url, totals in
            guard totals.allocated >= minimum else { return nil }
            // No date known: treated as in use.
            return (url, totals.allocated, totals.lastModified ?? now)
        }
    }

    private func list(_ url: URL) -> [URL] {
        guard !isLink(url) else { return [] } // another settings folder's, listed there
        return (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
    }

    private func folders(in url: URL) -> [URL] {
        list(url).filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true && !isLink($0) }
    }

    /// `name` and its variants for other accounts or profiles (~/.claude-work).
    private func folders(in url: URL, named name: String) -> [URL] {
        folders(in: url).filter { $0.lastPathComponent == name || $0.lastPathComponent.hasPrefix(name + "-") }
    }

    private func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    static func runningPrograms() -> Set<String> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return Set(pids.prefix(Int(max(count, 0))).compactMap { pid in
            proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
        })
    }
}

public extension CleanCategory {
    static let aiCodingTools = CleanCategory(
        id: "aitools", name: String(localized: "AI Coding Tools"), icon: "terminal",
        summary: String(localized: "What Claude Code, Codex and Antigravity leave behind. Suggested: scratch files, temporary copies and logs idle for a week, and old Claude Code versions. Conversations are listed for you to review. Settings, sign-ins and memories are never listed."),
        safety: .review, mode: .trash, needsFullDiskAccess: false, onDemand: false, owners: []
    ) { context in
        AICodingTools(home: context.home) { context.engine.measure($0, cancel: context.cancel) }.candidates()
    }
}
