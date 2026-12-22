// Updates from the internet: the project's releases on GitHub.
//
// A release there carries two files, made by tools/make-release.sh:
//   NTFS-Drives-<version>.zip        the app (which carries the driver)
//   NTFS-Drives-<version>.zip.sig    the archive's signature
// The app looks at the newest release once a day and when asked (Settings →
// Status). A newer one is installed only if it is signed like the running app,
// that is with the same certificate: the archive is checked before anything is
// unpacked from it, the app in it once more after it was copied next to the one
// it replaces. A copy signed ad hoc has nothing to recognise a release by, so
// it does not update itself. The driver is updated afterwards by the new app,
// the usual way (Installer.swift).

import AppKit
import Security

/// A version that can be installed over this one.
struct Release: Equatable {
    let version: String         // "0.8.6"
    let archive: URL
    let signature: URL
    let page: URL?              // what is new in it, for the browser
}

struct UpdateError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

enum Update {
    /// Where releases are listed, and where their files have to come from.
    struct Source {
        let feed: URL
        let files: String
    }
    static let repository = "ivangong24/ntfs-rw"
    static let github = Source(feed: URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!,
                               files: "https://github.com/\(repository)/releases/download/")

    static let ownVersion = info(Bundle.main.bundleURL, "CFBundleShortVersionString") ?? "0"
    static let ownBuild = Int(info(Bundle.main.bundleURL, "CFBundleVersion") ?? "") ?? 0

    /// A line of an app's Info.plist, as it is on disk now.
    static func info(_ bundle: URL, _ key: String) -> String? {
        guard let data = try? Data(contentsOf: bundle.appendingPathComponent("Contents/Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist[key] as? String
    }

    // MARK: looking

    /// The newest release if it is newer than this app, nil if there is none.
    static func latest(from source: Source = github) throws -> Release? {
        let failed = UpdateError(L("Couldn't check for updates. Try again later."))
        guard let answer = get(source.feed) else { throw failed }
        if answer.status == 404 { throw UpdateError(L("No version of NTFS Drives has been published yet.")) }
        guard answer.status == 200,
              let json = try? JSONSerialization.jsonObject(with: answer.data) as? [String: Any],
              let tag = json["tag_name"] as? String else { throw failed }
        let version = String(tag.drop(while: { $0 == "v" }))
        guard !version.isEmpty, version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { throw failed }
        guard version.compare(ownVersion, options: .numeric) == .orderedDescending else { return nil }

        let assets = json["assets"] as? [[String: Any]] ?? []
        func file(_ name: String) -> URL? {
            guard let text = assets.first(where: { $0["name"] as? String == name })?["browser_download_url"] as? String,
                  text.hasPrefix(source.files) else { return nil }
            return URL(string: text)
        }
        let name = "NTFS-Drives-\(version).zip"
        guard let archive = file(name), let signature = file(name + ".sig") else { throw failed }
        let page = (json["html_url"] as? String).flatMap { $0.hasPrefix("https://github.com/") ? URL(string: $0) : nil }
        return Release(version: version, archive: archive, signature: signature, page: page)
    }

    // MARK: installing

    /// What a release has to be signed like: this app's own requirement ("com.ntfsrw.menu,
    /// signed with this certificate"). nil for a copy that is signed ad hoc.
    static let signer: SecRequirement? = {
        var me: SecCode?
        var onDisk: SecStaticCode?
        var facts: CFDictionary?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &onDisk) == errSecSuccess, let onDisk,
              SecCodeCopySigningInformation(onDisk, SecCSFlags(rawValue: kSecCSSigningInformation), &facts) == errSecSuccess,
              let certificates = (facts as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              !certificates.isEmpty,
              SecCodeCopyDesignatedRequirement(onDisk, [], &requirement) == errSecSuccess else { return nil }
        return requirement
    }()

    /// Whether an archive is intact and signed as `requirement` says. Its signature is a file of
    /// its own, and checking against one of those is something only the codesign tool offers.
    static func isSigned(_ archive: URL, signature: URL, like requirement: SecRequirement) -> Bool {
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return false }
        return run("/usr/bin/codesign", ["--verify", "--strict", "--detached", signature.path, "-R=\(text)", archive.path])
    }

    /// The same for an app, which carries its signature.
    static func isSigned(_ app: URL, like requirement: SecRequirement) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// Downloads a release and puts its app in the place of `bundle`. The caller starts it.
    static func install(_ release: Release, over bundle: URL = Bundle.main.bundleURL,
                        progress: @escaping (Double) -> Void, unpacking: () -> Void) throws {
        let unsigned = UpdateError(L("The update was not signed like this copy of NTFS Drives, so it was not installed."))
        guard let signer else { throw unsigned }
        let files = FileManager.default
        let work = files.temporaryDirectory.appendingPathComponent("NTFSDrives-update-\(UUID().uuidString)", isDirectory: true)
        defer { try? files.removeItem(at: work) }
        try files.createDirectory(at: work, withIntermediateDirectories: true)

        let zip = work.appendingPathComponent("update.zip"), signature = work.appendingPathComponent("update.zip.sig")
        guard let signed = get(release.signature), signed.status == 200, (try? signed.data.write(to: signature)) != nil,
              download(release.archive, to: zip, progress: progress) else {
            throw UpdateError(L("The update could not be downloaded. Try again later."))
        }
        unpacking()
        // before anything is unpacked from it
        guard isSigned(zip, signature: signature, like: signer) else { throw unsigned }
        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        let app = unpacked.appendingPathComponent(bundle.lastPathComponent, isDirectory: true)
        guard run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]), files.fileExists(atPath: app.path) else {
            throw UpdateError(L("The update could not be unpacked."))
        }
        // an older release is signed just as well: it must be the version it was offered as, and newer
        guard info(app, "CFBundleShortVersionString") == release.version,
              (Int(info(app, "CFBundleVersion") ?? "") ?? 0) > ownBuild else {
            throw UpdateError(L("The download is not version \(release.version), so it was not installed."))
        }
        // Copied next to the app it replaces and checked there: what is installed is what was checked.
        let staging = bundle.deletingLastPathComponent().appendingPathComponent(".NTFS Drives-incoming.app", isDirectory: true)
        try? files.removeItem(at: staging)
        defer { try? files.removeItem(at: staging) }
        do {
            guard run("/usr/bin/ditto", [app.path, staging.path]) else { throw CocoaError(.fileWriteNoPermission) }
            guard isSigned(staging, like: signer) else { throw unsigned }
            _ = try files.replaceItemAt(bundle, withItemAt: staging)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError(L("The new version could not be put in place of this one. \(error.localizedDescription)"))
        }
    }

    // MARK: plumbing

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 20
        configuration.timeoutIntervalForResource = 600
        return URLSession(configuration: configuration)
    }()

    private final class Answer: @unchecked Sendable {
        var data: Data?
        var status = 0
        var saved = false
    }

    /// nil when there was no answer at all.
    private static func get(_ url: URL) -> (data: Data, status: Int)? {
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        session.dataTask(with: request) { data, response, _ in
            answer.data = data
            answer.status = (response as? HTTPURLResponse)?.statusCode ?? 200       // a file, in tests
            done.signal()
        }.resume()
        done.wait()
        return answer.data.map { ($0, answer.status) }
    }

    private static func download(_ url: URL, to file: URL, progress: @escaping (Double) -> Void) -> Bool {
        let answer = Answer(), done = DispatchSemaphore(value: 0)
        let task = session.downloadTask(with: url) { temporary, response, _ in
            if let temporary, ((response as? HTTPURLResponse)?.statusCode ?? 200) == 200 {
                answer.saved = (try? FileManager.default.moveItem(at: temporary, to: file)) != nil
            }
            done.signal()
        }
        let watch = task.progress.observe(\.fractionCompleted) { made, _ in progress(made.fractionCompleted) }
        task.resume()
        done.wait()
        watch.invalidate()
        return answer.saved
    }

    /// Whether a tool ran and said yes.
    private static func run(_ tool: String, _ arguments: [String]) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    /// Development aid: `--self-check-update [--apply] [<feed URL> <prefix of its files' URLs>]` says what
    /// the newest release is and, with --apply, updates this copy of the app from it without
    /// starting it again (tests/update.sh).
    static func selfCheck(_ arguments: [String]) -> Int32 {
        let places = arguments.filter { !$0.hasPrefix("-") }
        var source = github
        if places.count >= 2, let feed = URL(string: places[0]) { source = Source(feed: feed, files: places[1]) }
        do {
            guard let release = try latest(from: source) else { print("newer=none"); return 0 }
            print("newer=\(release.version) signed=\(signer != nil)")
            guard arguments.contains("--apply") else { return 0 }
            try install(release, progress: { _ in }, unpacking: {})
            print("installed=\(info(Bundle.main.bundleURL, "CFBundleShortVersionString") ?? "?")")
            return 0
        } catch {
            print("problem=\((error as? UpdateError)?.message ?? error.localizedDescription)")
            return 1
        }
    }
}

// MARK: - What the windows show

extension DriveStore {
    /// Looks for a newer version a little after the app was opened and then once a day,
    /// unless that is switched off (Settings → Status).
    func startUpdateChecks() {
        guard !isPreview else { return }
        updateChecked = UserDefaults.standard.object(forKey: PrefKey.updateChecked) as? Date
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in self?.checkForUpdateIfDue() }
        Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in self?.checkForUpdateIfDue() }
    }

    func checkForUpdateIfDue() {
        guard UserDefaults.standard.bool(forKey: PrefKey.checkForUpdates) else { return }
        if let last = [updateChecked, updateAsked].compactMap({ $0 }).max(), Date().timeIntervalSince(last) < 24 * 3600 { return }
        checkForUpdate(byHand: false)
    }

    /// A check nobody asked for keeps quiet when it fails.
    func checkForUpdate(byHand: Bool) {
        guard !isPreview, !updateChecking, updateProgress == nil else { return }
        updateChecking = true
        updateAsked = Date()
        if byHand { updateProblem = nil }
        background {
            var found: Release?
            var problem: String?
            do { found = try Update.latest() } catch { problem = (error as? UpdateError)?.message ?? error.localizedDescription }
            self.main {
                self.updateChecking = false
                if let problem {
                    if byHand { self.updateProblem = problem }
                    return
                }
                self.update = found
                self.updateProblem = nil
                self.updateChecked = Date()
                UserDefaults.standard.set(self.updateChecked, forKey: PrefKey.updateChecked)
            }
        }
    }

    /// Downloads the newer version, replaces this app with it and starts it; the new app then
    /// updates the driver (that is where the Mac password is asked for).
    func installUpdate() {
        guard let update, updateProgress == nil, !isPreview else { return }
        guard busy.isEmpty, setupBusy == nil else {
            updateProblem = L("Wait until NTFS Drives has finished what it is doing with your drives, then try again.")
            return
        }
        updateProblem = nil
        updateProgress = L("Downloading…")
        background {
            do {
                try Update.install(update,
                                   progress: { done in self.main { self.updateProgress = L("Downloading \(Int(done * 100))%…") } },
                                   unpacking: { self.main { self.updateProgress = L("Installing…") } })
                self.main { Installer.relaunch(arguments: ["--updated"]) }
            } catch {
                self.main {
                    self.updateProgress = nil
                    self.updateProblem = (error as? UpdateError)?.message ?? error.localizedDescription
                }
            }
        }
    }
}
