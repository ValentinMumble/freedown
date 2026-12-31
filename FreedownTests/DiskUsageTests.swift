import Foundation
import Testing

@testable import Freedown

struct DiskUsageTests {
    private let gigabyte: Int64 = 1 << 30

    /// The growth points at what explains it: Games grew because BotW did, so BotW is shown, not Games
    @Test func growthPointsAtItsSource() {
        let before = ["/home": 100 * gigabyte, "/home/Games": 50 * gigabyte, "/home/Games/BotW": 20 * gigabyte, "/home/dev": 10 * gigabyte]
        let after = ["/home": 141 * gigabyte, "/home/Games": 90 * gigabyte, "/home/Games/BotW": 59 * gigabyte, "/home/dev": 11 * gigabyte]
        let changes = DiskUsage.growth(from: before, to: after)
        #expect(changes.map(\.path) == ["/home/Games/BotW", "/home/dev"])
        #expect(changes.first?.change == 39 * gigabyte)
    }

    /// Folders that explain their parent's growth are listed instead of it, never both
    @Test func growthNeverCountsTwice() {
        let before = ["/home/dev": 10 * gigabyte, "/home/dev/a": 1 * gigabyte, "/home/dev/b": 1 * gigabyte, "/home/dev/c": 1 * gigabyte]
        let after = ["/home/dev": 13 * gigabyte, "/home/dev/a": 2 * gigabyte, "/home/dev/b": 2 * gigabyte, "/home/dev/c": 2 * gigabyte]
        #expect(DiskUsage.growth(from: before, to: after).map(\.path) == ["/home/dev/a", "/home/dev/b", "/home/dev/c"])
    }

    /// Growth spread in small files stays on the folder, and what was listed inside it goes
    @Test func spreadGrowthStaysOnTheFolder() {
        let before = ["/home/dev": 10 * gigabyte, "/home/dev/a": 1 * gigabyte]
        let after = ["/home/dev": 14 * gigabyte, "/home/dev/a": 2 * gigabyte]
        #expect(DiskUsage.growth(from: before, to: after) == [DiskUsage.Change(path: "/home/dev", change: 4 * gigabyte)])
    }

    @Test func keepsOneSnapshotADay() {
        let calendar = Calendar(identifier: .gregorian)
        let morning = Date(timeIntervalSince1970: 1_800_000_000)
        let evening = morning.addingTimeInterval(8 * 3600)
        let nextDay = morning.addingTimeInterval(30 * 3600)
        var history = DiskUsage.adding(DiskUsage.Snapshot(date: morning, sizes: ["/a": 1]), to: [], calendar: calendar)
        history = DiskUsage.adding(DiskUsage.Snapshot(date: evening, sizes: ["/a": 2]), to: history, calendar: calendar)
        history = DiskUsage.adding(DiskUsage.Snapshot(date: nextDay, sizes: ["/a": 3]), to: history, calendar: calendar)
        #expect(history.map { $0.sizes["/a"] } == [2, 3])
    }

    /// With nothing a week old yet, the comparison starts from the oldest measure
    @Test func comparesWithTheRightMeasure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let history = [10, 3, 1, 0].map { DiskUsage.Snapshot(date: now.addingTimeInterval(-Double($0) * 86_400), sizes: [:]) }
        #expect(DiskUsage.baseline(history, since: .lastMeasure, now: now)?.date == history[2].date)
        #expect(DiskUsage.baseline(history, since: .week, now: now)?.date == history[0].date)
        #expect(DiskUsage.baseline(Array(history.dropFirst()), since: .week, now: now)?.date == history[1].date)
        #expect(DiskUsage.baseline([history[3]], since: .first, now: now) == nil)
    }

    /// Sizes add up folder by folder, an app counts as one item, and Large Files skips node_modules
    @Test func measuresAFolder() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "freedown-test-\(UUID().uuidString)").resolvingSymlinksInPath()
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ path: String, kilobytes: Int) throws {
            let file = root.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: kilobytes * 1024).write(to: file)
        }
        try write("big/a.bin", kilobytes: 300)
        try write("big/b.bin", kilobytes: 100)
        try write("small/c.txt", kilobytes: 2)
        try write("Thing.app/Contents/thing.bin", kilobytes: 200)
        try write("project/node_modules/x.bin", kilobytes: 400)

        let pass = try DiskUsage.measure(
            roots: [root], keep: 50 * 1024, largeRoot: root, largeMinimum: 150 * 1024, largeSkipped: [], containers: true, progress: { _ in })
        // macOS gives the temporary folder as /var or /private/var: compare what follows it
        func relative(_ path: String) -> String { path.components(separatedBy: root.lastPathComponent + "/").last ?? path }
        let entries = Dictionary(uniqueKeysWithValues: pass.report.entries.map { (relative($0.path), $0) })
        #expect((entries["big"]?.size ?? 0) >= 400 * 1024)
        #expect(entries["big"]?.folder == true)
        #expect(entries["big/a.bin"]?.folder == false)
        #expect(entries["Thing.app"]?.folder == false)
        #expect(entries["Thing.app/Contents"] == nil)
        #expect(entries["small"] == nil)
        #expect(entries["project/node_modules"] != nil)
        let large = Set(pass.largeFiles.map { relative($0.path) })
        #expect(large == ["big/a.bin", "Thing.app"])
        #expect((pass.report.roots.first?.size ?? 0) >= 1000 * 1024)
    }

    /// A place that can't be listed stops the pass, rather than count as 0; a folder further down does not
    @Test func stopsOnAnUnreadablePlace() throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "freedown-test-\(UUID().uuidString)").resolvingSymlinksInPath()
        let locked = root.appending(path: "locked")
        try manager.createDirectory(at: locked, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 100 * 1024).write(to: root.appending(path: "a.bin"))
        try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        defer {
            try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: locked.path)
            try? manager.removeItem(at: root)
        }
        func measure(_ roots: [URL]) throws -> DiskUsage.Pass {
            try DiskUsage.measure(roots: roots, largeRoot: root, largeMinimum: 1, largeSkipped: [], containers: true, progress: { _ in })
        }
        let failure = #expect(throws: DiskUsage.Unreadable.self) { try measure([root, locked]) }
        #expect(failure?.path == locked.path)
        #expect((try measure([root]).report.roots.first?.size ?? 0) >= 100 * 1024)
    }

    /// Passes saved with 0 for the home folder are left out; an older snapshot without it, or a real size, stays
    @Test func leavesOutAPassWithoutTheHomeFolder() {
        #expect(!DiskUsage.homeWasRead(0))
        #expect(DiskUsage.homeWasRead(1))
        #expect(DiskUsage.homeWasRead(nil))
    }
}
