// Find files on a drive by name.
//
// The index is not built here: `ntfsrw find --serve <disk>` starts a co-process
// (tools/ntfsfind.c) that reads the drive's file table once — about a second for
// a few hundred thousand files — and then answers each query from memory. This
// file starts that process, talks to it over a pipe, and shows the answers.

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SearchHit: Identifiable, Hashable {
    let id: Int
    let isFolder: Bool
    let size: Int64            // -1: not known (the folders were walked, see ntfsfind)
    let modified: Date?
    let path: String           // below the top of the drive

    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }

    var sizeText: String {
        isFolder || size < 0 ? "—" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file)
    }
    var modifiedText: String {
        guard let modified else { return "—" }
        return modified.formatted(date: .abbreviated, time: .shortened)
    }
}

final class FileSearch: ObservableObject {
    enum Phase: Equatable {
        case idle
        case indexing(Int)                                  // items read so far (a walk reports them)
        case ready(items: Int, seconds: Double, walked: Bool)
        case failed(String)
    }

    static let limit = 500

    @Published var phase: Phase = .idle
    @Published var query = ""
    @Published var hits: [SearchHit] = []
    @Published var total = 0
    @Published private(set) var drive: Drive?
    /// Rows selected in the window. Kept here, not in the view: the Command Line Tools
    /// cannot build SwiftUI's @State (its macro plug-in ships only with Xcode).
    @Published var selection = Set<SearchHit.ID>()

    private var process: Process?
    private var input: FileHandle?
    private let parser = DispatchQueue(label: "ntfsrw.search")
    private var buffer = Data()                             // parser queue only
    private var incoming: (id: Int, total: Int, hits: [SearchHit])?   // parser queue only
    private var latest = 0                                  // id of the newest query; main thread only
    private var debounce: DispatchWorkItem?

    /// Read the file list of `drive` and get ready to answer queries about it.
    func start(_ drive: Drive) {
        stop()
        self.drive = drive
        phase = .indexing(0)
        hits = []; total = 0

        let p = Process()
        p.executableURL = URL(fileURLWithPath: DriveStore.cliPath)
        p.arguments = ["find", "--serve", drive.id]
        var env = ProcessInfo.processInfo.environment
        env["NTFSRW_FROM_APP"] = "1"
        env["NTFSRW_LANG"] = Language.current
        p.environment = env
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardInput = inp
        p.standardError = FileHandle.nullDevice
        out.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self else { return }
            self.parser.async { self.consume(data, from: p) }
        }
        p.terminationHandler = { [weak self] finished in
            DispatchQueue.main.async {
                guard let self, self.process === finished else { return }
                self.process = nil
                self.input = nil
                if case .indexing = self.phase {
                    self.phase = .failed(L("The file list of this drive could not be read."))
                }
            }
        }
        do { try p.run() } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        process = p
        input = inp.fileHandleForWriting
    }

    /// Forget the index and end the co-process.
    func stop() {
        debounce?.cancel()
        if let p = process {
            process = nil
            send("quit")
            (p.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
            if p.isRunning { p.terminate() }
        }
        input = nil
        drive = nil
        phase = .idle
        hits = []; total = 0; selection = []
    }

    /// Read the drive's file list again (files added since the last time appear).
    func reindex() {
        guard process != nil, let drive else { return }
        if case .indexing = phase { return }
        phase = .indexing(0)
        if !send("reindex") { start(drive) }
    }

    /// Call when the text in the search field changed.
    func queryChanged() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.runQuery() }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
    }

    private func runQuery() {
        guard case .ready = phase else { return }
        let text = query.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespaces)
        latest += 1
        if text.isEmpty {
            hits = []; total = 0; selection = []
            return
        }
        send("q\t\(latest)\t\(Self.limit)\t\(text)")
    }

    @discardableResult private func send(_ line: String) -> Bool {
        guard let input, let data = (line + "\n").data(using: .utf8) else { return false }
        do { try input.write(contentsOf: data); return true } catch { return false }
    }

    /// Development aid for the snapshots: a finished search, without a drive behind it.
    func sample(drive: Drive) {
        self.drive = drive
        phase = .ready(items: 174_960, seconds: 1.2, walked: false)
        query = "report 2026"
        total = 1_204
        let day = 86_400.0, base = Date(timeIntervalSince1970: 1_797_000_000)
        let rows: [(String, Bool, Int64, Double)] = [
            ("Work/Reports/Report 2026.docx", false, 482_113, 2), ("Work/Reports 2026", true, 0, 9),
            ("Work/Reports 2026/Annual report 2026 (final).pdf", false, 3_920_448, 9),
            ("Work/Reports 2026/Annual report 2026 (draft 3).pdf", false, 3_811_020, 16),
            ("Backups/2026-11/Documents/Quarterly report Q3 2026.xlsx", false, 96_530, 44),
            ("Photos/Scans/expense-report-2026-03.jpg", false, 2_204_771, 260),
            ("Projects/site-survey/field report 2026-05-14.md", false, 8_402, 210),
            ("Projects/site-survey/export/report_2026_summary.csv", false, 15_870, 209),
            ("Archive/Old laptop/Desktop/lab report 2026 notes.txt", false, 2_113, 300)]
        hits = rows.enumerated().map {
            SearchHit(id: $0.offset, isFolder: $0.element.1, size: $0.element.2,
                      modified: base.addingTimeInterval(-$0.element.3 * day), path: $0.element.0)
        }
    }

    // MARK: answers (see the protocol at the top of tools/ntfsfind.c)

    private func consume(_ data: Data, from source: Process) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 0x0a) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...end)
            handle(line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init), from: source)
        }
    }

    private func handle(_ f: [String], from source: Process) {
        func onMain(_ work: @escaping (FileSearch) -> Void) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.process === source else { return }     // an answer from a process we dropped
                work(self)
            }
        }
        switch f.first {
        case "progress" where f.count >= 2:
            let n = Int(f[1]) ?? 0
            onMain { $0.phase = .indexing(n) }
        case "ready" where f.count >= 4:
            let items = Int(f[1]) ?? 0, seconds = (Double(f[2]) ?? 0) / 1000, walked = f[3] == "walk"
            onMain {
                $0.phase = .ready(items: items, seconds: seconds, walked: walked)
                $0.runQuery()
            }
        case "error":
            onMain { $0.phase = .failed(L("The file list of this drive could not be read.")) }
        case "r" where f.count >= 3:
            incoming = (Int(f[1]) ?? -1, Int(f[2]) ?? 0, [])
        case "f" where f.count >= 5:
            guard incoming != nil else { return }
            let seconds = Double(f[3]) ?? 0
            incoming!.hits.append(SearchHit(id: incoming!.hits.count, isFolder: f[1] == "d", size: Int64(f[2]) ?? -1,
                                            modified: seconds > 0 ? Date(timeIntervalSince1970: seconds) : nil, path: f[4]))
        case "end":
            guard let done = incoming else { return }
            incoming = nil
            onMain {
                guard done.id == $0.latest else { return }      // the text has changed since
                $0.selection = []                               // rows are numbered per answer
                $0.hits = done.hits
                $0.total = done.total
            }
        default:
            break
        }
    }
}

// MARK: - Window

private enum FileIcons {
    private static var cache: [String: NSImage] = [:]

    static func icon(for hit: SearchHit) -> NSImage {
        let key = hit.isFolder ? "/" : (hit.name as NSString).pathExtension.lowercased()
        if let image = cache[key] { return image }
        let type: UTType = hit.isFolder ? .folder : (UTType(filenameExtension: key) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        cache[key] = image
        return image
    }
}

struct SearchView: View {
    @ObservedObject var store: DriveStore
    @ObservedObject var search: FileSearch
    @FocusState private var fieldFocused: Bool

    /// Drives that are mounted one way or the other.
    private var searchable: [Drive] { store.drives.filter { !$0.mountPoint.isEmpty } }

    var body: some View {
        VStack(spacing: 0) {
            bar
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            status
        }
        .frame(minWidth: 620, minHeight: 360)
        .onAppear { fieldFocused = true }
        .onChange(of: search.query) { search.queryChanged() }
        .onChange(of: store.drives) {
            // the drive was ejected or remounted somewhere else: its index is of no use any more
            guard let current = search.drive else { return }
            let now = store.drives.first { $0.id == current.id }
            if now == nil || now!.mountPoint.isEmpty { search.stop() }
            else if now!.mountPoint != current.mountPoint || now!.state != current.state { search.start(now!) }
        }
    }

    private var bar: some View {
        HStack(spacing: 8) {
            if searchable.count > 1 || search.drive == nil {
                Picker("Drive", selection: Binding(
                    get: { search.drive?.id ?? "" },
                    set: { id in if let d = searchable.first(where: { $0.id == id }) { search.start(d) } })) {
                    if search.drive == nil { Text("Choose a drive").tag("") }
                    ForEach(searchable) { Text($0.name).tag($0.id) }
                }
                .labelsHidden()
                .frame(width: 170)
            }
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search file and folder names", text: $search.query)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                if !search.query.isEmpty {
                    Button { search.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Clear")
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
            Button { search.reindex() } label: { Image(systemName: "arrow.clockwise") }
                .help("Read the drive's file list again")
                .disabled(search.drive == nil)
        }
        .padding(10)
    }

    @ViewBuilder private var content: some View {
        switch search.phase {
        case .idle:
            Placeholder(symbol: "externaldrive.badge.questionmark", title: L("No drive to search"),
                        message: L("Connect an NTFS drive, or choose one above."))
        case .indexing:
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading the file list…").font(.system(size: 12)).foregroundStyle(.secondary)
            }
        case .failed(let text):
            Placeholder(symbol: "exclamationmark.triangle", title: L("Search is not available"), message: text)
        case .ready:
            if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                Placeholder(symbol: "magnifyingglass",
                            title: L("Search “\(search.drive?.name ?? "")”"),
                            message: L("Type part of a file or folder name. Several words narrow the search; * and ? make a pattern, like *.jpg."))
            } else if search.hits.isEmpty {
                Placeholder(symbol: "magnifyingglass", title: L("Nothing found"),
                            message: L("No file or folder name contains that."))
            } else {
                table
            }
        }
    }

    private var table: some View {
        Table(search.hits, selection: $search.selection) {
            TableColumn("Name") { hit in
                HStack(spacing: 6) {
                    Image(nsImage: FileIcons.icon(for: hit)).resizable().frame(width: 16, height: 16)
                    Text(hit.name).lineLimit(1).truncationMode(.middle)
                }
            }
            .width(min: 160, ideal: 270)
            TableColumn("Folder") { hit in
                Text(hit.folder.isEmpty ? "—" : hit.folder)
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            }
            .width(min: 120, ideal: 260)
            TableColumn("Size") { hit in
                Text(hit.sizeText).foregroundStyle(.secondary).monospacedDigit()
            }
            .width(min: 60, ideal: 76, max: 110)
            TableColumn("Modified") { hit in
                Text(hit.modifiedText).foregroundStyle(.secondary).monospacedDigit().lineLimit(1)
            }
            .width(min: 90, ideal: 140, max: 190)
        }
        .contextMenu(forSelectionType: SearchHit.ID.self) { ids in
            if !ids.isEmpty {
                Button("Show in Finder") { reveal(ids) }
                Button("Open") { open(ids) }
                Divider()
                Button("Copy Path") { copy(ids) }
            }
        } primaryAction: { ids in
            reveal(ids)
        }
    }

    private var status: some View {
        HStack(spacing: 6) {
            Text(statusText).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private var statusText: String {
        switch search.phase {
        case .idle, .failed:
            return ""
        case .indexing(let n):
            return n > 0 ? L("Reading the file list: \(n.formatted()) so far")
                         : L("Reading the file list…")
        case .ready(let items, let seconds, _):
            if search.query.trimmingCharacters(in: .whitespaces).isEmpty {
                let time = seconds.formatted(.number.precision(.fractionLength(1)))
                return L("\(items.formatted()) files and folders, listed in \(time) s")
            }
            if search.total > search.hits.count {
                return L("Found: \(search.total.formatted()). Shown: the first \(search.hits.count.formatted()).")
            }
            return L("Found: \(search.total.formatted())")
        }
    }

    // MARK: actions

    private func urls(_ ids: Set<SearchHit.ID>) -> [URL] {
        guard let root = search.drive?.mountPoint, !root.isEmpty else { return [] }
        return search.hits.filter { ids.contains($0.id) }
            .map { URL(fileURLWithPath: root).appendingPathComponent($0.path) }
    }

    private func reveal(_ ids: Set<SearchHit.ID>) {
        let found = urls(ids)
        if !found.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(found) }
    }

    private func open(_ ids: Set<SearchHit.ID>) {
        for url in urls(ids).prefix(10) { NSWorkspace.shared.open(url) }
    }

    private func copy(_ ids: Set<SearchHit.ID>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(urls(ids).map(\.path).joined(separator: "\n"), forType: .string)
    }
}
