import Foundation
import Testing

@testable import Freedown

struct CleanupTests {
    /// Docker writes sizes in powers of 1000, with the share after them
    @Test func readsDockerSizes() {
        #expect(Cleanup.dockerBytes("187.9MB (2%)") == 187_900_000)
        #expect(Cleanup.dockerBytes("233.5kB (0%)") == 233_500)
        #expect(Cleanup.dockerBytes("21GB") == 21_000_000_000)
        #expect(Cleanup.dockerBytes("0B") == 0)
        #expect(Cleanup.dockerBytes("nothing") == 0)
    }

    @Test func namesUpdateFolders() {
        #expect(Cleanup.updaterName("notion-updater") == "notion")
        #expect(Cleanup.updaterName("com.example.no-such-app.ShipIt") == "com.example.no-such-app")
    }

    @Test func anAppIsUnusedAfterSixtyDaysOrWhenNeverOpened() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(Cleanup.isUnused(nil, days: 60, now: now))
        #expect(Cleanup.isUnused(now.addingTimeInterval(-61 * 86_400), days: 60, now: now))
        #expect(!Cleanup.isUnused(now.addingTimeInterval(-59 * 86_400), days: 60, now: now))
        #expect(Cleanup.isUnused(now.addingTimeInterval(-31 * 86_400), days: 30, now: now))
    }

    /// A skipped folder covers what it holds, not a neighbour whose name starts the same
    @Test func skipsWhatIsInsideASkippedFolder() {
        let skipped = ["/Users/me/VMs", "/Users/me/Downloads/keep.dmg"]
        #expect(Cleanup.isInside("/Users/me/VMs", skipped))
        #expect(Cleanup.isInside("/Users/me/VMs/linux.qcow2", skipped))
        #expect(!Cleanup.isInside("/Users/me/VMs-old/linux.qcow2", skipped))
        #expect(Cleanup.isInside("/Users/me/Downloads/keep.dmg", skipped))
        #expect(!Cleanup.isInside("/Users/me/Downloads/other.dmg", skipped))
    }

    @Test func readsTheBundleOfAnAppLine() {
        let app = CleanupItem(id: "app-com.example.app", group: .apps, name: "Example", detail: "", size: 1, action: .none)
        let cache = CleanupItem(id: "dev-npm", group: .developer, name: "npm", detail: "", size: 1, action: .none)
        #expect(app.appBundle == "com.example.app")
        #expect(cache.appBundle == nil)
    }

    /// A program from inside the app, or from its maker's folder, means the app works in the background
    @Test func seesAppsWorkingInTheBackground() {
        let karabiner = URL(filePath: "/Applications/Karabiner-Elements.app")
        let daemon = "/Library/Application Support/org.pqrs/Karabiner-Elements/bin/karabiner_console_user_server"
        #expect(Cleanup.inBackground(karabiner, bundle: "org.pqrs.Karabiner-Elements.Settings", processes: [daemon]))
        let helper = "/Applications/Example.app/Contents/Library/LoginItems/Helper.app/Contents/MacOS/Helper"
        #expect(Cleanup.inBackground(URL(filePath: "/Applications/Example.app"), bundle: "com.example.app", processes: [helper]))
        // Apple's apps share com.apple with every macOS program, so only their own path counts
        let garageBand = URL(filePath: "/Applications/GarageBand.app")
        #expect(!Cleanup.inBackground(garageBand, bundle: "com.apple.garageband10", processes: ["/System/Library/CoreServices/com.apple.thing"]))
    }

    /// What fills again counts as caches; deleted data and emptied Trash count as files
    @Test func knowsWhatFillsAgain() {
        func item(_ id: String, _ group: CleanupItem.Group) -> CleanupItem {
            CleanupItem(id: id, group: group, name: id, detail: "", size: 1, action: .none)
        }
        #expect(item("docker-build", .docker).refills)
        #expect(item("docker-images", .docker).refills)
        #expect(!item("docker-volumes", .docker).refills)
        #expect(item("dev-npm", .developer).refills)
        #expect(item("browser-com.google.Chrome", .browsers).refills)
        #expect(!item("trash", .trash).refills)
    }

    /// A launch keeps only the files of the last search still where they were
    @Test func aSavedSearchLeavesOutFilesGoneSince() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "freedown-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let kept = folder.appending(path: "kept.dmg")
        try Data([1]).write(to: kept)
        let gone = folder.appending(path: "gone.dmg")
        let search = LargeFileSearch(
            date: .now, minimum: 500 << 20,
            files: [LargeFile(path: kept.path, size: 600 << 20, modified: nil), LargeFile(path: gone.path, size: 700 << 20, modified: nil)])
        #expect(search.present.map(\.path) == [kept.path])
    }

    /// A search saved before the size could be set still loads, with no size of its own
    @Test func readsASearchSavedWithoutItsSize() throws {
        let json = #"{"date":"2026-11-12T10:00:00Z","files":[{"path":"/tmp/a.dmg","size":600}]}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let search = try decoder.decode(LargeFileSearch.self, from: Data(json.utf8))
        #expect(search.minimum == nil)
        #expect(search.files == [LargeFile(path: "/tmp/a.dmg", size: 600, modified: nil)])
    }

    /// A file inside an app's data is only shown: that app removes it
    @Test func filesInAppDataAreOnlyShown() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inApp = Cleanup.item(LargeFile(path: home.appending(path: "Library/Application Support/Game/data.pak").path, size: 1, modified: nil))
        let download = Cleanup.item(LargeFile(path: home.appending(path: "Downloads/movie.mkv").path, size: 1, modified: nil))
        #expect(!inApp.cleanable)
        if case .moveToTrash = download.action {} else { Issue.record("a download should go to the Trash") }
    }

    @Test func readsSimulatorRuntimes() {
        let json = """
            {"801B": {"deletable": true, "identifier": "801B", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-27-2-iPhone19-4",
              "version": "27.2", "sizeBytes": 8338867041, "mountPath": "/Library/Developer/CoreSimulator/Volumes/iOS_24B91016s"},
             "77AA": {"deletable": false, "identifier": "77AA", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.watchOS-11-0",
              "version": "11.0", "sizeBytes": 4000}}
            """
        let runtimes = Cleanup.simulatorRuntimes(json: Data(json.utf8))
        #expect(runtimes == [Cleanup.SimulatorRuntime(identifier: "801B", name: "iOS 27.2", size: 8_338_867_041, mount: "/Library/Developer/CoreSimulator/Volumes/iOS_24B91016s")])
        #expect(Cleanup.simulatorRuntimes(json: Data("not json".utf8)).isEmpty)
    }

    /// The main worktree comes first and is left out
    @Test func readsLinkedWorktrees() {
        let porcelain = """
            worktree /Users/me/dev/app
            HEAD 783ec394
            branch refs/heads/main

            worktree /Users/me/dev/app-helm-1593
            HEAD ddfe5a0e
            branch refs/heads/HELM-1593-export

            worktree /Users/me/dev/app-review
            HEAD bed649ea
            detached
            locked

            """
        #expect(Cleanup.linkedWorktrees(porcelain: porcelain) == [
            Cleanup.Worktree(path: "/Users/me/dev/app-helm-1593", head: "ddfe5a0e", branch: "HELM-1593-export", locked: false),
            Cleanup.Worktree(path: "/Users/me/dev/app-review", head: "bed649ea", branch: nil, locked: true),
        ])
    }

    @Test func readsGitHubRemotes() {
        #expect(Cleanup.gitHubSlug("git@github.com:ValentinMumble/freedown.git\n") == "ValentinMumble/freedown")
        #expect(Cleanup.gitHubSlug("https://github.com/akeneo/agentic-ziggy") == "akeneo/agentic-ziggy")
        #expect(Cleanup.gitHubSlug("https://gitlab.com/someone/thing.git") == nil)
    }

    /// node_modules' own insides and hidden folders are not looked into
    @Test func findsNodeModules() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "freedown-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["app/node_modules/left-pad/node_modules", "monorepo/packages/web/node_modules", ".hidden/node_modules", "app/src"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        // The temporary folder is reached through /var, a link to /private/var
        let base = root.resolvingSymlinksInPath().path + "/"
        let found = Set(Cleanup.nodeModules(under: root).map { $0.resolvingSymlinksInPath().path.replacingOccurrences(of: base, with: "") })
        #expect(found == ["app/node_modules", "monorepo/packages/web/node_modules"])
    }

    /// Installing packages touches node_modules, not the project: its own files tell when it was last worked on
    @Test func aProjectsAgeLeavesNodeModulesOut() throws {
        let project = FileManager.default.temporaryDirectory.appending(path: "freedown-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: project) }
        try FileManager.default.createDirectory(at: project.appending(path: "node_modules"), withIntermediateDirectories: true)
        let manifest = project.appending(path: "package.json")
        try Data("{}".utf8).write(to: manifest)
        let old = Date(timeIntervalSinceNow: -100 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: manifest.path)
        let last = try #require(Cleanup.lastChange(project))
        #expect(abs(last.timeIntervalSince(old)) < 2)
    }

    @Test func simulatorsAndProjectsDoNotFillAgain() {
        #expect(!CleanupItem(id: "sim-801B", group: .simulators, name: "", detail: "", size: 1, action: .none).refills)
        #expect(!CleanupItem(id: "modules-/x", group: .projects, name: "", detail: "", size: 1, action: .none).refills)
    }
}
