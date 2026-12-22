// The Settings window: General, Drives and Status tabs.

import SwiftUI

enum PrefKey {
    static let notifications = "notifications"
    static let revealInFinder = "revealInFinder"
    static let customIcon = "customIcon"
    static let tidyFinder = "tidyFinder"
    static let fastMount = "fastMount"      // no switch in the window: defaults write com.ntfsrw.menu fastMount -bool false
    static let quickEject = "quickEject"    // nor for this one; the tool reads it too
    static let noCaseTwins = "noCaseTwins"  // the tool reads it when it mounts
    static let checkForUpdates = "checkForUpdates"
    static let updateChecked = "updateChecked"      // when the newest version was last looked up
    static let defaults: [String: Any] = [notifications: true, revealInFinder: false, customIcon: true,
                                          tidyFinder: true, fastMount: true, quickEject: true,
                                          noCaseTwins: true, checkForUpdates: true]
}

struct GeneralSettings: View {
    @ObservedObject var store: DriveStore
    @AppStorage(PrefKey.notifications) private var notifications = true
    @AppStorage(PrefKey.revealInFinder) private var revealInFinder = false
    @AppStorage(PrefKey.customIcon) private var customIcon = true
    @AppStorage(PrefKey.tidyFinder) private var tidyFinder = true
    @AppStorage(PrefKey.noCaseTwins) private var noCaseTwins = true
    @AppStorage(Language.key) private var language = ""

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(get: { store.auto }, set: { store.setAuto($0) })) {
                    Text("Make drives writable automatically")
                    Text("NTFS drives switch to read and write a few seconds after you plug them in.")
                }
                Toggle(isOn: $revealInFinder) {
                    Text("Open in Finder when a drive becomes writable")
                }
                Toggle(isOn: $notifications) {
                    Text("Show a notification when a drive is ready")
                }
            } header: { Text("When a drive is connected") }

            Section {
                Toggle(isOn: $tidyFinder) {
                    Text("Open drives like ordinary folders in Finder")
                    Text("Shows the sidebar and your default Finder view straight away. Finder would otherwise open these drives in a bare icon window. A small hidden Finder settings file (.DS_Store) is kept on the drive for this.")
                }
            } header: { Text("Finder") }

            Section {
                Toggle(isOn: $noCaseTwins) {
                    Text("Refuse names that Windows cannot tell apart")
                    Text("In one folder, Windows takes “Report.txt” and “report.txt” for the same name and can open only one of them. With this on, the second of two such names is not created. Takes effect the next time a drive is made writable.")
                }
            } header: { Text("Windows") }

            Section {
                Toggle(isOn: $customIcon) {
                    HStack(spacing: 12) {
                        Image(nsImage: Artwork.volume).resizable().interpolation(.high).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Use the NTFS Drives icon on the desktop")
                            Text("Takes effect the next time a drive is made writable. Nothing is saved onto the drive.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: { Text("Appearance") }

            Section {
                Toggle(isOn: Binding(get: { store.openAtLogin }, set: { store.setOpenAtLogin($0) })) {
                    Text("Open NTFS Drives at login")
                    Text("Keeps the drive icon in the menu bar.")
                }
                Picker(selection: Binding(get: { language }, set: { chooseLanguage($0) })) {
                    Text("Same as macOS").tag("")
                    Divider()
                    ForEach(Language.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                } label: {
                    Text("Language")
                    if language != shownLanguage {
                        Text("Changes when NTFS Drives is opened again.")
                    }
                }
            } header: { Text("App") }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
    }
}

extension GeneralSettings {
    /// The choice the windows on screen were opened with.
    private var shownLanguage: String {
        (UserDefaults.standard.array(forKey: "AppleLanguages") as? [String]) == [Language.current] ? Language.current : ""
    }

    private func chooseLanguage(_ code: String) {
        guard code != language else { return }
        Language.choose(code)
        guard !store.isPreview else { return }
        let alert = NSAlert()
        alert.messageText = L("Open NTFS Drives again to change the language?")
        alert.informativeText = L("Your drives stay connected.")
        alert.addButton(withTitle: L("Reopen Now"))
        alert.addButton(withTitle: L("Later"))
        if alert.runModal() == .alertFirstButtonReturn { Language.relaunch() }
    }
}

struct StatusSettings: View {
    @ObservedObject var store: DriveStore
    @AppStorage(PrefKey.checkForUpdates) private var checkForUpdates = true

    private var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    var body: some View {
        Form {
            Section {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("NTFS Drives \(version)")
                        Text(updateStatus).font(.subheadline)
                            .foregroundStyle(store.updateProblem == nil ? Color.secondary : Color.red)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        if let page = store.update?.page {
                            Button("What's New") { NSWorkspace.shared.open(page) }.buttonStyle(.link).font(.subheadline)
                        }
                    }
                    Spacer()
                    if store.updateChecking || store.updateProgress != nil {
                        ProgressView().controlSize(.small)
                    } else if store.update != nil && store.canUpdateItself {
                        Button(store.updateProblem == nil ? "Update" : "Retry") { store.installUpdate() }
                    } else {
                        Button("Check Now") { store.checkForUpdate(byHand: true) }
                    }
                }
                Toggle(isOn: $checkForUpdates) {
                    Text("Check for updates automatically")
                    Text("Once a day, NTFS Drives asks GitHub which version is the newest. Nothing is installed until you click Update.")
                }
            } header: { Text("Software Update") }

            Section {
                if store.health.isEmpty {
                    Text("Checking…").foregroundStyle(.secondary)
                }
                ForEach(store.health) { item in
                    HStack(spacing: 10) {
                        Image(systemName: symbol(item.level)).foregroundStyle(tint(item.level))
                            .font(.system(size: 15))
                        Text(item.title)
                        Spacer()
                        Text(item.detail).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } header: { Text("Components") }

            Section {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Self-test")
                        Text("Writes files to a throwaway disk image and checks every byte. Your drives are not touched.")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if store.selfTestRunning { ProgressView().controlSize(.small) }
                    Button(store.selfTestRunning ? "Running…" : "Run Self-Test") { store.runSelfTest() }
                        .disabled(store.selfTestRunning)
                }
                if let passed = store.selfTestPassed {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(passed ? "Self-test passed" : "Self-test failed",
                              systemImage: passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(passed ? .green : .red)
                        Text(store.selfTestOutput)
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } header: { Text("Check") }

            Section {
                HStack {
                    Button("Open Log") {
                        let log = FileManager.default.homeDirectoryForCurrentUser
                            .appendingPathComponent("Library/Logs/ntfsrw.log")
                        if !FileManager.default.fileExists(atPath: log.path) {
                            FileManager.default.createFile(atPath: log.path, contents: nil)
                        }
                        NSWorkspace.shared.open(log)
                    }
                    Button("File System Extensions…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Spacer()
                }
                if store.setup != .development {
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Remove NTFS Drives")
                            Text("Ejects your drives and removes the driver, the helper and the settings. macFUSE is left installed.")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let working = store.setupBusy { ProgressView().controlSize(.small); Text(working).foregroundStyle(.secondary) }
                        Button("Uninstall…") { askUninstall() }.disabled(store.setupBusy != nil)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { store.refreshHealth(); store.checkForUpdateIfDue() }
    }

    private var updateStatus: String {
        if let problem = store.updateProblem { return problem }
        if let progress = store.updateProgress { return progress }
        if store.updateChecking { return L("Checking for updates…") }
        if let update = store.update {
            return store.canUpdateItself
                ? L("Version \(update.version) is available.")
                : L("Version \(update.version) is available. This copy of NTFS Drives was signed without a certificate, so it cannot tell whether an update is genuine and does not update itself. Get the new version from the project's page.")
        }
        if let checked = store.updateChecked {
            return L("Up to date. Last checked \(checked.formatted(date: .abbreviated, time: .shortened)).")
        }
        return L("Not checked yet.")
    }

    private func askUninstall() {
        guard Ask.confirm(title: L("Remove NTFS Drives from this Mac?"),
                          message: L("Your NTFS drives are ejected first. Afterwards macOS opens them read-only again. You will be asked for your Mac password."),
                          button: L("Uninstall")) else { return }
        store.uninstall { removed, problem in
            guard removed else {
                if let problem {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = L("NTFS Drives was not removed")
                    alert.informativeText = problem
                    alert.runModal()
                }
                return
            }
            let alert = NSAlert()
            alert.messageText = L("NTFS Drives was removed")
            alert.informativeText = L("Drag NTFS Drives from the Applications folder to the Trash to finish. macFUSE was left installed; it can be removed in System Settings → General → Login Items & Extensions, or with its own uninstaller.")
            alert.runModal()
            NSApp.terminate(nil)
        }
    }

    private func symbol(_ level: String) -> String {
        switch level {
        case "ok": return "checkmark.circle.fill"
        case "warn": return "exclamationmark.triangle.fill"
        default: return "xmark.circle.fill"
        }
    }

    private func tint(_ level: String) -> Color {
        switch level {
        case "ok": return .green
        case "warn": return .orange
        default: return .red
        }
    }
}
