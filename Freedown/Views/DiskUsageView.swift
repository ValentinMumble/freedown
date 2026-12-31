import SwiftUI

/// Where the disk's space goes: what Freedown measured against macOS and the free space, what grew since an earlier
/// measure, and the biggest folders and files, one level at a time.
struct DiskUsageView: View {
    @Environment(Library.self) private var library
    /// The folder shown, nil for the places measured
    @State private var folder: String?
    @State private var since = DiskUsage.Since.week

    var body: some View {
        Group {
            if let report = library.diskReport {
                VStack(alignment: .leading, spacing: 10) {
                    overview(report).padding(.horizontal, 16)
                    DiskFailureNote().padding(.horizontal, 16)
                    List {
                        growthSection
                        biggestSection(report)
                    }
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
        .task {
            if library.diskReport == nil { await library.scanDisk() }
        }
    }

    // MARK: Overview

    /// One part of the disk bar
    private struct Part: Identifiable {
        let name: String
        let size: Int64
        let color: Color
        var id: String { name }
    }

    private func parts(_ report: DiskUsage.Report) -> [Part] {
        let measured = report.roots.reduce(0) { $0 + $1.size }
        var parts = report.roots.enumerated().map { index, root in
            Part(name: DiskUsage.rootName(root.path), size: root.size, color: Palette.color(index))
        }
        if let disk = library.disk, disk.used > measured {
            parts.append(Part(name: "macOS and system data", size: disk.used - measured, color: Color.secondary.opacity(0.5)))
        }
        return parts
    }

    private func overview(_ report: DiskUsage.Report) -> some View {
        let parts = parts(report)
        let total = max(library.disk?.total ?? parts.reduce(0) { $0 + $1.size }, 1)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                if let disk = library.disk {
                    Text("\(Format.bytes(disk.used)) used of \(Format.bytes(disk.total))").font(.title3.weight(.semibold))
                    Text("\(Format.bytes(disk.free)) free").foregroundStyle(.secondary)
                }
                Spacer()
                if let seen = library.diskProgress {
                    ProgressView().controlSize(.small)
                    Text("\(seen.formatted()) items looked at").foregroundStyle(.secondary).monospacedDigit()
                } else {
                    Text("Measured \(report.date.formatted(.relative(presentation: .named)))").foregroundStyle(.secondary)
                    Button("Measure Again", systemImage: "arrow.clockwise") { Task { await library.scanDisk() } }
                }
            }
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ForEach(parts) { part in
                        Rectangle()
                            .fill(part.color)
                            .frame(width: max(2, geometry.size.width * CGFloat(part.size) / CGFloat(total)))
                            .help("\(part.name): \(Format.bytes(part.size))")
                    }
                    Spacer(minLength: 0)
                }
            }
            .frame(height: 16)
            .background(.quaternary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 190), alignment: .leading)], alignment: .leading, spacing: 4) {
                ForEach(parts) { part in
                    HStack(spacing: 6) {
                        Circle().fill(part.color).frame(width: 8, height: 8)
                        Text(part.name)
                        Text(Format.bytes(part.size)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .font(.callout)
                }
            }
            if !report.containers {
                Text("Other apps' private folders were left out: Freedown needs Full Disk Access to measure them.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Growth

    private var baseline: DiskUsage.Snapshot? { DiskUsage.baseline(library.diskHistory, since: since) }

    @ViewBuilder
    private var growthSection: some View {
        Section {
            if let baseline, let current = library.diskHistory.last {
                let changes = DiskUsage.growth(from: baseline.sizes, to: current.sizes)
                if changes.isEmpty {
                    Text("Nothing grew by 500 MB or more.").foregroundStyle(.secondary)
                }
                ForEach(changes, id: \.path) { change in
                    HStack {
                        Image(systemName: "arrow.up.right").foregroundStyle(.orange)
                        Text(short(change.path)).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text("+\(Format.bytes(change.change))").monospacedDigit().foregroundStyle(.orange)
                        finderButton(change.path)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { open(change.path) }
                    .help("Show it below")
                }
            } else {
                Text("Freedown measures once a day while it is open: what grew shows here after the next measure.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text(baseline.map { "Grew since \($0.date.formatted(date: .abbreviated, time: .omitted))" } ?? "What grew")
                Spacer()
                Picker("Since", selection: $since) {
                    ForEach(DiskUsage.Since.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    // MARK: Biggest

    private func biggestSection(_ report: DiskUsage.Report) -> some View {
        let rows = folder.map { library.diskChildren[$0] ?? [] } ?? report.roots
        let parentSize = folder.flatMap { library.diskSizes[$0] } ?? rows.reduce(0) { $0 + $1.size }
        let shown = rows.reduce(0) { $0 + $1.size }
        let largest = max(rows.map(\.size).max() ?? 1, 1)
        return Section {
            ForEach(rows, id: \.path) { entry in row(entry, largest: largest) }
            if folder != nil, parentSize - shown >= DiskUsage.keep {
                HStack {
                    Image(systemName: "ellipsis.circle").foregroundStyle(.secondary)
                    Text("Smaller items").foregroundStyle(.secondary)
                    Spacer()
                    Text(Format.bytes(parentSize - shown)).monospacedDigit().foregroundStyle(.secondary)
                }
            }
        } header: {
            breadcrumbs
        }
    }

    private var breadcrumbs: some View {
        HStack(spacing: 4) {
            Button("Everything") { folder = nil }.buttonStyle(.link)
            ForEach(crumbs, id: \.self) { path in
                Image(systemName: "chevron.right").imageScale(.small).foregroundStyle(.tertiary)
                Button(name(path)) { folder = path }.buttonStyle(.link)
            }
            Spacer()
        }
    }

    /// The folders from the place measured down to the one shown
    private var crumbs: [String] {
        guard let folder, let root = library.diskReport?.roots.map(\.path).first(where: { folder == $0 || folder.hasPrefix($0 + "/") }) else {
            return []
        }
        var paths = [folder]
        var current = folder
        while current != root, current.count > root.count {
            current = (current as NSString).deletingLastPathComponent
            paths.insert(current, at: 0)
        }
        return paths
    }

    private func row(_ entry: DiskUsage.Entry, largest: Int64) -> some View {
        let opens = entry.folder && !(library.diskChildren[entry.path] ?? []).isEmpty
        let change = baseline.flatMap { old in old.sizes[entry.path].map { entry.size - $0 } }
        return HStack(spacing: 10) {
            Image(systemName: entry.folder ? "folder" : entry.path.hasSuffix(".app") ? "app" : "doc")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(name(entry.path)).lineLimit(1).truncationMode(.middle)
                GeometryReader { geometry in
                    Capsule()
                        .fill(Color.accentColor.opacity(0.7))
                        .frame(width: max(2, geometry.size.width * CGFloat(entry.size) / CGFloat(largest)))
                }
                .frame(height: 4)
            }
            Spacer()
            if let change, abs(change) >= 50 << 20 {
                Text("\(change > 0 ? "+" : "−")\(Format.bytes(abs(change)))")
                    .font(.callout).monospacedDigit()
                    .foregroundStyle(change > 0 ? Color.orange : Color.green)
            }
            Text(Format.bytes(entry.size)).monospacedDigit()
            finderButton(entry.path)
            Image(systemName: "chevron.right").foregroundStyle(.tertiary).opacity(opens ? 1 : 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture { if opens { folder = entry.path } }
    }

    private func finderButton(_ path: String) -> some View {
        Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Show in Finder")
    }

    /// Shows the folder's contents, or the folder it is in for a file
    private func open(_ path: String) {
        folder = (library.diskChildren[path] ?? []).isEmpty ? (path as NSString).deletingLastPathComponent : path
    }

    private func name(_ path: String) -> String {
        library.diskReport?.roots.contains { $0.path == path } == true ? DiskUsage.rootName(path) : (path as NSString).lastPathComponent
    }

    private func short(_ path: String) -> String {
        path.replacingOccurrences(of: Cleanup.home.path, with: "~")
    }
}

/// Says that the last disk pass failed, above what the one before it found. Disk Usage and Large Files share the pass.
struct DiskFailureNote: View {
    @Environment(Library.self) private var library

    var body: some View {
        if let failure = library.diskFailure, library.diskProgress == nil {
            Label(
                "macOS would not list \(failure.place) \(failure.date.formatted(.relative(presentation: .named))), so this is the measure before it.",
                systemImage: "exclamationmark.triangle"
            )
            .font(.callout)
            .foregroundStyle(.orange)
        }
    }
}

/// The same when there is no measure to show
struct DiskFailurePage: View {
    @Environment(Library.self) private var library

    var body: some View {
        ContentUnavailableView {
            Label("Nothing measured", systemImage: "exclamationmark.triangle")
        } description: {
            Text("macOS would not list \(library.diskFailure?.place ?? "the disk").")
        } actions: {
            Button("Measure Again") { Task { await library.scanDisk() } }
        }
    }
}
