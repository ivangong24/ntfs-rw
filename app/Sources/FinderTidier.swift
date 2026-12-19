// Finder opens macFUSE volumes the way it opens disk images: a bare window with
// no sidebar, in icon view. The CLI normally prevents that by putting a Finder
// settings file on the drive, which Finder reads when the drive is mounted. This
// is the fallback for windows where that file is not in effect (a drive that
// carries its own .DS_Store, or a window opened before the file was written):
// while a writable drive is connected and Finder is in front, it looks once a
// second for a newly opened bare window of the drive and gives it the look of
// an ordinary folder window. Each window is adjusted once.

import AppKit

final class FinderTidier {
    private let store: DriveStore
    private var timer: Timer?
    private var handled = ""          // ids of windows already adjusted
    private var running = false
    private var refused = false       // the user declined to let us talk to Finder
    private let queue = DispatchQueue(label: "com.ntfsrw.finder-tidier")

    init(store: DriveStore) { self.store = store }

    func start() {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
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

    private func tick() {
        guard !running, !refused, UserDefaults.standard.bool(forKey: PrefKey.tidyFinder),
              NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder",
              let script = Bundle.main.path(forResource: "TidyFinder", ofType: "applescript") else { return }
        let roots = store.drives.filter { $0.state == .readWrite && !$0.mountPoint.isEmpty }.map(\.mountPoint)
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
                if denied { self.refused = true }
                self.running = false
            }
        }
    }
}
