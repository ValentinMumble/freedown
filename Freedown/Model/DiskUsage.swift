import Foundation

/// Where the disk's space goes. One pass over the home folder, the apps, Homebrew and the shared Library measures
/// every folder, keeps the folders and files of 20 MB or more to browse, and notes Large Files' files on the way.
/// Each pass is also kept as a snapshot of what is 100 MB or more, to tell what grew between passes.
enum DiskUsage {
    struct Entry: Codable, Sendable, Equatable {
        let path: String
        let size: Int64
        /// A folder that opens; a file or a package (an app, a library) does not
        let folder: Bool
    }

    /// One pass, kept on disk to browse until the next one
    struct Report: Codable, Sendable {
        let date: Date
        /// The places measured, each with its size
        let roots: [Entry]
        /// The folders and files of `keep` or more inside them, packages counted as one
        let entries: [Entry]
        /// Whether other apps' private folders were measured: without Full Disk Access macOS would ask about each
        let containers: Bool

        private static let file = "disk-usage.json"
        static func load() -> Report? {
            Settings.read(Report.self, from: file).flatMap { DiskUsage.homeWasRead($0.roots.first { $0.path == Cleanup.home.path }?.size) ? $0 : nil }
        }
        func save() { Settings.write(self, to: Self.file, compact: true) }
    }

    /// The sizes of one pass, by path, to compare passes
    struct Snapshot: Codable, Sendable, Equatable {
        let date: Date
        let sizes: [String: Int64]
    }

    /// What a pass gives: the report, and Large Files' files
    struct Pass: Sendable {
        let report: Report
        let largeFiles: [LargeFile]
    }

    /// One of the places could not be listed: the pass stops there, as its sizes would be wrong
    struct Unreadable: Error {
        let path: String
        let reason: String
    }

    /// The last pass that failed: the one before it stays
    struct Failure {
        let date: Date
        /// The place macOS would not list
        let place: String
    }

    static let keep: Int64 = 20 << 20
    static let snapshotMinimum: Int64 = 100 << 20
    static let maxSnapshots = 60
    /// Folders that only hold copies of what is elsewhere: Large Files does not look inside
    static let largeSkippedNames: Set<String> = ["node_modules", ".git"]

    // MARK: History

    private static let historyFile = "disk-history.json"
    static func loadHistory() -> [Snapshot] {
        (Settings.read([Snapshot].self, from: historyFile) ?? []).filter { homeWasRead($0.sizes[Cleanup.home.path]) }
    }
    static func saveHistory(_ history: [Snapshot]) { Settings.write(history, to: historyFile, compact: true) }

    /// A home folder is never empty. Before a pass stopped on a place it could not read, it saved 0 for it: such a pass
    /// is left out. Another place can really hold nothing, like /usr/local.
    static func homeWasRead(_ size: Int64?) -> Bool { size != 0 }

    /// Everything of 100 MB or more, folders and files: a growing disk image matters as much as a folder
    static func snapshot(of report: Report) -> Snapshot {
        var sizes: [String: Int64] = [:]
        for entry in report.entries where entry.size >= snapshotMinimum { sizes[entry.path] = entry.size }
        for root in report.roots { sizes[root.path] = root.size }
        return Snapshot(date: report.date, sizes: sizes)
    }

    /// The history with a new snapshot: one a day, the latest of the day kept, the newest `maxSnapshots`
    static func adding(_ snapshot: Snapshot, to history: [Snapshot], calendar: Calendar = .current) -> [Snapshot] {
        let others = history.filter { !calendar.isDate($0.date, inSameDayAs: snapshot.date) }
        return Array((others + [snapshot]).sorted { $0.date < $1.date }.suffix(maxSnapshots))
    }

    enum Since: String, CaseIterable, Identifiable {
        case lastMeasure, week, month, first

        var id: String { rawValue }

        var label: String {
            switch self {
            case .lastMeasure: "The Last Measure"
            case .week: "A Week Ago"
            case .month: "A Month Ago"
            case .first: "The First Measure"
            }
        }
    }

    /// The snapshot to compare the latest one with: the newest one old enough, or the oldest when none is
    static func baseline(_ history: [Snapshot], since: Since, now: Date = .now) -> Snapshot? {
        let earlier = Array(history.dropLast())
        switch since {
        case .lastMeasure: return earlier.last
        case .first: return earlier.first
        case .week: return earlier.last { $0.date <= now.addingTimeInterval(-7 * 86_400) } ?? earlier.first
        case .month: return earlier.last { $0.date <= now.addingTimeInterval(-30 * 86_400) } ?? earlier.first
        }
    }

    struct Change: Equatable {
        let path: String
        let change: Int64
    }

    /// What explains the growth: the deepest paths that grew by `minimum` or more. A folder is left out when the
    /// paths listed inside it make half its growth or more; otherwise it is listed instead of them, so nothing counts
    /// twice. Something under 100 MB before counts as 0, so growth can read a little high.
    static func growth(from baseline: [String: Int64], to current: [String: Int64], minimum: Int64 = 500 << 20) -> [Change] {
        let changes = Set(baseline.keys).union(current.keys)
            .map { Change(path: $0, change: (current[$0] ?? 0) - (baseline[$0] ?? 0)) }
            .filter { $0.change >= minimum }
        var chosen: [Change] = []
        // Deepest first, so a folder is weighed against what was already listed inside it
        for change in changes.sorted(by: { $0.path.split(separator: "/").count > $1.path.split(separator: "/").count }) {
            let inside = chosen.filter { $0.path.hasPrefix(change.path + "/") }
            if inside.reduce(0, { $0 + $1.change }) * 2 >= change.change { continue }
            chosen.removeAll { $0.path.hasPrefix(change.path + "/") }
            chosen.append(change)
        }
        return chosen.sorted { $0.change != $1.change ? $0.change > $1.change : $0.path < $1.path }
    }

    /// Each folder's entries, biggest first
    static func children(_ report: Report?) -> [String: [Entry]] {
        guard let report else { return [:] }
        return Dictionary(grouping: report.entries) { ($0.path as NSString).deletingLastPathComponent }
            .mapValues { $0.sorted { $0.size > $1.size } }
    }

    // MARK: Measuring

    /// The places measured: the home folder, the apps, Homebrew and the shared Library
    static var roots: [URL] {
        [Cleanup.home.path, "/Applications", "/opt/homebrew", "/usr/local", "/Library"].map { URL(filePath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func rootName(_ path: String) -> String {
        switch path {
        case Cleanup.home.path: "Home folder"
        case "/Applications": "Applications"
        case "/opt/homebrew": "Homebrew"
        case "/Library": "Library (all users)"
        default: path
        }
    }

    /// Measures every folder under `roots`. Large files of `largeMinimum` or more are noted in `largeRoot` only,
    /// outside `largeSkipped` paths and folders named in `largeSkippedNames`. Without `containers`, other apps'
    /// private folders are left out. `progress` hears how many items were looked at. Throws `Unreadable` when one of the
    /// roots can't be listed; a folder further down that can't be counts as 0.
    nonisolated static func measure(
        roots: [URL], keep: Int64 = keep, largeRoot: URL = Cleanup.home, largeMinimum: Int64, largeSkipped: Set<String>,
        containers: Bool, progress: @escaping @Sendable (Int) -> Void
    ) throws -> Pass {
        let library = largeRoot.appending(path: "Library")
        let walker = Walker(
            keep: keep, largeMinimum: largeMinimum, largeSkipped: largeSkipped,
            unreadable: containers ? [] : [library.appending(path: "Containers").path, library.appending(path: "Group Containers").path],
            progress: progress)
        var measured: [Entry] = []
        for root in roots {
            walker.volume = (try? root.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
            do {
                let size = try walker.measure(root, inPackage: false, largeAllowed: root.path == largeRoot.path)
                measured.append(Entry(path: root.path, size: size, folder: true))
            } catch {
                throw Unreadable(path: root.path, reason: "\(error)")
            }
        }
        let report = Report(date: .now, roots: measured, entries: walker.entries, containers: containers)
        return Pass(report: report, largeFiles: Array(walker.large.sorted { $0.size > $1.size }.prefix(100)))
    }
}

/// One pass's state, used by one thread at a time
private final class Walker {
    var entries: [DiskUsage.Entry] = []
    var large: [LargeFile] = []
    var volume: NSObject?
    private var seen = 0
    private let keep: Int64
    private let largeMinimum: Int64
    private let largeSkipped: Set<String>
    private let unreadable: Set<String>
    private let progress: @Sendable (Int) -> Void
    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isPackageKey, .totalFileAllocatedSizeKey, .contentModificationDateKey, .volumeIdentifierKey,
    ]
    private static let keySet = Set(keys)

    init(keep: Int64, largeMinimum: Int64, largeSkipped: Set<String>, unreadable: Set<String>, progress: @escaping @Sendable (Int) -> Void) {
        self.keep = keep
        self.largeMinimum = largeMinimum
        self.largeSkipped = largeSkipped
        self.unreadable = unreadable
        self.progress = progress
    }

    /// What the disk holds for the folder; its sub-folders and files of `keep` or more are noted on the way, except
    /// inside a package, counted as one. Throws when the folder itself can't be listed.
    func measure(_ folder: URL, inPackage: Bool, largeAllowed: Bool) throws -> Int64 {
        let children = try list(folder)
        var total: Int64 = 0
        for child in children {
            seen += 1
            if seen % 5_000 == 0 { progress(seen) }
            guard let values = try? child.resourceValues(forKeys: Self.keySet), values.isSymbolicLink != true else { continue }
            let path = child.path
            if values.isDirectory == true {
                // Another disk mounted inside holds nothing of this one
                if let volume, let other = values.volumeIdentifier as? NSObject, !volume.isEqual(other) { continue }
                if unreadable.contains(path) { continue }
                let package = values.isPackage == true
                let allowed = largeAllowed && !largeSkipped.contains(path) && !DiskUsage.largeSkippedNames.contains(child.lastPathComponent)
                let size = (try? measure(child, inPackage: inPackage || package, largeAllowed: allowed && !package)) ?? 0
                total += size
                guard !inPackage else { continue }
                if size >= keep { entries.append(DiskUsage.Entry(path: path, size: size, folder: !package)) }
                if package && allowed && size >= largeMinimum {
                    large.append(LargeFile(path: path, size: size, modified: values.contentModificationDate))
                }
            } else {
                // What the disk holds, not the length a file claims: disk images are mostly empty space
                let size = Int64(values.totalFileAllocatedSize ?? 0)
                total += size
                guard !inPackage else { continue }
                if size >= keep { entries.append(DiskUsage.Entry(path: path, size: size, folder: false)) }
                if largeAllowed && size >= largeMinimum && !largeSkipped.contains(path) {
                    large.append(LargeFile(path: path, size: size, modified: values.contentModificationDate))
                }
            }
        }
        return total
    }

    /// Asking for the details with the list is faster, but one item that does not answer, like a network disk mounted in
    /// the folder, may fail it all: the names alone are asked for then
    private func list(_ folder: URL) throws -> [URL] {
        if let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Self.keys, options: []) {
            return children
        }
        return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [])
    }
}
