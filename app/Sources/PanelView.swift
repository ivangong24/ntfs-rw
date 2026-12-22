// The panel that drops down from the menu bar icon.

import SwiftUI

struct PanelView: View {
    @ObservedObject var store: DriveStore
    var openSettings: () -> Void = {}
    var openDrives: () -> Void = {}
    var openSearch: (Drive?) -> Void = { _ in }
    var close: () -> Void = {}

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .frame(width: 348)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("NTFS Drives").font(.system(size: 13, weight: .semibold))
            Spacer()
            if store.installed && store.setup != .outdated && store.drives.contains(where: { !$0.mountPoint.isEmpty }) {
                IconButton(symbol: "magnifyingglass", help: L("Search Files…")) { openSearch(nil) }
            }
            IconButton(symbol: "arrow.clockwise", help: L("Refresh")) { store.refresh() }
            IconButton(symbol: "gearshape", help: L("Settings…")) { openSettings() }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        VStack(spacing: 8) {
            if let banner = store.banner {
                Label(banner, systemImage: store.bannerIsWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(store.bannerIsWarning ? .orange : .green)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
            if !store.installed || store.setup == .missing {
                SetupView(store: store)
            } else if store.drives.isEmpty {
                Placeholder(symbol: "externaldrive.badge.plus",
                            title: store.loaded ? L("No NTFS drives connected") : L("Looking for drives…"),
                            message: store.loaded ? L("Plug one in and it will appear here.") : "")
            } else {
                ForEach(store.drives) { drive in
                    DriveCard(drive: drive, store: store, openDrives: openDrives, openSearch: openSearch, close: close)
                }
            }
            if store.update != nil && store.canUpdateItself {
                AppUpdateBar(store: store)      // the new app brings its driver along
            } else if store.installed && store.setup == .outdated {
                UpdateBar(store: store)
            }
        }
        .padding(10)
        .sheet(item: $store.unlockTarget) { drive in
            UnlockSheet(store: store, name: drive.name)
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            if store.installed {
                Toggle(isOn: Binding(get: { store.auto }, set: { store.setAuto($0) })) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Make drives writable automatically").font(.system(size: 12))
                        Text("A few seconds after you plug them in")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            HStack {
                if store.drives.count > 1 {
                    Button("Eject All") { store.ejectAll() }
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
            .buttonStyle(.link)
            .font(.system(size: 12))
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}

struct DriveCard: View {
    let drive: Drive
    @ObservedObject var store: DriveStore
    var openDrives: () -> Void = {}
    var openSearch: (Drive?) -> Void = { _ in }
    var close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(nsImage: Artwork.volume)
                    .resizable().interpolation(.high)
                    .frame(width: 44, height: 44)
                    .saturation(drive.state == .readWrite ? 1 : 0.15)
                    .opacity(drive.state == .unmounted ? 0.5 : 1)
                    .overlay(alignment: .bottomTrailing) {
                        if drive.isBitLocker {
                            Image(systemName: drive.state == .locked ? "lock.fill" : "lock.open.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(3)
                                .background(Circle().fill(drive.state == .locked ? Color.blue : Color.green))
                                .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(drive.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        StatusPill(state: drive.state)
                    }
                    Text(drive.capacityText).font(.system(size: 11)).foregroundStyle(.secondary)
                    if let used = drive.usedFraction { CapacityBar(fraction: used) }
                }
            }

            if let working = store.busy[drive.id] {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(working).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .frame(height: 22)
            } else {
                actions
            }

            if let error = store.errors[drive.id] {
                ErrorBox(error: error) { store.errors[drive.id] = nil }
            } else if let issue = drive.issueText, drive.state != .readWrite {
                IssueBox(text: issue) { openDrives(); store.firstAid(drive) }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.055)))
    }

    private var actions: some View {
        HStack(spacing: 6) {
            if drive.state == .readWrite {
                Button { store.reveal(drive); close() } label: { Label("Open in Finder", systemImage: "folder") }
                    .buttonStyle(.borderedProminent)
            } else if drive.state == .locked {
                Button { store.beginUnlock(drive) } label: { Label("Unlock…", systemImage: "lock.open") }
                    .buttonStyle(.borderedProminent)
            } else {
                Button { store.perform(.mount, on: drive) } label: { Label("Make Writable", systemImage: "pencil") }
                    .buttonStyle(.borderedProminent)
                if !drive.mountPoint.isEmpty {
                    Button { store.reveal(drive); close() } label: { Image(systemName: "folder") }
                        .help("Open in Finder")
                }
            }
            Spacer(minLength: 0)
            Menu {
                if drive.state == .readWrite {
                    Button("Switch to Read-Only") { store.perform(.readOnly, on: drive) }
                }
                if !drive.mountPoint.isEmpty {
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(drive.mountPoint, forType: .string)
                    }
                }
                Divider()
                if store.setup != .outdated {
                    if !drive.mountPoint.isEmpty {
                        Button("Search Files…") { openSearch(drive) }
                    }
                    Button("First Aid") { openDrives(); store.firstAid(drive) }
                    Button("Rename…") { close(); store.askRename(drive) }
                    if drive.state == .readWrite {
                        Button("Speed Test") { openDrives(); store.speedTest(drive) }
                    }
                }
                Button("Details and Tools…") { openDrives() }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More")
            Button { store.perform(.eject, on: drive) } label: { Label("Eject", systemImage: "eject.fill") }
        }
        .controlSize(.regular)
        .font(.system(size: 12))
    }
}

// Asks for a BitLocker password or 48-digit recovery key. The key never leaves
// this sheet except through DriveStore.unlock, which writes it to the tool's
// standard input.
struct UnlockSheet: View {
    @ObservedObject var store: DriveStore
    let name: String

    private var key: String { store.unlockUseRecovery ? store.unlockRecovery : store.unlockKey }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "lock.fill").font(.system(size: 22)).foregroundStyle(.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L("Unlock “\(name)”")).font(.system(size: 14, weight: .semibold))
                    Text(L("This drive is encrypted with BitLocker."))
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            if store.unlockUseRecovery {
                Text(L("Recovery key")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                TextField("123456-123456-123456-123456-123456-123456-123456-123456",
                          text: $store.unlockRecovery, axis: .vertical)
                    .textFieldStyle(.roundedBorder).font(.system(size: 12, design: .monospaced))
                    .lineLimit(2, reservesSpace: true)
            } else {
                Text(L("Password")).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                SecureField(L("BitLocker password"), text: $store.unlockKey)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { if !key.isEmpty { store.confirmUnlock() } }
            }
            Toggle(L("Use a recovery key instead"), isOn: $store.unlockUseRecovery.animation())
                .toggleStyle(.checkbox).font(.system(size: 11))
            HStack {
                Spacer()
                Button(L("Cancel")) { store.unlockTarget = nil }.keyboardShortcut(.cancelAction)
                Button(L("Unlock")) { store.confirmUnlock() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 360)
    }
}

struct StatusPill: View {
    let state: DriveState

    private var label: String {
        switch state {
        case .readWrite: return L("Read & Write")
        case .readOnly: return L("Read-Only")
        case .unmounted: return L("Not Mounted")
        case .locked: return L("Locked")
        }
    }

    private var tint: Color {
        switch state {
        case .readWrite: return .green
        case .readOnly: return .orange
        case .unmounted: return .secondary
        case .locked: return .blue
        }
    }

    private var symbol: String {
        switch state {
        case .readWrite: return "checkmark.circle.fill"
        case .readOnly: return "lock.fill"
        case .unmounted: return "circle.dashed"
        case .locked: return "lock.fill"
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
            Text(label).font(.system(size: 10.5, weight: .medium))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .background(Capsule().fill(tint.opacity(0.15)))
        .fixedSize()
    }
}

struct CapacityBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.12))
                Capsule().fill(fraction > 0.9 ? Color.orange : Color.accentColor)
                    .frame(width: max(4, geo.size.width * fraction))
            }
        }
        .frame(height: 4)
        .help("\(Int((fraction * 100).rounded()))% used")
    }
}

struct ErrorBox: View {
    let error: DriveError
    var dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(error.title).font(.system(size: 12, weight: .semibold))
                if !error.detail.isEmpty {
                    Text(error.detail).font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("Dismiss")
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

/// Shown on a drive that is read-only for a reason First Aid can explain or fix.
struct IssueBox: View {
    let text: String
    var firstAid: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 6) {
                Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("First Aid…", action: firstAid).controlSize(.small)
            }
            Spacer(minLength: 0)
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.orange.opacity(0.12)))
    }
}

/// First run: everything is installed from here, without Terminal.
struct SetupView: View {
    @ObservedObject var store: DriveStore

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: "externaldrive.badge.plus").font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            if !store.hasMacFUSE {
                Text("First, install macFUSE").font(.system(size: 13, weight: .semibold))
                Text("macFUSE is the free system component that lets apps add file systems to macOS. Install it, allow it when macOS asks, then come back here.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack {
                    Button("Get macFUSE") { NSWorkspace.shared.open(Installer.macFUSEPage) }.buttonStyle(.borderedProminent)
                    Button("Check Again") { store.refresh() }
                }
            } else if Installer.payload == nil && !store.isPreview {
                Text("Setup isn't finished").font(.system(size: 13, weight: .semibold))
                Text("Open Terminal and run install.sh in the folder with the source of NTFS Drives.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            } else {
                Text("Set up NTFS Drives").font(.system(size: 13, weight: .semibold))
                Text("This installs the disk driver that lets your Mac write to NTFS drives. You'll be asked for your Mac password once.")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let working = store.setupBusy {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text(working).font(.system(size: 12)).foregroundStyle(.secondary) }
                } else {
                    Button("Install") { store.install() }.buttonStyle(.borderedProminent)
                }
            }
            if let problem = store.setupError {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18).padding(.horizontal, 8)
    }
}

/// The app carries a newer driver than the one that is installed.
struct UpdateBar: View {
    @ObservedObject var store: DriveStore

    var body: some View {
        OfferBar(title: L("A driver update is ready"), working: store.setupBusy, problem: store.setupError,
                 button: L("Update")) { store.install() }
    }
}

/// A newer version of the app has been published.
struct AppUpdateBar: View {
    @ObservedObject var store: DriveStore

    var body: some View {
        OfferBar(title: L("NTFS Drives \(store.update?.version ?? "") is available"), working: store.updateProgress,
                 problem: store.updateProblem, button: store.updateProblem == nil ? L("Update") : L("Retry")) { store.installUpdate() }
    }
}

/// A line in the panel that offers one thing to do, and shows how that is going.
struct OfferBar: View {
    let title: String
    let working: String?
    let problem: String?
    let button: String
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.accentColor)
                Text(title).font(.system(size: 12, weight: .medium))
                Spacer()
                if let working {
                    ProgressView().controlSize(.small)
                    Text(working).font(.system(size: 11)).foregroundStyle(.secondary)
                } else {
                    Button(button, action: action).controlSize(.small)
                }
            }
            if let problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.10)))
    }
}

struct Placeholder: View {
    let symbol: String
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 30, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.system(size: 13, weight: .semibold))
            if !message.isEmpty {
                Text(message).font(.system(size: 11.5)).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).textSelection(.enabled)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 22)
    }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13)).frame(width: 26, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
        .help(help)
    }
}
