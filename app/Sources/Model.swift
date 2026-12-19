// State shared by the menu bar panel and the settings window.
// Everything that touches a drive goes through the `ntfsrw` command.

import AppKit
import ServiceManagement
import UserNotifications

enum DriveState: String {
    case readWrite = "rw", readOnly = "ro", unmounted
    case locked     // a BitLocker drive that has not been unlocked yet
}

struct Drive: Identifiable, Equatable {
    let id: String              // diskNsM
    var name: String
    var bytes: Int64
    var state: DriveState
    var mountPoint: String
    var uuid: String
    var keepReadOnly: Bool
    var freeBytes: Int64?
    /// What kept the drive from becoming writable: "hibernated", "corrupt", … or empty.
    /// "bitlocker" marks a BitLocker-encrypted drive.
    var issue: String = ""

    /// A BitLocker-encrypted drive (macOS cannot read it until it is unlocked).
    var isBitLocker: Bool { issue == "bitlocker" }

    /// A sentence for the panel when the drive is read-only for a reason the user can act on.
    var issueText: String? {
        switch issue {
        case "hibernated": return L("Windows left this drive hibernated (Fast Startup), so it is read-only. Shut Windows down fully, or let First Aid discard the hibernated session.")
        case "corrupt": return L("The file system on this drive is damaged, so it is read-only. First Aid can try to repair it.")
        case "readonly": return L("A test write to this drive failed, so it was left read-only.")
        default: return nil
        }
    }

    var sizeText: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }

    var usedFraction: Double? {
        guard let free = freeBytes, bytes > 0 else { return nil }
        return min(1, max(0, 1 - Double(free) / Double(bytes)))
    }

    var capacityText: String {
        guard let free = freeBytes else { return sizeText }
        let freeText = ByteCountFormatter.string(fromByteCount: free, countStyle: .decimal)
        return L("\(freeText) free of \(sizeText)")
    }
}

struct HealthItem: Identifiable, Equatable {
    let id: String
    let level: String           // ok | warn | fail
    let title: String
    let detail: String
}

enum DriveAction: String {
    case mount, eject, readOnly = "ro"

    var progress: String {
        switch self {
        case .mount: return L("Making writable…")
        case .eject: return L("Ejecting…")
        case .readOnly: return L("Switching to read-only…")
        }
    }

    func failure(_ name: String) -> String {
        switch self {
        case .mount: return L("Couldn't make “\(name)” writable")
        case .eject: return L("Couldn't eject “\(name)”")
        case .readOnly: return L("Couldn't switch “\(name)” to read-only")
        }
    }
}

struct DriveError: Equatable {
    let title: String
    let detail: String
}

/// One line of a First Aid report.
struct Finding: Identifiable, Equatable {
    let level: String           // ok | warn | fail
    let key: String             // state | hibernated | unclean | corrupt | structure | dirty | smart | …
    let text: String
    var id: String { key }
}

/// The outcome of a tool (repair, rename, erase, speed test) on one drive.
struct ToolResult: Equatable {
    let ok: Bool
    let title: String
    let detail: String
}

/// An external volume that is not NTFS but could be erased as NTFS.
struct ErasableVolume: Identifiable, Equatable {
    let id: String              // diskNsM
    let name: String
    let fileSystem: String      // exfat | msdos | hfs | ntfs
    let bytes: Int64
    let model: String

    var kind: String {
        switch fileSystem {
        case "exfat": return "ExFAT"
        case "msdos": return "FAT"
        case "hfs": return "Mac OS Extended"
        default: return fileSystem.uppercased()
        }
    }
    var sizeText: String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal) }
}

/// What `ntfsrw info` and the I/O Registry say about a drive.
struct DriveDetails: Equatable {
    var values: [String: String] = [:]
    var link: DriveLink?

    subscript(key: String) -> String? { values[key].flatMap { $0.isEmpty ? nil : $0 } }

    var connection: String? {
        var parts: [String] = []
        if let link { parts.append(link.text) } else if let p = self["protocol"] { parts.append(p) }
        if link != nil, let p = self["protocol"], p == "PCI-Express" { parts.insert("Thunderbolt", at: 0) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    var health: String? {
        guard let smart = self["smart"], smart != "Not Supported" else { return nil }
        var parts = [smart == "Verified" ? L("Healthy") : smart == "Failing" ? L("Failing") : smart]
        if let t = self["temperature"] { parts.append("\(t) °C") }
        if let w = self["wear"] { parts.append(L("\(w)% worn")) }
        return parts.joined(separator: " · ")
    }

    var hot: Bool { (Int(self["temperature"] ?? "") ?? 0) >= 70 }
    var failing: Bool { self["smart"] == "Failing" }

    var fileSystem: String? {
        guard let v = self["ntfsversion"] else { return nil }
        var text = "NTFS \(v)"
        if let c = Int(self["cluster"] ?? "") { text += " · " + L("\(c / 1024) KB clusters") }
        return text
    }
}

enum Notifier {
    private final class Presenter: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
            done([.banner])
        }
    }
    private static let presenter = Presenter()

    static func post(_ title: String, _ body: String) {
        guard UserDefaults.standard.bool(forKey: PrefKey.notifications), Bundle.main.bundleIdentifier != nil else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = presenter
        center.requestAuthorization(options: [.alert]) { granted, _ in
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }
}

final class DriveStore: ObservableObject {
    static let cliPath = ProcessInfo.processInfo.environment["NTFSRW_CLI"] ?? "/usr/local/bin/ntfsrw"
    static let driverPath = "/usr/local/ntfs-rw/bin/ntfs-3g"

    @Published var installed = true
    @Published var loaded = false
    @Published var drives: [Drive] = []
    @Published var auto = false
    @Published var busy: [String: String] = [:]
    @Published var errors: [String: DriveError] = [:]
    @Published var banner: String?
    @Published var openAtLogin = SMAppService.mainApp.status == .enabled
    @Published var health: [HealthItem] = []
    @Published var selfTestRunning = false
    @Published var selfTestOutput = ""
    @Published var selfTestPassed: Bool?
    @Published var setup: SetupState = .current
    @Published var setupBusy: String?
    @Published var setupError: String?
    @Published var hasMacFUSE = true
    @Published var details: [String: DriveDetails] = [:]
    @Published var findings: [String: [Finding]] = [:]
    @Published var toolResults: [String: ToolResult] = [:]
    @Published var speed: [String: [SpeedRow]] = [:]
    @Published var erasable: [ErasableVolume] = []
    // The BitLocker unlock sheet. unlockTarget is the drive it is asking about
    // (nil = closed); the fields hold what the user types. This lives here, not
    // in a @State, because the app is built without Xcode (no SwiftUI macros).
    @Published var unlockTarget: Drive?
    @Published var unlockKey = ""
    @Published var unlockRecovery = ""
    @Published var unlockUseRecovery = false

    /// Preview stores never run the command line tool (used for snapshots).
    let isPreview: Bool
    private var bannerToken = 0

    init(preview: Bool = false) {
        isPreview = preview
        guard !preview else { return }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            nc.addObserver(self, selector: #selector(volumesChanged), name: name, object: nil)
        }
    }

    // MARK: command line

    @discardableResult
    static func run(_ args: [String], extraEnv: [String: String] = [:]) -> (code: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: cliPath)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["NTFSRW_FROM_APP"] = "1"
        env["NTFSRW_LANG"] = Language.current
        for (k, v) in extraEnv { env[k] = v }
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (127, L("Could not run \(cliPath): \(error.localizedDescription)")) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    /// Turns the tool's terminal output into plain sentences.
    static func clean(_ output: String) -> String {
        output.split(separator: "\n")
            .map { $0.replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
                     .trimmingCharacters(in: CharacterSet(charactersIn: "✗!✓ \t")) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private func background(_ work: @escaping () -> Void) {
        DispatchQueue.global(qos: .userInitiated).async(execute: work)
    }

    private func main(_ work: @escaping () -> Void) {
        // common modes, so the panel keeps updating while it is open
        CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(CFRunLoopGetMain())
    }

    // MARK: loading

    private static func loadDrives() -> [Drive] {
        var result: [Drive] = []
        for line in run(["status", "--tsv"]).output.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 7 else { continue }
            var d = Drive(id: f[0], name: f[1], bytes: Int64(f[2]) ?? 0,
                          state: DriveState(rawValue: f[3]) ?? .unmounted, mountPoint: f[4],
                          uuid: f[5], keepReadOnly: f[6] == "ro", freeBytes: nil,
                          issue: f.count > 7 ? f[7] : "")
            if !d.mountPoint.isEmpty,
               let v = try? URL(fileURLWithPath: d.mountPoint).resourceValues(forKeys: [.volumeAvailableCapacityKey]),
               let free = v.volumeAvailableCapacity {
                d.freeBytes = Int64(free)
            }
            result.append(d)
        }
        return result
    }

    func refresh() {
        guard !isPreview else { return }
        background {
            let fm = FileManager.default
            let hasCLI = fm.isExecutableFile(atPath: Self.cliPath)
            let ready = hasCLI && (fm.isExecutableFile(atPath: Self.driverPath)
                                   || ProcessInfo.processInfo.environment["NTFSRW_CLI"] != nil)
            let drives = hasCLI ? Self.loadDrives() : []
            let auto = hasCLI && Self.run(["auto", "status"]).output.contains("on")      // this line of the tool is never translated
            let setup = ProcessInfo.processInfo.environment["NTFSRW_CLI"] != nil ? SetupState.development : Installer.state
            let fuse = Installer.hasMacFUSE
            self.main {
                self.installed = ready
                self.setup = setup
                self.hasMacFUSE = fuse
                self.drives = drives
                self.auto = auto
                self.loaded = true
                self.openAtLogin = SMAppService.mainApp.status == .enabled
                for id in self.errors.keys where !drives.contains(where: { $0.id == id }) { self.errors[id] = nil }
                for id in self.findings.keys where !drives.contains(where: { $0.id == id }) {
                    self.findings[id] = nil; self.toolResults[id] = nil; self.speed[id] = nil; self.details[id] = nil
                }
            }
        }
    }

    // MARK: details and tools

    private static func table(_ output: String, columns: Int) -> [[String]] {
        output.split(separator: "\n").compactMap {
            let f = $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            return f.count >= columns ? f : nil
        }
    }

    func loadDetails(for drive: Drive) {
        guard !isPreview else { return }
        background {
            var d = DriveDetails()
            for f in Self.table(Self.run(["info", "--tsv", drive.id]).output, columns: 2) { d.values[f[0]] = f[1] }
            d.link = DeviceInfo.link(bsd: drive.id)
            self.main { self.details[drive.id] = d }
        }
    }

    func loadErasable() {
        guard !isPreview else { return }
        background {
            let list = Self.table(Self.run(["erasable"]).output, columns: 6)
                .filter { $0[2] != "ntfs" }
                .map { ErasableVolume(id: $0[0], name: $0[1].isEmpty ? L("Untitled") : $0[1], fileSystem: $0[2],
                                      bytes: Int64($0[3]) ?? 0, model: $0[5]) }
            self.main { self.erasable = list }
        }
    }

    /// First Aid, looking only: fills `findings`.
    func firstAid(_ drive: Drive, keepResult: Bool = false) {
        guard busy[drive.id] == nil, !isPreview else { return }
        busy[drive.id] = L("Checking the drive…")
        if !keepResult { toolResults[drive.id] = nil }
        background {
            let result = Self.run(["check", "--tsv", drive.id])
            let found = Self.table(result.output, columns: 3).map { Finding(level: $0[0], key: $0[1], text: $0[2]) }
            let drives = Self.loadDrives()
            self.main {
                self.busy[drive.id] = nil
                self.drives = drives
                self.findings[drive.id] = found
                if found.isEmpty {
                    self.toolResults[drive.id] = ToolResult(ok: false, title: L("First Aid couldn't look at “\(drive.name)”"),
                                                            detail: Self.clean(result.output))
                }
            }
        }
    }

    /// First Aid, fixing. Discarding a hibernated Windows session only happens when asked for.
    func repair(_ drive: Drive, discardHibernation: Bool) {
        guard busy[drive.id] == nil, !isPreview else { return }
        busy[drive.id] = discardHibernation ? L("Discarding the hibernated session…") : L("Repairing…")
        toolResults[drive.id] = nil
        background {
            let result = Self.run(["repair", drive.id] + (discardHibernation ? ["--discard-hibernation"] : []))
            let drives = Self.loadDrives()
            self.main {
                self.busy[drive.id] = nil
                self.drives = drives
                self.errors[drive.id] = nil
                self.toolResults[drive.id] = ToolResult(
                    ok: result.code == 0,
                    title: result.code == 0 ? L("First Aid finished") : L("First Aid couldn't repair “\(drive.name)”"),
                    detail: Self.clean(result.output))
                self.firstAid(drive, keepResult: true)
            }
        }
    }

    func rename(_ drive: Drive, to name: String) {
        guard busy[drive.id] == nil, !isPreview else { return }
        busy[drive.id] = L("Renaming…")
        toolResults[drive.id] = nil
        background {
            let result = Self.run(["rename", drive.id, name])
            let drives = Self.loadDrives()
            self.main {
                self.busy[drive.id] = nil
                self.drives = drives
                if result.code != 0 {
                    self.toolResults[drive.id] = ToolResult(ok: false, title: L("Couldn't rename “\(drive.name)”"),
                                                            detail: Self.clean(result.output))
                }
                if let d = drives.first(where: { $0.id == drive.id }) { self.loadDetails(for: d) }
            }
        }
    }

    /// Erases the volume `id` and makes it an empty NTFS drive. The caller has asked the user.
    func erase(id: String, oldName: String, newName: String) {
        guard busy[id] == nil, !isPreview else { return }
        busy[id] = L("Erasing…")
        toolResults[id] = nil
        findings[id] = nil
        speed[id] = nil
        background {
            let result = Self.run(["format", id, newName, "--yes"])
            let drives = Self.loadDrives()
            self.main {
                self.busy[id] = nil
                self.drives = drives
                self.toolResults[id] = ToolResult(
                    ok: result.code == 0,
                    title: result.code == 0 ? L("“\(newName)” is ready") : L("Couldn't erase “\(oldName)”"),
                    detail: result.code == 0 ? L("An empty NTFS drive.") : Self.clean(result.output))
                self.loadErasable()
                if let d = drives.first(where: { $0.id == id }) { self.loadDetails(for: d) }
            }
        }
    }

    func speedTest(_ drive: Drive) {
        guard busy[drive.id] == nil, drive.state == .readWrite, !isPreview else { return }
        busy[drive.id] = L("Testing speed…")
        speed[drive.id] = []
        toolResults[drive.id] = nil
        background {
            var failure: String?
            do {
                try SpeedTest.run(at: drive.mountPoint,
                                  progress: { text in self.main { self.busy[drive.id] = text } },
                                  report: { row in self.main { self.speed[drive.id, default: []].append(row) } })
            } catch let e as SpeedTestError { failure = e.message } catch { failure = error.localizedDescription }
            self.main {
                self.busy[drive.id] = nil
                if let failure {
                    self.speed[drive.id] = nil
                    self.toolResults[drive.id] = ToolResult(ok: false, title: L("The speed test didn't finish"), detail: failure)
                }
                self.loadDetails(for: drive)        // the temperature will have moved
            }
        }
    }

    /// A drive that vanished while it was writable was unplugged without ejecting: tidy up and say so.
    func checkUnplugged() {
        guard !isPreview else { return }
        background {
            let gone = Self.run(["stale"]).output.split(separator: "\n").map(String.init).filter { !$0.isEmpty }
            guard !gone.isEmpty else { return }
            self.main {
                for name in gone {
                    Notifier.post(L("“\(name)” was unplugged without ejecting"),
                                  L("Files that were still being written may be incomplete. Eject drives before unplugging them."))
                }
                self.refresh()
            }
        }
    }

    // MARK: setup

    /// Installs or updates the driver. Asks for the Mac password once.
    func install() {
        guard setupBusy == nil, !isPreview, let payload = Installer.payload else { return }
        setupError = nil
        guard Installer.hasMacFUSE else { hasMacFUSE = false; return }
        if !Installer.inApplications {
            if !Installer.relaunchFromApplications(arguments: ["--install"]) {
                setupError = L("Couldn't copy NTFS Drives to the Applications folder. Drag it there yourself, open it, and click Install again.")
            }
            return
        }
        let first = setup == .missing
        setupBusy = first ? L("Installing…") : L("Updating…")
        background {
            let agent = FileManager.default.fileExists(
                atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.ntfsrw.automount.plist")
            let r = Installer.asRoot(Installer.rootCommand("install", payload: payload),
                                     prompt: L("NTFS Drives needs your password to install its disk driver."))
            var problem: String?
            if r.ok {
                if first || agent { Self.run(["auto", "on"]) }      // on by default; refreshed on updates
            } else if !r.cancelled {
                problem = r.output.isEmpty ? L("The installation did not finish.") : r.output
            }
            self.main {
                self.setupBusy = nil
                self.setupError = problem
                self.refresh()
                self.refreshHealth()
            }
        }
    }

    /// Removes everything `install` put on the system. The app itself is left for the user to trash.
    func uninstall(done: @escaping (Bool) -> Void) {
        guard setupBusy == nil, !isPreview, let payload = Installer.payload else { return }
        setupBusy = L("Removing…")
        background {
            Self.run(["eject"])
            Self.run(["auto", "off"])
            let r = Installer.asRoot(Installer.rootCommand("uninstall", payload: payload),
                                     prompt: L("NTFS Drives needs your password to remove its disk driver."))
            if r.ok {
                let home = NSHomeDirectory()
                try? FileManager.default.removeItem(atPath: home + "/Library/Application Support/ntfs-rw")
                try? FileManager.default.removeItem(atPath: home + "/Library/Logs/ntfsrw.log")
                try? SMAppService.mainApp.unregister()
            }
            self.main {
                self.setupBusy = nil
                self.setupError = r.ok || r.cancelled ? nil : r.output
                self.refresh()
                done(r.ok)
            }
        }
    }

    @objc private func volumesChanged() {
        refresh()
        // automatic mode swaps the mount a few seconds after the drive appears
        for delay in [3.0, 8.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
    }

    func refreshHealth() {
        guard !isPreview else { return }
        background {
            let items: [HealthItem] = Self.run(["doctor", "--tsv"]).output.split(separator: "\n").compactMap {
                let f = $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
                return f.count >= 4 ? HealthItem(id: f[0], level: f[1], title: f[2], detail: f[3]) : nil
            }
            self.main { self.health = items }
        }
    }

    // MARK: actions

    func perform(_ action: DriveAction, on drive: Drive) {
        guard busy[drive.id] == nil, !isPreview else { return }
        busy[drive.id] = action.progress
        errors[drive.id] = nil
        background {
            let result = Self.run([action.rawValue, drive.id])
            let drives = Self.loadDrives()
            self.main {
                self.busy[drive.id] = nil
                self.drives = drives
                if result.code != 0 {
                    self.errors[drive.id] = DriveError(title: action.failure(drive.name),
                                                       detail: Self.clean(result.output))
                } else if action == .eject {
                    self.show(banner: L("“\(drive.name)” ejected — safe to unplug."))
                }
            }
        }
    }

    func ejectAll() { for d in drives where busy[d.id] == nil { perform(.eject, on: d) } }

    /// Open the unlock sheet for a BitLocker drive, with empty fields.
    func beginUnlock(_ drive: Drive) {
        unlockKey = ""; unlockRecovery = ""; unlockUseRecovery = false
        unlockTarget = drive
    }

    /// Confirm the unlock sheet: take the key the user typed and unlock.
    func confirmUnlock() {
        guard let drive = unlockTarget else { return }
        let key = unlockUseRecovery ? unlockRecovery : unlockKey
        unlockTarget = nil
        unlock(drive, key: key, recovery: unlockUseRecovery)
    }

    /// Unlock a BitLocker drive with the key the user typed, then mount it. The
    /// key is passed to the tool through the environment, never on the command
    /// line (where it could show up in a process listing). `recovery` chooses a
    /// 48-digit recovery key over a user password.
    func unlock(_ drive: Drive, key: String, recovery: Bool) {
        guard busy[drive.id] == nil, !isPreview else { return }
        busy[drive.id] = L("Unlocking…")
        errors[drive.id] = nil
        background {
            let result = Self.run(["unlock", drive.id],
                                   extraEnv: ["NTFSRW_BDE_KEY": key,
                                              "NTFSRW_BDE_KIND": recovery ? "recovery" : "password"])
            let drives = Self.loadDrives()
            self.main {
                self.busy[drive.id] = nil
                self.drives = drives
                if result.code != 0 {
                    self.errors[drive.id] = DriveError(title: L("Couldn't unlock “\(drive.name)”"),
                                                       detail: Self.clean(result.output))
                }
            }
        }
    }

    func show(banner text: String) {
        bannerToken += 1
        let token = bannerToken
        banner = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
            if self?.bannerToken == token { self?.banner = nil }
        }
    }

    func setAuto(_ on: Bool) {
        auto = on
        guard !isPreview else { return }
        background {
            Self.run(["auto", on ? "on" : "off"])
            self.refresh()
            self.refreshHealth()
        }
    }

    func setKeepReadOnly(_ keep: Bool, for drive: Drive) {
        if let i = drives.firstIndex(where: { $0.id == drive.id }) { drives[i].keepReadOnly = keep }
        guard !isPreview else { return }
        background {
            Self.run(["policy", drive.id, keep ? "ro" : "rw"])
            self.refresh()
        }
    }

    func setOpenAtLogin(_ on: Bool) {
        guard !isPreview else { openAtLogin = on; return }
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = L("Couldn't change the login setting")
            alert.informativeText = L("\(error.localizedDescription)\n\nYou can add NTFS Drives by hand in System Settings → General → Login Items & Extensions.")
            alert.runModal()
        }
        openAtLogin = SMAppService.mainApp.status == .enabled
    }

    func runSelfTest() {
        guard !selfTestRunning, !isPreview else { return }
        selfTestRunning = true
        selfTestPassed = nil
        selfTestOutput = ""
        background {
            let result = Self.run(["selftest"])
            self.main {
                self.selfTestRunning = false
                self.selfTestPassed = result.code == 0
                self.selfTestOutput = Self.clean(result.output)
            }
        }
    }

    /// Opens the drive in Finder using the user's default Finder view (list, columns…).
    func reveal(_ drive: Drive) {
        guard !drive.mountPoint.isEmpty, !isPreview else { return }
        background {
            if Self.run(["open", drive.id]).code != 0 {
                self.main { NSWorkspace.shared.open(URL(fileURLWithPath: drive.mountPoint, isDirectory: true)) }
            }
        }
    }
}

/// Artwork shared with the desktop icon.
enum Artwork {
    static let volume: NSImage = {
        if let url = Bundle.main.url(forResource: "Volume", withExtension: "icns"), let img = NSImage(contentsOf: url) {
            return img
        }
        if let path = ProcessInfo.processInfo.environment["NTFSRW_ICONS"],
           let img = NSImage(contentsOfFile: path + "/Volume.icns") {
            return img
        }
        return NSImage(systemSymbolName: "externaldrive.fill", accessibilityDescription: nil) ?? NSImage()
    }()
}
