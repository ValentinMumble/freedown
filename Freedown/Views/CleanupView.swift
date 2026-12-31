import SwiftUI

/// Disk space on this Mac that can go: a bar of what each group would free, then one line per thing, with what
/// cleaning it does, a bar of its size and one button. The same lines serve Large Files (the files in the home folder
/// from the size set in Settings, from the last search, kept across launches) and Unused Apps (the apps Clean Up's
/// measure finds not opened for a while).
struct CleanupView: View {
    enum Mode { case cleanup, largeFiles, apps }

    var mode = Mode.cleanup
    @Environment(Library.self) private var library
    @State private var confirming: CleanupItem?
    @State private var working: Set<String> = []
    @State private var results: [String: String] = [:]
    @State private var highlighted: String?
    @AppStorage(Settings.Key.largeFileMegabytes.rawValue) private var largeFileMegabytes = Cleanup.defaultLargeFileMegabytes

    /// The smallest large file shown: a bigger size than the search's applies at once
    private var minimum: Int64 { Int64(max(1, largeFileMegabytes)) << 20 }

    private var items: [CleanupItem] {
        switch mode {
        case .cleanup: (library.cleanupItems ?? []).filter { $0.group != .apps }
        case .apps: (library.cleanupItems ?? []).filter { $0.group == .apps }
        // A file just cleaned keeps its line, to say what happened
        case .largeFiles: (library.largeFiles ?? []).filter { $0.size >= minimum || results[$0.id] != nil }
        }
    }

    var body: some View {
        ScrollViewReader { proxy in
            VStack(alignment: .leading, spacing: 10) {
                switch mode {
                case .largeFiles: largeFilesPage
                case .apps: appsPage
                case .cleanup:
                    if library.cleanupItems != nil {
                        overview(proxy).padding(.horizontal, 16)
                        list
                    } else {
                        ProgressView("Measuring the Trash, Docker, caches and projects…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .task {
            if mode == .largeFiles {
                if library.largeFiles == nil && library.diskProgress == nil { await library.findLargeFiles() }
            } else if library.cleanupItems == nil {
                await measure()
            }
        }
        .confirmationDialog(
            confirming.map(question) ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            presenting: confirming
        ) { item in
            Button(buttonTitle(item), role: .destructive) { clean(item) }
        } message: { item in
            Text(item.detail)
        }
    }

    // MARK: Overview

    /// What each group would free, side by side in one bar, with its legend
    private func overview(_ proxy: ScrollViewProxy) -> some View {
        let groups = CleanupItem.Group.allCases.compactMap { group -> (CleanupItem.Group, Int64)? in
            let total = items.filter { $0.group == group && $0.cleanable }.reduce(0) { $0 + $1.size }
            return total > 0 ? (group, total) : nil
        }
        let total = groups.reduce(0) { $0 + $1.1 }
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(Format.bytes(total)) can be freed").font(.title3.weight(.semibold))
                Text(library.disk.map { "\(Format.bytes($0.free)) free now" } ?? "").foregroundStyle(.secondary)
                Spacer()
                Button("Measure Again", systemImage: "arrow.clockwise") { Task { await measure() } }
                    .disabled(!working.isEmpty)
            }
            GeometryReader { geometry in
                let gaps = CGFloat(max(0, groups.count - 1)) * 2
                HStack(spacing: 2) {
                    ForEach(groups, id: \.0) { group, size in
                        Rectangle()
                            .fill(group.color)
                            // The smallest groups stay visible as a sliver
                            .frame(width: max(2, (geometry.size.width - gaps) * CGFloat(size) / CGFloat(max(total, 1))))
                            .contentShape(Rectangle())
                            .help("\(group.title): \(Format.bytes(size)), \(Int((Double(size) / Double(max(total, 1)) * 100).rounded()))%")
                            .onTapGesture { show(group, proxy) }
                    }
                }
            }
            .frame(height: 16)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            // The legend, which also says each group's size
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(groups, id: \.0) { group, size in
                    Button {
                        show(group, proxy)
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(group.color).frame(width: 8, height: 8)
                            Text(group.title)
                            Text(Format.bytes(size)).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                }
            }
        }
    }

    private func show(_ group: CleanupItem.Group, _ proxy: ScrollViewProxy) {
        guard let first = items.first(where: { $0.group == group }) else { return }
        withAnimation { proxy.scrollTo(first.id, anchor: .top) }
        highlighted = first.id
        Task {
            try? await Task.sleep(for: .seconds(2))
            if highlighted == first.id { highlighted = nil }
        }
    }

    // MARK: List

    private var list: some View {
        // Every row's bar shares one scale, so bars compare across groups
        let largest = max(items.map(\.size).max() ?? 1, 1)
        return List {
            if mode != .cleanup {
                ForEach(items) { row($0, largest: largest) }
            } else {
                ForEach(CleanupItem.Group.allCases, id: \.self) { group in
                    let rows = items.filter { $0.group == group }
                    if !rows.isEmpty {
                        Section {
                            ForEach(rows) { row($0, largest: largest) }
                        } header: {
                            HStack(spacing: 6) {
                                Circle().fill(group.color).frame(width: 8, height: 8)
                                Text(group.title)
                                Spacer()
                                Text(Format.bytes(rows.filter(\.cleanable).reduce(0) { $0 + $1.size }))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: Unused apps

    @ViewBuilder
    private var appsPage: some View {
        if library.cleanupItems != nil {
            let apps = items
            HStack(alignment: .firstTextBaseline) {
                Text("\(Format.count(apps.count, "app")), \(Format.bytes(apps.reduce(0) { $0 + $1.size }))").font(.title3.weight(.semibold))
                Text(library.disk.map { "\(Format.bytes($0.free)) free now" } ?? "").foregroundStyle(.secondary)
                Spacer()
                Button("Measure Again", systemImage: "arrow.clockwise") { Task { await measure() } }
                    .disabled(!working.isEmpty)
            }
            .padding(.horizontal, 16)
            HStack(spacing: 4) {
                Text("Not opened for \(Cleanup.unusedDays) days")
                SettingsLink { Text("Change…") }.buttonStyle(.link)
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            if apps.isEmpty {
                ContentUnavailableView(
                    "No unused app", systemImage: "app.dashed",
                    description: Text(
                        "Every app was opened in the last \(Cleanup.unusedDays) days, works in the background, or is kept for good."))
            } else {
                list
            }
        } else {
            ProgressView("Looking at your apps…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Large files

    @ViewBuilder
    private var largeFilesPage: some View {
        if library.largeFiles != nil {
            let files = items
            HStack(alignment: .firstTextBaseline) {
                Text("\(Format.count(files.count, "file")), \(Format.bytes(files.reduce(0) { $0 + $1.size }))").font(.title3.weight(.semibold))
                Text(library.disk.map { "\(Format.bytes($0.free)) free now" } ?? "").foregroundStyle(.secondary)
                Spacer()
                if let seen = library.diskProgress {
                    ProgressView().controlSize(.small)
                    Text("\(seen.formatted()) items looked at").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    if let searched = library.largeFilesSearched {
                        Text("Looked \(searched.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                            .help("Files moved or deleted since are left out. A new file shows after Look Again.")
                    }
                    Button("Look Again", systemImage: "arrow.clockwise") {
                        results = [:]
                        Task { await library.findLargeFiles() }
                    }
                    .disabled(!working.isEmpty)
                }
            }
            .padding(.horizontal, 16)
            HStack(spacing: 4) {
                Text("From \(Format.bytes(minimum))")
                SettingsLink { Text("Change…") }.buttonStyle(.link)
                if let searched = library.largeFilesMinimum, minimum < searched, library.diskProgress == nil {
                    Text("The last search looked from \(Format.bytes(searched)): Look Again to find the files in between.")
                        .foregroundStyle(.orange)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            DiskFailureNote().padding(.horizontal, 16)
            if files.isEmpty {
                ContentUnavailableView(
                    "No large file", systemImage: "scalemass",
                    description: Text("Nothing of \(Format.bytes(minimum)) or more outside what Clean Up, iCloud Drive and Photos cover."))
            } else {
                list
            }
        } else if library.diskFailure != nil, library.diskProgress == nil {
            DiskFailurePage()
        } else {
            ProgressView {
                Text("Measuring every folder… \((library.diskProgress ?? 0).formatted()) items so far")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func row(_ item: CleanupItem, largest: Int64) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(item.name).fontWeight(.medium)
                Text(item.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                // Its size against the largest line; grey when it can't be cleaned from here
                GeometryReader { geometry in
                    Capsule()
                        .fill(item.cleanable ? item.group.color : Color.secondary.opacity(0.35))
                        .frame(width: max(2, geometry.size.width * CGFloat(item.size) / CGFloat(largest)))
                }
                .frame(height: 4)
                if let result = results[item.id] {
                    Text(result).font(.callout).foregroundStyle(result.hasPrefix("Freed") || result == "In the Trash" ? .green : .red)
                }
            }
            Spacer()
            Text(Format.bytes(item.size)).monospacedDigit()
            if let target = item.reveal {
                Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([target]) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show in Finder")
            }
            if working.contains(item.id) {
                ProgressView().controlSize(.small)
            } else if let app = item.quitFirst {
                Text("Quit \(app) first").font(.callout).foregroundStyle(.secondary)
            } else if case .none = item.action {
                EmptyView()
            } else {
                Button(buttonTitle(item)) { confirming = item }
                    .disabled(!item.cleanable)
            }
        }
        .padding(.vertical, 2)
        .listRowBackground(highlighted == item.id ? Color.accentColor.opacity(0.12) : nil)
        .contextMenu {
            if item.appBundle != nil {
                Button("Always Keep This App") { library.keepApp(item) }
            }
            if item.group == .files, let target = item.reveal {
                Button("Always Skip This File") { library.skip(target.path) }
                Button("Always Skip Its Folder") { library.skip(target.deletingLastPathComponent().path) }
            }
        }
    }

    // MARK: Actions

    private func buttonTitle(_ item: CleanupItem) -> String {
        switch item.action {
        case .emptyTrash: "Empty Trash…"
        case .moveToTrash, .trashWorktree: "Move to Trash…"
        case .command where item.group == .simulators: "Delete…"
        default: "Clean…"
        }
    }

    private func question(_ item: CleanupItem) -> String {
        switch item.action {
        case .emptyTrash: "Empty the Trash (\(Format.bytes(item.size)))? This can't be undone."
        case .moveToTrash: "Move \(item.name) (\(Format.bytes(item.size))) to the Trash?"
        case .trashWorktree: "Move the \(item.name) worktree (\(Format.bytes(item.size))) to the Trash?"
        case .command where item.group == .simulators: "Delete the \(item.name) (\(Format.bytes(item.size)))?"
        default: "Clean \(item.name) (\(Format.bytes(item.size)))?"
        }
    }

    private func clean(_ item: CleanupItem) {
        working.insert(item.id)
        results[item.id] = nil
        Task {
            results[item.id] = await library.clean(item)
            working.remove(item.id)
        }
    }

    private func measure() async {
        results = [:]
        await library.scanCleanup()
        library.readDisk()
    }
}

extension CleanupItem.Group {
    /// One fixed color per group, in the palette's order
    var color: Color { Palette.color(CleanupItem.Group.allCases.firstIndex(of: self)!) }
}
