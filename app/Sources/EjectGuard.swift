// Ejecting one of our drives in Finder used to leave Finder not responding, for
// minutes or hours. macFUSE's process for the mount is asked to synchronise
// the volume before it is unmounted, twice over, and takes a time for it that
// grows with the square of the number of files it has seen there ("ending a
// mount" in the ntfsrw tool has the whole story). The tool's own Eject avoids
// the wait by stopping that process instead of unmounting; this does the same
// for an eject that starts in Finder, at the two moments at which it can:
//
//  - Finder first synchronises the volume itself. Nobody is told, but it shows:
//    macFUSE's process is busy on several processors while our driver has next
//    to nothing to do. When that has lasted a few seconds the tool is asked to
//    look at what Finder is doing, and ends the mount if it is ejecting.
//  - Then Finder asks macOS to unmount, and macOS asks us first. The mount is
//    ended while it waits for the answer, so the unmount finds nothing left.
//
// The process must not be stopped once the unmount is under way (it would never
// return), which is why this is done before the answer is given and not after.

import AppKit
import DiskArbitration

final class EjectGuard {
    private let store: DriveStore
    private let session: DASession
    private let daQueue = DispatchQueue(label: "com.ntfsrw.eject-guard")
    private let watchQueue = DispatchQueue(label: "com.ntfsrw.eject-guard.watch")
    private var timer: DispatchSourceTimer?
    private var last = [pid_t: (module: Double, driver: Double)]()      // processor seconds at the last look; watchQueue only
    private var busy = [pid_t: Int]()                                   // looks in a row that found the process busy

    private static let interval = 3.0
    private static let modules = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/ntfs-rw/modules"

    init?(store: DriveStore) {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return nil }
        self.store = store
        session = s
    }

    func start() {
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, context in
            guard let context else { return nil }
            return Unmanaged<EjectGuard>.fromOpaque(context).takeUnretainedValue().decide(disk)
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, daQueue)

        let t = DispatchSource.makeTimerSource(queue: watchQueue)
        t.schedule(deadline: .now() + Self.interval, repeating: Self.interval, leeway: .milliseconds(500))
        t.setEventHandler { [weak self] in self?.look() }
        t.resume()
        timer = t
    }

    /// macOS is about to unmount a volume and waits (ten seconds at most) for this answer.
    private func decide(_ disk: DADisk) -> Unmanaged<DADissenter>? {
        guard UserDefaults.standard.bool(forKey: PrefKey.quickEject),
              let d = DADiskCopyDescription(disk) as? [String: Any],
              (d[kDADiskDescriptionVolumeKindKey as String] as? String)?.hasPrefix("macfuse") == true,
              let path = (d[kDADiskDescriptionVolumePathKey as String] as? URL)?.path,
              FileManager.default.isExecutableFile(atPath: DriveStore.cliPath)
        else { return nil }
        let result = DriveStore.run(["release", path], timeout: 8)
        DispatchQueue.main.async { self.store.refresh() }
        // 1: programs have files open on it. No answer in time: the tool may be in the middle
        // of ending the mount, and the unmount must not begin now.
        guard result.code == 1 || result.code == DriveStore.timedOut else { return nil }
        let who = result.code == 1 ? result.output.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(truncatingIfNeeded: kDAReturnBusy),
                                                        (who.isEmpty ? "NTFS Drives" : who) as CFString))
    }

    /// Every few seconds: is macFUSE's process for one of our mounts busy while its driver is not?
    private func look() {
        guard UserDefaults.standard.bool(forKey: PrefKey.quickEject),
              let names = try? FileManager.default.contentsOfDirectory(atPath: Self.modules), !names.isEmpty
        else { last = [:]; busy = [:]; return }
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
                DispatchQueue.main.async { self.store.refresh() }
            }
        }
        last = last.filter { seen.contains($0.key) }
        busy = busy.filter { seen.contains($0.key) }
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
}
