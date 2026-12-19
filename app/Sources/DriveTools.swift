// The Drives tab of the Settings window: what each drive is, how healthy it
// is, and the tools for it (First Aid, Rename, Speed Test, Erase).

import SwiftUI

/// The questions asked before something that cannot be undone.
enum Ask {
    static func name(title: String, message: String, initial: String, button: String, destructive: Bool = false) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = destructive ? .critical : .informational
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initial
        field.placeholderString = L("Drive name")
        alert.accessoryView = field
        let ok = alert.addButton(withTitle: button)
        ok.hasDestructiveAction = destructive
        alert.addButton(withTitle: L("Cancel"))
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    static func confirm(title: String, message: String, button: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .critical
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: L("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Why a drive name cannot be used, or nil when it can.
    static func nameProblem(_ name: String) -> String? {
        if name.count > 32 { return L("A drive name can have at most 32 characters.") }
        if name.contains(where: { "/:,".contains($0) }) { return L("A drive name cannot contain / : or a comma.") }
        return nil
    }
}

extension DriveStore {
    func askRename(_ drive: Drive) {
        guard let name = Ask.name(title: L("Rename “\(drive.name)”"),
                                  message: L("The new name is written to the drive and read back to make sure it took."),
                                  initial: drive.name, button: L("Rename")), name != drive.name else { return }
        if let problem = Ask.nameProblem(name) {
            toolResults[drive.id] = ToolResult(ok: false, title: L("Couldn't rename “\(drive.name)”"), detail: problem)
            return
        }
        rename(drive, to: name)
    }

    func askErase(id: String, name: String, sizeText: String, kind: String) {
        guard let new = Ask.name(
            title: L("Erase “\(name)” as NTFS?"),
            message: L("Everything on “\(name)” (\(sizeText), \(kind)) will be deleted. This cannot be undone.\n\nName for the empty NTFS drive:"),
            initial: name, button: L("Erase"), destructive: true) else { return }
        if let problem = Ask.nameProblem(new) {
            toolResults[id] = ToolResult(ok: false, title: L("Couldn't erase “\(name)”"), detail: problem)
            return
        }
        erase(id: id, oldName: name, newName: new)
    }

    func askDiscardHibernation(_ drive: Drive) {
        guard Ask.confirm(
            title: L("Discard the hibernated Windows session on “\(drive.name)”?"),
            message: L("Windows was hibernated (or shut down with Fast Startup) with this drive attached. Discarding the session makes the drive writable, but anything Windows had open and unsaved is lost, and Windows will start fresh next time.\n\nThe safe alternative is to start Windows, shut it down fully (hold Shift while clicking Shut down), and reconnect the drive."),
            button: L("Discard Session")) else { return }
        repair(drive, discardHibernation: true)
    }
}

struct DrivesSettings: View {
    @ObservedObject var store: DriveStore

    var body: some View {
        Form {
            if store.setup == .outdated {
                // the tools below belong to the driver this app carries, not to the older one that is installed
                Section { UpdateBar(store: store) }
            }
            if store.drives.isEmpty {
                Section {
                    HStack {
                        Spacer()
                        Placeholder(symbol: "externaldrive.badge.plus", title: L("No NTFS drives connected"),
                                    message: L("Plug a drive in to see its details and tools."))
                        Spacer()
                    }
                }
            }
            ForEach(store.drives) { drive in
                DriveSection(drive: drive, store: store)
            }
            if !store.erasable.isEmpty {
                Section {
                    ForEach(store.erasable) { volume in
                        HStack(spacing: 12) {
                            Image(systemName: "externaldrive").font(.system(size: 22, weight: .light))
                                .foregroundStyle(.secondary).frame(width: 34)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(volume.name)
                                Text("\(volume.sizeText) · \(volume.kind)" + (volume.model.isEmpty ? "" : " · \(volume.model)"))
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let working = store.busy[volume.id] {
                                ProgressView().controlSize(.small)
                                Text(working).foregroundStyle(.secondary)
                            } else {
                                Button("Erase as NTFS…") {
                                    store.askErase(id: volume.id, name: volume.name, sizeText: volume.sizeText, kind: volume.kind)
                                }
                                .disabled(store.setup == .outdated)
                            }
                        }
                        if let result = store.toolResults[volume.id] {
                            ResultBox(result: result) { store.toolResults[volume.id] = nil }
                        }
                    }
                } header: {
                    Text("Other external drives")
                } footer: {
                    Text("Drives in another format can be erased and turned into NTFS drives, for use with Windows PCs.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            store.loadErasable()
            for d in store.drives { store.loadDetails(for: d) }
        }
        .onChange(of: store.drives.map(\.id)) {
            store.loadErasable()
            for d in store.drives where store.details[d.id] == nil { store.loadDetails(for: d) }
        }
    }
}

struct DriveSection: View {
    let drive: Drive
    @ObservedObject var store: DriveStore

    private var details: DriveDetails? { store.details[drive.id] }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Image(nsImage: Artwork.volume).resizable().interpolation(.high)
                    .frame(width: 40, height: 40)
                    .saturation(drive.state == .readWrite ? 1 : 0.15)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(drive.name).font(.headline)
                        Spacer()
                        StatusPill(state: drive.state)
                    }
                    Text(drive.capacityText).font(.subheadline).foregroundStyle(.secondary)
                    if let used = drive.usedFraction { CapacityBar(fraction: used) }
                }
            }
            .padding(.vertical, 2)

            if let model = details?["model"] { InfoRow(L("Drive"), model) }
            if let connection = details?.connection {
                InfoRow(L("Connection"), connection,
                        warning: details?.link?.slow == true
                            ? L("This port or cable limits the drive to USB 2.0 speed (about 40 MB/s). Try a USB 3 or USB-C port and cable.")
                            : nil)
            }
            if let health = details?.health {
                InfoRow(L("Health"), health,
                        warning: details?.failing == true ? L("The drive reports that it is failing. Copy your files off it now.")
                            : details?.hot == true ? L("The drive is hot and will slow down until it cools.") : nil)
            }
            if let fs = details?.fileSystem { InfoRow(L("Format"), fs) }
            InfoRow(L("Location"), drive.mountPoint.isEmpty ? drive.id : "\(drive.mountPoint) (\(drive.id))")

            Picker("When connected", selection: Binding(
                get: { drive.keepReadOnly },
                set: { store.setKeepReadOnly($0, for: drive) })) {
                Text("Make writable").tag(false)
                Text("Keep read-only").tag(true)
            }

            if let working = store.busy[drive.id] {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(working).foregroundStyle(.secondary)
                    Spacer()
                }
            } else {
                HStack(spacing: 8) {
                    Button("First Aid") { store.firstAid(drive) }
                        .help("Checks the drive without changing anything")
                    Button("Rename…") { store.askRename(drive) }
                    Button("Speed Test") { store.speedTest(drive) }
                        .disabled(drive.state != .readWrite)
                        .help(drive.state == .readWrite ? "Measures how fast the drive reads and writes" : "Make the drive writable first")
                    Spacer()
                    Button("Erase…") {
                        store.askErase(id: drive.id, name: drive.name, sizeText: drive.sizeText, kind: "NTFS")
                    }
                }
                .disabled(store.setup == .outdated)
            }

            if let issue = drive.issueText, store.findings[drive.id] == nil {
                Label(issue, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let result = store.toolResults[drive.id] {
                ResultBox(result: result) { store.toolResults[drive.id] = nil }
            }
            if let findings = store.findings[drive.id], !findings.isEmpty {
                FindingsView(drive: drive, findings: findings, store: store)
            }
            if let rows = store.speed[drive.id], !rows.isEmpty {
                SpeedView(rows: rows)
            }
        }
    }
}

struct InfoRow: View {
    let title: String
    let value: String
    var warning: String?

    init(_ title: String, _ value: String, warning: String? = nil) {
        self.title = title; self.value = value; self.warning = warning
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: 16)
                Text(value).foregroundStyle(.secondary).multilineTextAlignment(.trailing).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle.fill")
                    .symbolRenderingMode(.multicolor)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct FindingsView: View {
    let drive: Drive
    let findings: [Finding]
    @ObservedObject var store: DriveStore

    private var hibernated: Bool { findings.contains { $0.key == "hibernated" } }
    private var repairable: Bool {
        findings.contains { $0.level != "ok" && ["corrupt", "structure", "dirty", "unclean", "unreadable"].contains($0.key) }
    }
    private var healthy: Bool { !findings.contains { $0.level != "ok" } }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("First Aid").font(.headline)
                Spacer()
                Button { store.findings[drive.id] = nil } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss")
            }
            ForEach(findings) { f in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: f.level == "ok" ? "checkmark.circle.fill"
                          : f.level == "warn" ? "exclamationmark.triangle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(f.level == "ok" ? .green : f.level == "warn" ? .orange : .red)
                    Text(f.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                }
            }
            if healthy {
                Text("No problems found. Nothing was changed.").font(.subheadline).foregroundStyle(.secondary)
            } else if store.busy[drive.id] == nil {
                HStack {
                    if repairable && !hibernated {
                        Button("Repair") { store.repair(drive, discardHibernation: false) }
                            .help("Repairs what can be repaired on a Mac. Your files are not touched.")
                    }
                    if hibernated {
                        Button("Discard Hibernated Session…") { store.askDiscardHibernation(drive) }
                    }
                    Spacer()
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SpeedView: View {
    let rows: [SpeedRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Speed Test").font(.headline)
            ForEach(rows) { row in
                HStack {
                    Text(row.title).font(.subheadline)
                    Spacer()
                    Text(row.text).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }
}

struct ResultBox: View {
    let result: ToolResult
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: result.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(result.ok ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(result.title).font(.subheadline.weight(.semibold))
                if !result.detail.isEmpty {
                    Text(result.detail).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss")
        }
    }
}
