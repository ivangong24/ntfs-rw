// NTFS Drives — menu bar front end for the ntfsrw command.

import AppKit
import Combine
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate {
    let store = DriveStore()
    var statusItem: NSStatusItem!
    let popover = NSPopover()
    var settingsWindow: NSWindow?
    var searchWindow: NSWindow?
    let fileSearch = FileSearch()
    var tidier: FinderTidier?
    var interceptor: MountInterceptor?
    var ejectGuard: EjectGuard?
    var subscriptions = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ note: Notification) {
        UserDefaults.standard.register(defaults: PrefKey.defaults)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover)
            button.toolTip = L("NTFS Drives")
        }
        updateIcon()

        let panel = PanelView(store: store,
                              openSettings: { [weak self] in self?.showSettings() },
                              openDrives: { [weak self] in self?.showSettings(tab: 1) },
                              openSearch: { [weak self] drive in self?.showSearch(drive) },
                              close: { [weak self] in self?.popover.performClose(nil) })
        let host = NSHostingController(rootView: panel)
        host.sizingOptions = [.preferredContentSize]
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self

        store.$drives.receive(on: RunLoop.main).sink { [weak self] _ in self?.updateIcon() }.store(in: &subscriptions)
        store.refresh()
        tidier = FinderTidier(store: store)
        tidier?.start()
        interceptor = MountInterceptor(store: store)
        interceptor?.start()
        ejectGuard = EjectGuard(onChange: { [weak self] in self?.store.refresh() })
        ejectGuard?.start()
        store.startUpdateChecks()

        if CommandLine.arguments.contains("--settings") { showSettings() }
        if CommandLine.arguments.contains("--install") {
            // started again from the Applications folder to carry on with the installation
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.togglePopover()
                self.store.install()
            }
        }
        if CommandLine.arguments.contains("--updated") {
            // started by the copy this one replaced (Updater.swift): the driver it carries is next
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                self.togglePopover()
                if Installer.state == .outdated { self.store.install() }
                else { self.store.show(banner: L("NTFS Drives was updated to version \(Update.ownVersion).")) }
            }
        }
        if CommandLine.arguments.contains("--self-check") { selfCheck() }
        if CommandLine.arguments.contains("--self-check-quit") {
            // Development aid: quit the way the Quit command does, a moment after opening
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { NSApp.terminate(nil) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--self-check-search"), CommandLine.arguments.count > i + 2 {
            selfCheckSearch(CommandLine.arguments[i + 1], Array(CommandLine.arguments[(i + 2)...]))
        }
        if let i = CommandLine.arguments.firstIndex(of: "--self-check-tools"), CommandLine.arguments.count > i + 1 {
            selfCheckTools(CommandLine.arguments[i + 1])
        }
    }

    /// Asked to quit. When that is macOS logging out, restarting or shutting down, the apps and
    /// Finder have quit already and the volumes are unmounted next: end our mounts first, the
    /// quick way (EjectGuard.swift). It takes a second or so, and macOS waits for it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard EjectGuard.haveMounts, EjectGuard.quitEndsSession() else { return .terminateNow }
        DispatchQueue.global(qos: .userInitiated).async {
            EjectGuard.endAll()
            // not by way of the main queue: it stands still if the quit was asked for from a block on it
            RunLoop.main.perform(inModes: [.common]) { sender.reply(toApplicationShouldTerminate: true) }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        EjectGuard.leaveBehind()
    }

    func updateIcon() {
        guard let button = statusItem.button else { return }
        let writable = store.drives.contains { $0.state == .readWrite }
        let image = NSImage(systemSymbolName: writable ? "externaldrive.fill" : "externaldrive",
                            accessibilityDescription: L("NTFS Drives"))
        image?.isTemplate = true
        button.image = image
        button.title = image == nil ? "NTFS" : ""
    }

    @objc func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            store.refresh()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    /// Development aid: open the panel and the settings window, report their state, quit.
    func selfCheck() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
            self.togglePopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                let size = self.popover.contentViewController?.view.fittingSize ?? .zero
                print("panel shown=\(self.popover.isShown) size=\(Int(size.width))x\(Int(size.height))",
                      "drives=\(self.store.drives.map { "\($0.name):\($0.state.rawValue)" })",
                      "installed=\(self.store.installed) auto=\(self.store.auto) setup=\(self.store.setup)",
                      "macfuse=\(self.store.hasMacFUSE) payload=\(Installer.payload != nil) inApplications=\(Installer.inApplications)")
                self.showSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let w = self.settingsWindow
                    let tabs = (w?.contentViewController as? NSTabViewController)?.tabViewItems.map(\.label) ?? []
                    print("settings visible=\(w?.isVisible ?? false) title=\(w?.title ?? "-")",
                          "size=\(Int(w?.frame.width ?? 0))x\(Int(w?.frame.height ?? 0)) tabs=\(tabs)",
                          "health=\(self.store.health.map { "\($0.id):\($0.level)" })")
                    exit(0)
                }
            }
        }
    }

    /// Development aid: run the drive tools on one drive the way the buttons do, and print what the window would show.
    /// `--self-check-tools <disk> [--rename <name>] [--erase <name>] [--repair] [--speed]`
    func selfCheckTools(_ id: String) {
        let args = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return nil }
            return args[i + 1]
        }
        func drive() -> Drive? { store.drives.first { $0.id == id } }
        func report(_ step: String) {
            let d = drive()
            print("[\(step)] drive=\(d.map { "\($0.name):\($0.state.rawValue):\($0.issue)" } ?? "gone")")
            if let r = store.toolResults[id] { print("   result ok=\(r.ok) \(r.title) | \(r.detail.replacingOccurrences(of: "\n", with: " / "))") }
            for f in store.findings[id] ?? [] { print("   finding \(f.level) \(f.key): \(f.text)") }
            for r in store.speed[id] ?? [] { print("   speed \(r.title): \(r.text)") }
        }
        var steps: [() -> Void] = []
        func run(_ index: Int) { if index < steps.count { steps[index]() } else { exit(0) } }
        func step(_ name: String, _ action: @escaping (Drive) -> Void) {
            let index = steps.count
            steps.append {
                guard let d = drive() else { print("[\(name)] drive \(id) not found"); exit(1) }
                action(d)
                self.wait(name, then: { report(name); run(index + 1) }, id: id)
            }
        }
        step("details") { d in
            self.store.loadDetails(for: d)
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                let x = self.store.details[id]
                print("   details connection=\(x?.connection ?? "-") health=\(x?.health ?? "-") format=\(x?.fileSystem ?? "-") model=\(x?["model"] ?? "-")")
            }
        }
        step("first aid") { self.store.firstAid($0) }
        if args.contains("--repair") { step("repair") { self.store.repair($0, discardHibernation: args.contains("--discard")) } }
        if let name = value("--rename") { step("rename") { self.store.rename($0, to: name) } }
        if args.contains("--speed") { step("speed test") { self.store.speedTest($0) } }
        if let name = value("--erase") { step("erase") { self.store.erase(id: $0.id, oldName: $0.name, newName: name) } }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { run(0) }
    }

    private func wait(_ what: String, then next: @escaping () -> Void, id: String) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if self.store.busy[id] != nil { self.wait(what, then: next, id: id) } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {       // let follow-up work (re-check, details) start and finish
                    if self.store.busy[id] != nil { self.wait(what, then: next, id: id) } else { next() }
                }
            }
        }
    }

    /// Development aid: index one drive the way the Search window does, run the queries, print what it would show.
    /// `--self-check-search <disk> <query>…`
    func selfCheckSearch(_ id: String, _ queries: [String]) {
        var remaining = queries
        var started = false
        func next() {
            guard !remaining.isEmpty else { fileSearch.stop(); exit(0) }
            fileSearch.query = remaining.removeFirst()
            fileSearch.queryChanged()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                print("query “\(self.fileSearch.query)”: found \(self.fileSearch.total), shown \(self.fileSearch.hits.count)")
                for hit in self.fileSearch.hits.prefix(4) {
                    print("   \(hit.isFolder ? "folder" : "file  ") \(hit.path)  [\(hit.sizeText), \(hit.modifiedText)]")
                }
                next()
            }
        }
        fileSearch.$phase.receive(on: RunLoop.main).sink { phase in
            switch phase {
            case .ready(let items, let seconds, let walked):
                guard !started else { return }
                started = true
                print("ready: \(items) items in \(String(format: "%.2f", seconds)) s\(walked ? " (walked)" : "")")
                next()
            case .failed(let text): print("failed: \(text)"); exit(1)
            default: break
            }
        }.store(in: &subscriptions)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            guard let d = self.store.drives.first(where: { $0.id == id }) else { print("drive \(id) not found"); exit(1) }
            self.fileSearch.start(d)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("timed out"); exit(1) }
    }

    func showSearch(_ drive: Drive? = nil) {
        popover.performClose(nil)
        if searchWindow == nil {
            let host = NSHostingController(rootView: SearchView(store: store, search: fileSearch))
            let window = NSWindow(contentViewController: host)
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            window.title = L("Search NTFS Drives")
            window.setContentSize(NSSize(width: 780, height: 500))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            searchWindow = window
        }
        let wanted = drive ?? fileSearch.drive ?? store.drives.first { !$0.mountPoint.isEmpty }
        if let wanted, wanted.id != fileSearch.drive?.id || fileSearch.phase == .idle { fileSearch.start(wanted) }
        NSApp.activate(ignoringOtherApps: true)
        searchWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ note: Notification) {
        // the index of a big drive is tens of megabytes; let it go with the window
        if (note.object as? NSWindow) === searchWindow { fileSearch.stop() }
    }

    func showSettings(tab: Int? = nil) {
        popover.performClose(nil)
        defer {
            if let tab, let tabs = settingsWindow?.contentViewController as? NSTabViewController,
               tab < tabs.tabViewItems.count { tabs.selectedTabViewItemIndex = tab }
        }
        if settingsWindow == nil {
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            func add<V: View>(_ title: String, _ symbol: String, _ view: V) {
                let host = NSHostingController(rootView: view)
                host.sizingOptions = [.preferredContentSize]
                host.title = title
                let item = NSTabViewItem(viewController: host)
                item.label = title
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                tabs.addTabViewItem(item)
            }
            add(L("General"), "gearshape", GeneralSettings(store: store))
            add(L("Drives"), "externaldrive", DrivesSettings(store: store))
            add(L("Status"), "checkmark.seal", StatusSettings(store: store))

            let window = NSWindow(contentViewController: tabs)
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.toolbarStyle = .preference
            window.title = L("NTFS Drives Settings")
            window.isReleasedWhenClosed = false
            window.center()
            settingsWindow = window
        }
        store.refresh()
        store.refreshHealth()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }
}

// MARK: - Snapshots (development aid: renders the UI to PNG files without showing it)

enum Snapshot {
    static func sampleStore(_ configure: (DriveStore) -> Void) -> DriveStore {
        let s = DriveStore(preview: true)
        s.loaded = true
        s.auto = true
        s.drives = [
            Drive(id: "disk5s2", name: "mydata", bytes: 1_000_186_310_656, state: .readWrite,
                  mountPoint: "/Volumes/mydata", uuid: "A", keepReadOnly: false, freeBytes: 613_898_948_608),
            Drive(id: "disk6s1", name: "Windows Backup", bytes: 2_000_398_934_016, state: .readOnly,
                  mountPoint: "/Volumes/Windows Backup", uuid: "B", keepReadOnly: true, freeBytes: 120_398_934_016),
        ]
        s.updateChecked = Date(timeIntervalSince1970: 1_797_950_000)
        s.canUpdateItself = true
        s.health = [
            HealthItem(id: "macfuse", level: "ok", title: "macFUSE", detail: "Version 5.5.0"),
            HealthItem(id: "driver", level: "ok", title: "NTFS driver", detail: "ntfs-3g 2026.9.28"),
            HealthItem(id: "helper", level: "ok", title: "Disk access helper", detail: "Installed, no password prompts"),
            HealthItem(id: "icon", level: "ok", title: "Drive icon", detail: "Installed"),
            HealthItem(id: "auto", level: "warn", title: "Automatic mode", detail: "Off"),
        ]
        s.details["disk5s2"] = DriveDetails(values: [
            "model": "Samsung SSD 980 PRO 1TB", "protocol": "PCI-Express", "smart": "Verified", "temperature": "41",
            "wear": "0", "ntfsversion": "3.1", "cluster": "4096"], link: DriveLink(text: "PCIe ×4, 8 GT/s", slow: false))
        s.details["disk6s1"] = DriveDetails(values: [
            "model": "WD Elements 25A2", "protocol": "USB", "smart": "Not Supported", "ntfsversion": "3.1", "cluster": "4096"],
            link: DriveLink(text: "USB 2.0 (480 Mb/s)", slow: true))
        configure(s)
        return s
    }

    static func render<V: View>(_ view: V, to url: URL, dark: Bool) {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 10, height: 10),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = appearance
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        window.setContentSize(size)
        host.frame = NSRect(origin: .zero, size: size)
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        window.orderOut(nil)
    }

    static func run(into dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        UserDefaults.standard.register(defaults: PrefKey.defaults)
        for dark in [false, true] {
            let suffix = dark ? "-dark" : ""
            func out(_ name: String) -> URL { dir.appendingPathComponent("\(name)\(suffix).png") }

            render(PanelView(store: sampleStore { _ in }), to: out("panel"), dark: dark)
            render(PanelView(store: sampleStore {
                $0.drives.append(Drive(id: "disk7s2", name: "BitLocker drive", bytes: 500_107_862_016,
                                       state: .locked, mountPoint: "", uuid: "C", keepReadOnly: false,
                                       freeBytes: nil, issue: "bitlocker"))
            }), to: out("panel-bitlocker"), dark: dark)
            render(UnlockSheet(store: sampleStore { $0.unlockTarget = $0.drives[0] }, name: "BitLocker drive"),
                   to: out("unlock-sheet"), dark: dark)
            render(PanelView(store: sampleStore {
                $0.busy["disk5s2"] = DriveAction.eject.progress
                $0.errors["disk6s1"] = DriveError(
                    title: "Couldn't make “Windows Backup” writable",
                    detail: "Windows left this drive hibernated (Fast Startup). In Windows, do a full Shut down, then plug the drive back in.")
            }), to: out("panel-busy-error"), dark: dark)
            render(PanelView(store: sampleStore { $0.drives = []; $0.banner = "“mydata” ejected — safe to unplug." }),
                   to: out("panel-empty"), dark: dark)
            render(PanelView(store: sampleStore {
                $0.banner = L("macOS is not answering questions about disks right now. If this goes on, restart your Mac.")
                $0.bannerIsWarning = true
            }), to: out("panel-stalled"), dark: dark)
            render(PanelView(store: sampleStore { $0.installed = false; $0.setup = .missing; $0.drives = [] }), to: out("panel-setup"), dark: dark)
            render(GeneralSettings(store: sampleStore { _ in }), to: out("settings-general"), dark: dark)
            render(DrivesSettings(store: sampleStore { _ in }), to: out("settings-drives"), dark: dark)
            render(DrivesSettings(store: sampleStore {
                $0.drives[1].issue = "hibernated"
                $0.findings["disk6s1"] = [
                    Finding(level: "fail", key: "hibernated", text: "Windows is hibernated on this drive (Fast Startup). Until Windows is shut down fully, it can only be opened read-only."),
                    Finding(level: "ok", key: "structure", text: "The master file table, its backup copy and the boot sector agree.")]
                $0.speed["disk5s2"] = [SpeedRow(key: "seqwrite", value: 1597), SpeedRow(key: "seqread", value: 2146),
                                       SpeedRow(key: "randread", value: 3731), SpeedRow(key: "randwrite", value: 1800),
                                       SpeedRow(key: "create", value: 805), SpeedRow(key: "delete", value: 328)]
                $0.erasable = [ErasableVolume(id: "disk7s1", name: "SANDISK", fileSystem: "exfat", bytes: 128_000_000_000, model: "SanDisk Ultra")]
            }), to: out("settings-drives-tools"), dark: dark)
            render(PanelView(store: sampleStore { $0.drives[1].issue = "hibernated"; $0.setup = .outdated }),
                   to: out("panel-issue-update"), dark: dark)
            render(PanelView(store: sampleStore { $0.installed = false; $0.setup = .missing; $0.drives = []; $0.hasMacFUSE = false }),
                   to: out("panel-setup-macfuse"), dark: dark)
            let newer = Release(version: "0.9.0", archive: URL(fileURLWithPath: "/"), signature: URL(fileURLWithPath: "/"),
                                page: URL(string: "https://github.com"))
            render(PanelView(store: sampleStore { $0.update = newer }), to: out("panel-app-update"), dark: dark)
            render(StatusSettings(store: sampleStore { $0.update = newer }), to: out("settings-status-update"), dark: dark)
            render(StatusSettings(store: sampleStore { $0.update = newer; $0.updateProgress = L("Downloading \(43)%…") }),
                   to: out("settings-status-updating"), dark: dark)
            render(StatusSettings(store: sampleStore { $0.update = newer; $0.canUpdateItself = false }),
                   to: out("settings-status-update-adhoc"), dark: dark)
            render(StatusSettings(store: sampleStore { $0.updateProblem = L("Couldn't check for updates. Try again later.") }),
                   to: out("settings-status-update-problem"), dark: dark)
            let sampleSearch = FileSearch()
            sampleSearch.sample(drive: sampleStore { _ in }.drives[0])
            render(SearchView(store: sampleStore { _ in }, search: sampleSearch).frame(width: 780, height: 420),
                   to: out("search"), dark: dark)
            render(StatusSettings(store: sampleStore {
                $0.selfTestPassed = true
                $0.selfTestOutput = "Creating a 256 MB NTFS test image…\nMounted at /Volumes/ntfsrw-selftest\nAll 7 files read back identical after a remount.\nSelf-test passed."
            }), to: out("settings-status"), dark: dark)
        }
        print("Snapshots written to \(dir.path)")
    }
}

// MARK: - Entry point

// The guard: started by the tool with every mount, for as long as a drive is mounted by us.
// Before anything of the app is set up: it is not to count as one for macOS.
if CommandLine.arguments.contains("--guard") { EjectGuard.runInBackground() }
if CommandLine.arguments.contains("--guard-look") { EjectGuard.printLook() }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)

// Headless: started by the launch agent whenever a volume is mounted. Running the
// tool from here (rather than as a bare script) lets macOS attribute the disk
// access to NTFS Drives, which is what the privacy system requires.
if CommandLine.arguments.contains("--automount") {
    exit(DriveStore.run(["automount"]).code)
}

// Development aid: `--self-check-run <seconds> <ntfsrw arguments>…` runs the tool the way the
// app does, with that time limit, and prints what the app would get (standard input: one line).
if let i = CommandLine.arguments.firstIndex(of: "--self-check-run"), CommandLine.arguments.count > i + 2 {
    let started = Date()
    let r = DriveStore.run(Array(CommandLine.arguments[(i + 2)...]), input: readLine().map { $0 + "\n" },
                           timeout: TimeInterval(CommandLine.arguments[i + 1]) ?? 5)
    print("code=\(r.code) seconds=\(String(format: "%.1f", Date().timeIntervalSince(started))) output=\(r.output)")
    exit(0)
}

// Development aid: `--self-check-update …` looks for a newer version the way the app does (Updater.swift).
if let i = CommandLine.arguments.firstIndex(of: "--self-check-update") {
    exit(Update.selfCheck(Array(CommandLine.arguments[(i + 1)...])))
}

// `ntfsrw speedtest` uses this.
if let i = CommandLine.arguments.firstIndex(of: "--speedtest"), CommandLine.arguments.count > i + 1 {
    exit(SpeedTest.commandLine(CommandLine.arguments[i + 1]))
}

if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
    Snapshot.run(into: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    exit(0)
}

let delegate = AppDelegate()
app.delegate = delegate
app.run()
