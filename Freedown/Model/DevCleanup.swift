import Foundation

/// Developer leftovers: iOS simulator runtimes, the `node_modules` of projects left alone for a while, and git
/// worktrees whose work is done.
extension Cleanup {
    // MARK: Simulators

    struct SimulatorRuntime: Equatable {
        let identifier: String
        let name: String
        let size: Int64
        let mount: String?
    }

    /// Xcode's simctl, when Xcode is installed: xcrun alone would offer to install the developer tools
    static func simctl() -> String? {
        guard let developer = developerFolder() else { return nil }
        let path = "\(developer)/usr/bin/simctl"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }

    /// Xcode's or the command line tools' folder, nil when neither is installed
    static func developerFolder() -> String? {
        let folder = run("/usr/bin/xcode-select", ["-p"]).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return !folder.isEmpty && FileManager.default.fileExists(atPath: folder) ? folder : nil
    }

    /// The runtimes `simctl runtime list -j` prints that can be deleted, named "iOS 27.2"
    static func simulatorRuntimes(json: Data) -> [SimulatorRuntime] {
        guard let runtimes = (try? JSONSerialization.jsonObject(with: json)) as? [String: [String: Any]] else { return [] }
        return runtimes.values.compactMap { runtime -> SimulatorRuntime? in
            guard runtime["deletable"] as? Bool != false, let identifier = runtime["identifier"] as? String else { return nil }
            // com.apple.CoreSimulator.SimRuntime.iOS-27-2 → iOS
            let platform = (runtime["runtimeIdentifier"] as? String)?
                .components(separatedBy: "SimRuntime.").last?.components(separatedBy: "-").first ?? "Simulator"
            let version = runtime["version"] as? String ?? ""
            return SimulatorRuntime(
                identifier: identifier, name: "\(platform) \(version)".trimmingCharacters(in: .whitespaces),
                size: (runtime["sizeBytes"] as? NSNumber)?.int64Value ?? 0, mount: runtime["mountPath"] as? String)
        }
        .sorted { $0.size > $1.size }
    }

    static func simulators() -> [CleanupItem] {
        guard let simctl = simctl() else { return [] }
        return simulatorRuntimes(json: Data(run(simctl, ["runtime", "list", "-j"]).output.utf8)).map { runtime in
            CleanupItem(
                id: "sim-\(runtime.identifier)", group: .simulators, name: "\(runtime.name) simulator",
                detail: "Xcode downloads it again when you run an app on this version (Xcode › Settings › Components). Its simulators stop working until then.",
                size: runtime.size, action: .command(simctl, ["runtime", "delete", runtime.identifier]),
                reveal: runtime.mount.map { URL(filePath: $0) })
        }
    }

    /// What a runtime still takes, 0 once deleted
    static func simulatorSize(_ identifier: String) -> Int64 {
        guard let simctl = simctl() else { return 0 }
        return simulatorRuntimes(json: Data(run(simctl, ["runtime", "list", "-j"]).output.utf8)).first { $0.identifier == identifier }?.size ?? 0
    }

    // MARK: Projects

    /// Folders in the home folder where code usually lives
    static let projectRoots = ["dev", "Developer", "Projects", "projects", "code", "Code", "src", "repos", "git", "GitHub", "Documents/GitHub"]

    /// Folders not worth walking into while looking for node_modules: they hold builds or other tools' packages
    private static let skippedFolders: Set<String> = ["vendor", "Pods", "build", "dist", "DerivedData", "target", "var"]

    /// Every `node_modules` under `root`, at most `depth` folders down. Hidden folders and node_modules' own insides
    /// are not looked into.
    static func nodeModules(under root: URL, depth: Int = 5) -> [URL] {
        var found: [URL] = []
        func walk(_ folder: URL, _ level: Int) {
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            guard level <= depth,
                let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            else { return }
            for child in children {
                let values = try? child.resourceValues(forKeys: Set(keys))
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                if child.lastPathComponent == "node_modules" {
                    found.append(child)
                } else if !skippedFolders.contains(child.lastPathComponent) {
                    walk(child, level + 1)
                }
            }
        }
        walk(root, 1)
        return found
    }

    /// When a project last changed: its own files and folders, node_modules left out since installs touch it, and the
    /// git repository it sits in, whose index changes with every commit, checkout or pull
    static func lastChange(_ project: URL) -> Date? {
        let children = (try? FileManager.default.contentsOfDirectory(at: project, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        var dates = children.filter { $0.lastPathComponent != "node_modules" }.compactMap(changed)
        var folder = project
        while folder.path != home.path && folder.pathComponents.count > 1 {
            let git = folder.appending(path: ".git")
            if FileManager.default.fileExists(atPath: git.path) {
                dates += [git.appending(path: "index"), git].compactMap(changed)
                break
            }
            folder.deleteLastPathComponent()
        }
        return dates.max()
    }

    private static func changed(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// The node_modules of projects not changed for `unusedDays`, leaving out those inside `skipped` folders
    static func oldNodeModules(unusedDays: Int, skipped: [String], now: Date = .now) -> [CleanupItem] {
        let roots = projectRoots.map { home.appending(path: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        // ~/dev and ~/Developer can be the same folder on a case-insensitive disk
        let modules = Set(roots.flatMap { nodeModules(under: $0) }.map(\.standardizedFileURL.path))
        return modules.sorted().compactMap { path -> CleanupItem? in
            guard !isInside(path, skipped) else { return nil }
            let folder = URL(filePath: path)
            let project = folder.deletingLastPathComponent()
            guard let last = lastChange(project), now.timeIntervalSince(last) > Double(unusedDays) * 86_400 else { return nil }
            let place = project.path.replacingOccurrences(of: home.path, with: "~")
            return CleanupItem(
                id: "modules-\(path)", group: .projects, name: "\(project.lastPathComponent) node_modules",
                detail: "In \(place), not changed since \(last.formatted(date: .abbreviated, time: .omitted)). Moved to the Trash; npm install brings it back.",
                size: allocated(folder), action: .moveToTrash(folder), reveal: folder)
        }
    }

    // MARK: Worktrees

    struct Worktree: Equatable {
        let path: String
        let head: String
        let branch: String?
        let locked: Bool
    }

    /// The linked worktrees `git worktree list --porcelain` prints: the first block is the main one, left out
    static func linkedWorktrees(porcelain: String) -> [Worktree] {
        let blocks = porcelain.components(separatedBy: "\n\n").map { $0.split(separator: "\n").map(String.init) }.filter { !$0.isEmpty }
        return blocks.dropFirst().compactMap { lines -> Worktree? in
            guard let first = lines.first, first.hasPrefix("worktree ") else { return nil }
            let head = lines.first { $0.hasPrefix("HEAD ") }.map { String($0.dropFirst("HEAD ".count)) } ?? ""
            let branch = lines.first { $0.hasPrefix("branch refs/heads/") }.map { String($0.dropFirst("branch refs/heads/".count)) }
            return Worktree(
                path: String(first.dropFirst("worktree ".count)), head: head, branch: branch,
                locked: lines.contains { $0 == "locked" || $0.hasPrefix("locked ") })
        }
    }

    /// "owner/name" of a GitHub remote URL, ssh or https
    static func gitHubSlug(_ remote: String) -> String? {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let range = trimmed.range(of: #"github\.com[:/][^/]+/[^/]+?(\.git)?$"#, options: .regularExpression) else { return nil }
        var slug = String(trimmed[range].dropFirst("github.com/".count))
        if slug.hasSuffix(".git") { slug.removeLast(4) }
        return slug
    }

    static func git() -> String? {
        tool("git", in: ["/opt/homebrew/bin", "/usr/local/bin"]) ?? (developerFolder() != nil ? "/usr/bin/git" : nil)
    }

    /// Linked worktrees whose work is done: nothing uncommitted, and their commit already in the default branch, or
    /// their branch's pull request merged or closed with nothing added since. A worktree with an open pull request,
    /// no pull request or local changes stays.
    static func finishedWorktrees() -> [CleanupItem] {
        guard let git = git() else { return [] }
        let gh = tool("gh", in: ["/opt/homebrew/bin", "/usr/local/bin"])
        let roots = projectRoots.map { home.appending(path: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        // Repositories one or two folders down: ~/dev/app and ~/dev/personal/app
        var repositories = Set<String>()
        for root in roots {
            let first = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for folder in first + first.flatMap({ (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }) {
                var isFolder: ObjCBool = false
                if FileManager.default.fileExists(atPath: folder.appending(path: ".git").path, isDirectory: &isFolder), isFolder.boolValue {
                    repositories.insert(folder.standardizedFileURL.path)
                }
            }
        }
        let found = Locked([CleanupItem]())
        let list = Array(repositories)
        DispatchQueue.concurrentPerform(iterations: list.count) { index in
            let repository = list[index]
            let slug = gitHubSlug(run(git, ["-C", repository, "remote", "get-url", "origin"]).output)
            for worktree in linkedWorktrees(porcelain: run(git, ["-C", repository, "worktree", "list", "--porcelain"]).output) {
                guard !worktree.locked, FileManager.default.fileExists(atPath: worktree.path),
                    run(git, ["-C", worktree.path, "status", "--porcelain"]).output.isEmpty,
                    let reason = finishedReason(worktree, git: git, gh: gh, slug: slug)
                else { continue }
                let folder = URL(filePath: worktree.path)
                let item = CleanupItem(
                    id: "worktree-\(worktree.path)", group: .projects, name: folder.lastPathComponent,
                    detail: "Git worktree of \(URL(filePath: repository).lastPathComponent)\(worktree.branch.map { " on \($0)" } ?? ""): \(reason), nothing uncommitted. Moved to the Trash and taken off git's list; the branch stays.",
                    size: allocated(folder), action: .trashWorktree(folder, repository: URL(filePath: repository)), reveal: folder)
                found.update { $0.append(item) }
            }
        }
        return found.value.sorted { $0.size > $1.size }
    }

    /// Why the worktree's work is done, or nil when it may not be
    private static func finishedReason(_ worktree: Worktree, git: String, gh: String?, slug: String?) -> String? {
        if let branch = worktree.branch, let gh, let slug {
            let output = run(gh, ["pr", "list", "--repo", slug, "--head", branch, "--state", "all", "--json", "number,state,headRefOid", "--limit", "10"]).output
            let pulls = (try? JSONSerialization.jsonObject(with: Data(output.utf8))) as? [[String: Any]] ?? []
            if pulls.contains(where: { $0["state"] as? String == "OPEN" }) { return nil }
            if let done = pulls.first(where: { $0["headRefOid"] as? String == worktree.head }), let number = done["number"] as? Int {
                return "pull request #\(number) \(done["state"] as? String == "MERGED" ? "merged" : "closed")"
            }
        }
        // A branch just made from main is in main too: only one with commits of its own counts as merged
        guard let branch = worktree.branch,
            run(git, ["-C", worktree.path, "reflog", "show", "--format=%gs", "refs/heads/\(branch)"]).output.contains("commit")
        else { return nil }
        for base in ["origin/main", "origin/master", "origin/develop"]
        where run(git, ["-C", worktree.path, "merge-base", "--is-ancestor", "HEAD", base]).problem == nil
            && run(git, ["-C", worktree.path, "rev-parse", "--verify", "--quiet", base]).problem == nil
        {
            return "its last commit is in \(base)"
        }
        return nil
    }
}
