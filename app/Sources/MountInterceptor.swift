// When an NTFS drive is plugged in, macOS first mounts it read-only with its own
// driver; only then can the launch agent notice, release that mount and start
// ntfs-3g. While the app is running it does better: it asks Disk Arbitration to
// let it approve mounts of external NTFS volumes, holds back the read-only
// mount, and has the CLI mount the volume read-write straight away.
//
// The CLI stays in charge of policy and of the fallback: `ntfsrw automount
// <disk>` mounts the volume read-only itself if it cannot make it writable, and
// such mounts (and those of drives the user keeps read-only) are let through
// here because the CLI leaves a marker before asking for them.

import AppKit
import DiskArbitration

final class MountInterceptor {
    private let store: DriveStore
    private let session: DASession
    private let daQueue = DispatchQueue(label: "com.ntfsrw.mount-interceptor")
    private let workQueue = DispatchQueue(label: "com.ntfsrw.mount-interceptor.work", attributes: .concurrent)
    private var inFlight = Set<String>()          // BSD names being mounted; daQueue only

    private static let home = FileManager.default.homeDirectoryForCurrentUser.path
    private static let agentPlist = home + "/Library/LaunchAgents/com.ntfsrw.automount.plist"
    private static let state = home + "/Library/Application Support/ntfs-rw"
    private static let driver = (ProcessInfo.processInfo.environment["NTFSRW_PREFIX"] ?? "/usr/local/ntfs-rw") + "/bin/ntfs-3g"

    init?(store: DriveStore) {
        guard let s = DASessionCreate(kCFAllocatorDefault) else { return nil }
        self.store = store
        session = s
    }

    func start() {
        let match = [kDADiskDescriptionVolumeKindKey as String: "ntfs"] as CFDictionary
        DARegisterDiskMountApprovalCallback(session, match, { disk, context in
            guard let context else { return nil }
            return Unmanaged<MountInterceptor>.fromOpaque(context).takeUnretainedValue().decide(disk)
        }, Unmanaged.passUnretained(self).toOpaque())
        // A drive that disappears may have been unplugged while it was writable.
        DARegisterDiskDisappearedCallback(session, nil, { _, context in
            guard let context else { return }
            let me = Unmanaged<MountInterceptor>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { me.store.checkUnplugged() }
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, daQueue)
    }

    /// nil lets macOS mount the volume; a dissenter stops it, and then we mount it.
    private func decide(_ disk: DADisk) -> Unmanaged<DADissenter>? {
        let files = FileManager.default
        guard UserDefaults.standard.bool(forKey: PrefKey.fastMount),
              let d = DADiskCopyDescription(disk) as? [String: Any],
              d[kDADiskDescriptionVolumeKindKey as String] as? String == "ntfs",
              d[kDADiskDescriptionDeviceInternalKey as String] as? Bool == false,
              let bsd = d[kDADiskDescriptionMediaBSDNameKey as String] as? String,
              files.fileExists(atPath: Self.agentPlist),                 // automatic mode is on
              files.isExecutableFile(atPath: DriveStore.cliPath),
              files.isExecutableFile(atPath: Self.driver)
        else { return nil }

        let proto = d[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
        if proto == "Disk Image" || proto == "Virtual Interface" { return nil }

        // First Aid, Rename or Erase is working on this drive and asks for this mount itself
        if let when = (try? files.attributesOfItem(atPath: Self.state + "/busy/" + bsd))?[.modificationDate] as? Date,
           Date().timeIntervalSince(when) < 1800 { return nil }

        if let value = d[kDADiskDescriptionVolumeUUIDKey as String] {
            let uuid = CFUUIDCreateString(kCFAllocatorDefault, (value as! CFUUID)) as String
            if files.fileExists(atPath: Self.state + "/keep-ro/" + uuid) { return nil }      // the user keeps it read-only
            let failed = Self.state + "/failed/" + uuid                                      // a writable mount just failed
            if let when = (try? files.attributesOfItem(atPath: failed))?[.modificationDate] as? Date,
               Date().timeIntervalSince(when) < 120 { return nil }
        }

        if inFlight.insert(bsd).inserted {
            workQueue.async {
                _ = DriveStore.run(["automount", bsd])
                self.daQueue.async { self.inFlight.remove(bsd) }
                DispatchQueue.main.async { self.store.refresh() }
            }
        }
        let why = "NTFS Drives is mounting this volume read-write" as CFString
        return Unmanaged.passRetained(DADissenterCreate(kCFAllocatorDefault, DAReturn(truncatingIfNeeded: kDAReturnExclusiveAccess), why))
    }
}
