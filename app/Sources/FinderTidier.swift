// Finder opens macFUSE volumes the way it opens disk images: a bare window with
// no sidebar, in icon view. The CLI normally prevents that by putting a Finder
// settings file on the drive, which Finder reads when the drive is mounted. This
// is the fallback for a drive that carries a .DS_Store of its own, which the CLI
// leaves alone (it notes such a drive in its state folder, see finder_settings
// in ntfsrw): while such a drive is writable and Finder is in front, it looks
// once a second for a newly opened bare window of the drive and gives it the
// look of an ordinary folder window. Each window is adjusted once.
//
// Nothing runs while Finder is not in front, and nothing is asked of Finder
// unless such a drive is connected: for most drives this never does anything.

import AppKit

final class FinderTidier {
    private static let finder = "com.apple.finder"
    private let store: DriveStore
    private var timer: Timer?
    private var handled = ""          // ids of windows already adjusted
    private var running = false
    private var refused = false       // the user declined to let us talk to Finder
    private let queue = DispatchQueue(label: "com.ntfsrw.finder-tidier")

    init(store: DriveStore) { self.store = store }

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            self?.finderInFront(app?.bundleIdentifier == Self.finder)
        }
        finderInFront(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finder)
    }

    private func finderInFront(_ inFront: Bool) {
        timer?.invalidate()
        timer = nil
        guard inFront, !refused else { return }
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }

    /// The view the user has set as Finder's default, in AppleScript terms.
    static var preferredView: String {
        let style = CFPreferencesCopyAppValue("FXPreferredViewStyle" as CFString, "com.apple.finder" as CFString)
        switch style as? String {
        case "Nlsv": return "list view"
        case "clmv": return "column view"
        default: return ""
        }
    }

    /// Mount points of the writable drives whose windows Finder does not set up by itself.
    private var roots: [String] {
        let noted = NSHomeDirectory() + "/Library/Application Support/ntfs-rw/tidy/"
        return store.drives
            .filter { $0.state == .readWrite && !$0.mountPoint.isEmpty && FileManager.default.fileExists(atPath: noted + $0.id) }
            .map(\.mountPoint)
    }

    private func tick() {
        guard !running, !refused, UserDefaults.standard.bool(forKey: PrefKey.tidyFinder),
              let script = Bundle.main.path(forResource: "TidyFinder", ofType: "applescript") else { return }
        let roots = self.roots
        guard !roots.isEmpty else { handled = ""; return }

        running = true
        let arguments = [script, Self.preferredView, handled] + roots
        queue.async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = arguments
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            var ids: String?
            var denied = false
            do {
                try p.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                let problem = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
                p.waitUntilExit()
                if p.terminationStatus == 0 {
                    ids = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                } else if problem.contains("-1743") {
                    denied = true
                }
            } catch {}
            DispatchQueue.main.async {
                if let ids { self.handled = ids }
                if denied { self.refused = true; self.timer?.invalidate(); self.timer = nil }
                self.running = false
            }
        }
    }
}
