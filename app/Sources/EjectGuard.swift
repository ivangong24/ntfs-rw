// Ejecting one of our drives in Finder used to leave Finder not responding, for
// minutes or hours. macFUSE's process for the mount is asked to synchronise
// the volume before it is unmounted, twice over, and takes a time for it that
// grows with the square of the number of files it has seen there ("ending a
// mount" in the ntfsrw tool has the whole story). The tool's own Eject avoids
// the wait by stopping that process instead of unmounting; this does the same
// for the unmounts that somebody else starts, at the moments at which it can:
//
//  - An eject in Finder. Finder first synchronises the volume itself. Nobody
//    is told, but it shows: macFUSE's process is busy on several processors
//    while our driver has next to nothing to do. When that has lasted a few
//    seconds the tool is asked to look at what Finder is doing, and ends the
//    mount if it is ejecting. Then Finder asks macOS to unmount, and macOS asks
//    us first. The mount is ended while it waits for the answer, so the unmount
//    finds nothing left.
//  - Logging out, restarting, shutting down. macOS quits the apps, Finder
//    last, and some seconds later unmounts the volumes of whoever logs out
//    (a shutdown waited 25 seconds there for a drive that had hardly been
//    used). In between, all our mounts are ended.
//
// The process must not be stopped once an unmount is under way (it would never
// return), which is why this is done before, and not after.
//
// Somebody has to be running for it. The menu bar app is, while it is open;
// and the tool starts this program once more with every mount, without an icon
// ("--guard", at the end of this file), to stay for as long as a drive is
// mounted by us. Only one of the two is on watch at a time: whoever holds the
// lock on a file in the state folder, which macOS lets go when a process ends.

import AppKit
import DiskArbitration

final class EjectGuard {
    static let state = ProcessInfo.processInfo.environment["NTFSRW_STATE"]
        ?? FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/ntfs-rw"
    private static let modules = state + "/modules"
    private static let interval = 3.0
    private static let finder = "com.apple.finder"
    /// Tests: a process that stands in for Finder and for "every app has quit".
    private static let standIn = ProcessInfo.processInfo.environment["NTFSRW_GUARD_WATCH_PID"].flatMap { pid_t($0) }

    private let background: Bool
    private let onChange: () -> Void
    private let session: DASession
    private let daQueue = DispatchQueue(label: "com.ntfsrw.eject-guard")
    private let watchQueue = DispatchQueue(label: "com.ntfsrw.eject-guard.watch")
    private let lockQueue = DispatchQueue(label: "com.ntfsrw.eject-guard.lock")
    private var lockFd: Int32 = -1                                       // open and locked while we are on watch; lockQueue only
    private var timer: DispatchSourceTimer?
    private var last = [pid_t: (module: Double, driver: Double)]()      // processor seconds at the last look; watchQueue only
    private var busy = [pid_t: Int]()                                   // looks in a row that found the process busy
    private var finderWatch: DispatchSourceProcess?                     // watchQueue only, as the three below
    private var finderPid: pid_t = 0
    private var idleLooks = 0
    private let started = Date()

    /// `background`: the guard without an icon, which leaves when no drive is mounted by us any more.
    init?(background: Bool = false, onChange: @escaping () -> Void = {}) {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return nil }
        self.background = background
        self.onChange = onChange
        session = s
    }

    func start() {
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, context in
            guard let context else { return nil }
            return Unmanaged<EjectGuard>.fromOpaque(context).takeUnretainedValue().decide(disk)
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, daQueue)

        let t = DispatchSource.makeTimerSource(queue: watchQueue)
        t.schedule(deadline: .now() + (background ? 0.2 : Self.interval), repeating: Self.interval, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.look() }
        t.resume()
        timer = t
    }

    /// Are we the one on watch? Tries to become it if nobody is.
    func onWatch() -> Bool {
        lockQueue.sync {
            if lockFd >= 0 { return true }
            let fd = open(Self.state + "/guard.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
            guard fd >= 0 else { return true }          // no state folder: nothing is mounted, nothing to settle
            if flock(fd, LOCK_EX | LOCK_NB) == 0 { lockFd = fd; return true }
            close(fd)
            return false
        }
    }

    private static var quickEject: Bool { UserDefaults.standard.bool(forKey: PrefKey.quickEject) }

    /// The drivers that have a mount of ours, by the files the tool keeps for them.
    private static func drivers() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: modules)) ?? []).filter { name in
            pid_t(name).map { kill($0, 0) == 0 } ?? false
        }
    }

    /// macOS is about to unmount a volume and waits (ten seconds at most) for this answer.
    private func decide(_ disk: DADisk) -> Unmanaged<DADissenter>? {
        guard Self.quickEject,
              let d = DADiskCopyDescription(disk) as? [String: Any],
              (d[kDADiskDescriptionVolumeKindKey as String] as? String)?.hasPrefix("macfuse") == true,
              let path = (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path,
              FileManager.default.isExecutableFile(atPath: DriveStore.cliPath),
              onWatch()
        else { return nil }
        let result = DriveStore.run(["release", path], timeout: 8)
        DispatchQueue.main.async { self.onChange() }
        // 1: programs have files open on it. No answer in time: the tool may be in the middle
        // of ending the mount, and the unmount must not begin now.
        guard result.code == 1 || result.code == DriveStore.timedOut else { return nil }
        let who = result.code == 1 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(truncatingIfNeeded: kDAReturnBusy),
                                                        (who.isEmpty ? "NTFS Drives" : who) as CFString))
    }

    /// Every few seconds: is macFUSE's process for one of our mounts busy while its driver is not?
    private func look() {
        let names = Self.quickEject ? Self.drivers() : []
        if background {
            // nothing of ours is mounted any more (allow a mount that is just being made its moment)
            idleLooks = names.isEmpty ? idleLooks + 1 : 0
            if idleLooks >= 2 && Date().timeIntervalSince(started) > 20 { exit(0) }
        }
        guard !names.isEmpty, onWatch() else { last = [:]; busy = [:]; return }
        watchFinder()
        var seen = Set<pid_t>()
        for name in names {
            // the file is named after the driver and begins with the number of macFUSE's process
            guard let driver = pid_t(name),
                  let text = try? String(contentsOfFile: Self.modules + "/" + name, encoding: .utf8),
                  let module = text.split(separator: " ").first.flatMap({ pid_t($0) }),
                  let m = Self.processorSeconds(module), let d = Self.processorSeconds(driver)
            else { continue }
            seen.insert(driver)
            let before = last[driver]
            last[driver] = (m, d)
            guard let before else { continue }
            // a whole processor or more for the one, a twentieth of one at most for the other
            let storm = m - before.module >= Self.interval && d - before.driver <= Self.interval / 20
            busy[driver] = storm ? (busy[driver] ?? 0) + 1 : 0
            guard (busy[driver] ?? 0) >= 2 else { continue }
            busy[driver] = 0
            if DriveStore.run(["flushing", String(driver)], timeout: 40).code == 0 {
                DispatchQueue.main.async { self.onChange() }
            }
        }
        last = last.filter { seen.contains($0.key) }
        busy = busy.filter { seen.contains($0.key) }
    }

    // MARK: logging out, restarting, shutting down

    /// Asked of the process itself: the lists of running apps may be a moment behind.
    private static func alive(_ pid: pid_t) -> Bool { pid > 0 && (kill(pid, 0) == 0 || errno == EPERM) }

    private static func finderProcess() -> pid_t? {
        if let standIn { return alive(standIn) ? standIn : nil }
        return NSRunningApplication.runningApplications(withBundleIdentifier: finder).map(\.processIdentifier).first(where: alive)
    }

    // Has Finder been seen running? Right after logging in a drive may be mounted, and the guard
    // started, before Finder and the apps are there: that is not the end of a session.
    private static let seenLock = NSLock()
    private static var seen = false
    private static var finderSeen: Bool {
        get { seenLock.lock(); defer { seenLock.unlock() }; return seen }
        set { seenLock.lock(); seen = newValue; seenLock.unlock() }
    }

    /// Finder has quit and so has every app with a window or a Dock icon: that is not somebody
    /// restarting Finder, it is the end of the session.
    static func sessionIsEnding(seenOnly: Bool = true) -> Bool {
        if seenOnly && !finderSeen { return false }
        guard finderProcess() == nil else { return false }
        if standIn != nil { return true }
        return !NSWorkspace.shared.runningApplications.contains { $0.activationPolicy == .regular && alive($0.processIdentifier) }
    }

    /// Development aid: what the guard sees of the session.
    static func printLook() -> Never {
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && alive($0.processIdentifier) }
        print("finder=\(finderProcess() ?? 0) regular=\(apps.count) ending=\(sessionIsEnding(seenOnly: false))")
        exit(0)
    }

    /// Was the app asked to quit because of a logout, a restart or a shutdown? macOS says so in
    /// its request; and Finder, which it quits before us, is gone by then.
    static func quitEndsSession() -> Bool {
        let why: AEKeyword = 0x7768_793F                                  // 'why?', kAEQuitReason
        let reasons: Set<OSType> = [0x6C6F_676F, 0x726C_676F, 0x7272_7374, 0x7273_646E, 0x7265_7374, 0x7368_7574]
                                                                          // logo rlgo rrst rsdn rest shut
        if let event = NSAppleEventManager.shared().currentAppleEvent,
           let reason = event.attributeDescriptor(forKeyword: why) ?? event.paramDescriptor(forKeyword: why),
           reasons.contains(reason.enumCodeValue) || reasons.contains(reason.typeCodeValue) { return true }
        return sessionIsEnding(seenOnly: false)
    }

    static var haveMounts: Bool { quickEject && !drivers().isEmpty }

    /// End every mount of ours, the quick way. Waits for it: a few seconds at most.
    static func endAll() {
        guard haveMounts, FileManager.default.isExecutableFile(atPath: DriveStore.cliPath) else { return }
        DriveStore.run(["poweroff"], timeout: 12)
    }

    /// Know at once when Finder ends. (The look every few seconds notices too, a little later.)
    private func watchFinder() {
        if finderWatch != nil, kill(finderPid, 0) == 0 { return }
        finderWatch?.cancel()
        finderWatch = nil
        guard let pid = Self.finderProcess() else {
            if Self.finderSeen { finderEnded() }
            return
        }
        Self.finderSeen = true
        finderPid = pid
        let w = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: watchQueue)
        w.setEventHandler { [weak self] in self?.finderEnded() }
        w.resume()
        finderWatch = w
    }

    private var checking = false
    private func finderEnded() {
        finderWatch?.cancel()
        finderWatch = nil
        guard !checking else { return }
        checking = true
        // a Finder that is only being restarted is back well within this time
        watchQueue.asyncAfter(deadline: .now() + (Self.standIn == nil ? 2.5 : 0.5)) { [weak self] in
            guard let self else { return }
            self.checking = false
            guard Self.sessionIsEnding(), self.onWatch() else { return }
            Self.endAll()
            DispatchQueue.main.async { self.onChange() }
        }
    }

    /// The processor time a process has used so far.
    static func processorSeconds(_ pid: pid_t) -> Double? {
        var info = rusage_info_v2()
        let failed = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V2, $0) }
        }
        guard failed == 0 else { return nil }
        // counted in the units of the Mac's clock, which are not nanoseconds on Apple silicon
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return Double(info.ri_user_time + info.ri_system_time) * Double(base.numer) / Double(max(base.denom, 1)) / 1e9
    }

    // MARK: the guard without an icon

    /// The app is quitting and drives stay mounted: leave the guard behind, if the one the tool
    /// started is not there any more (it is stopped with the app when the app is updated).
    static func leaveBehind() {
        guard haveMounts, let me = Bundle.main.executablePath else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: me)
        p.arguments = ["--guard"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    /// `NTFSDrives --guard`, started by the tool with every mount. Not an app as far as macOS is
    /// concerned: it has no icon anywhere, and opening NTFS Drives opens the app, not this.
    static func runInBackground() -> Never {
        setsid()                        // not part of the launch agent (or Terminal window) that started the tool
        signal(SIGHUP, SIG_IGN)
        UserDefaults.standard.register(defaults: PrefKey.defaults)
        // one of these is enough
        let only = open(state + "/guard.only", O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard quickEject, only >= 0, flock(only, LOCK_EX | LOCK_NB) == 0 else { exit(0) }
        // for the tool: who we are, and of which build of the app
        let me = Bundle.main.executablePath ?? CommandLine.arguments[0]
        let built = ((try? FileManager.default.attributesOfItem(atPath: me))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        try? "\(getpid()) \(Int(built))\n".write(toFile: state + "/guard.pid", atomically: true, encoding: .utf8)

        guard let watch = EjectGuard(background: true) else { exit(1) }
        watch.start()
        // Told to stop. If that is macOS ending the session, there is this one moment left for the mounts.
        signal(SIGTERM, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: DispatchQueue.global())
        term.setEventHandler {
            if sessionIsEnding(), watch.onWatch() { endAll() }
            exit(0)
        }
        term.resume()
        withExtendedLifetime((watch, term)) { RunLoop.main.run() }
        exit(0)
    }
}
