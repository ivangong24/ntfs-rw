// Setting the driver up (and removing it) from inside the app, so that nobody
// has to open Terminal. The app carries everything it installs in
// Contents/Resources/payload; the one step that needs root runs behind the
// standard macOS password prompt.

import AppKit

enum SetupState: Equatable {
    case current            // what is installed is what this app carries
    case missing            // nothing installed yet
    case outdated           // an older (or different) version is installed
    case development        // this build carries no payload: installed by install.sh
}

enum Installer {
    static let installedStamp = "/usr/local/ntfs-rw/share/payload.stamp"
    static let applicationsPath = "/Applications/NTFS Drives.app"
    static let macFUSEPage = URL(string: "https://macfuse.github.io")!

    static var payload: URL? {
        guard let dir = Bundle.main.resourceURL?.appendingPathComponent("payload"),
              FileManager.default.fileExists(atPath: dir.appendingPathComponent("stamp").path) else { return nil }
        return dir
    }

    static var state: SetupState {
        let fm = FileManager.default
        let installed = fm.isExecutableFile(atPath: DriveStore.cliPath) && fm.isExecutableFile(atPath: DriveStore.driverPath)
        guard let payload, let mine = try? String(contentsOf: payload.appendingPathComponent("stamp"), encoding: .utf8) else {
            return installed ? .development : .missing
        }
        guard installed else { return .missing }
        let theirs = try? String(contentsOfFile: installedStamp, encoding: .utf8)
        return theirs == mine ? .current : .outdated
    }

    static var hasMacFUSE: Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: "/Library/Filesystems/macfuse.fs") && fm.fileExists(atPath: "/usr/local/lib/libfuse.2.dylib")
    }

    static var inApplications: Bool { Bundle.main.bundlePath == applicationsPath }

    /// Runs a shell command as root behind the macOS password prompt.
    /// `cancelled` is true when the user dismissed the prompt.
    static func asRoot(_ command: String, prompt: String) -> (ok: Bool, cancelled: Bool, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "on run argv",
                       "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
                       "-e", "end run", command, prompt]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (false, false, error.localizedDescription) }
        let out = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        p.waitUntilExit()
        return (p.terminationStatus == 0, out.contains("-128"), out.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func rootCommand(_ action: String, payload: URL) -> String {
        var cmd = "/bin/sh " + quoted(payload.appendingPathComponent("install-root.sh").path) + " " + action
        if action == "install" { cmd += " " + quoted(payload.path) + " " + quoted(NSUserName()) }
        return cmd
    }

    /// Quits, and opens the app that is in this one's place once it has: an update. Not before,
    /// so that there is never a second icon in the menu bar or a second program watching the drives.
    static func relaunch(arguments: [String]) {
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = ["-c", "while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do /bin/sleep 0.2; done; "
                                  + "exec /usr/bin/open \"$0\" --args \"$@\"", Bundle.main.bundlePath] + arguments
        try? waiter.run()
        NSApp.terminate(nil)
    }

    /// Copies this app to /Applications and starts that copy with `arguments`. Returns false if it could not.
    static func relaunchFromApplications(arguments: [String]) -> Bool {
        let fm = FileManager.default
        let dest = URL(fileURLWithPath: applicationsPath)
        // an older copy that is still running would keep its own icon in the menu bar
        if let id = Bundle.main.bundleIdentifier {
            for other in NSRunningApplication.runningApplications(withBundleIdentifier: id)
            where other.processIdentifier != ProcessInfo.processInfo.processIdentifier { other.terminate() }
        }
        do {
            if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
            try fm.copyItem(at: Bundle.main.bundleURL, to: dest)
        } catch { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.arguments = arguments
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        return true
    }
}
