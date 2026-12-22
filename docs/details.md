# ntfsrw in detail

Everything the [README](../README.md) leaves out: every feature and command, what to expect from a drive, how it works, and how to publish a release.

- [Install and uninstall](#install-and-uninstall)
- [Use](#use)
- [Updates](#updates)
- [Good to know](#good-to-know)
- [Languages](#languages)
- [How it works](#how-it-works)
- [Releases](#releases)
- [Why not a native FSKit module?](#why-not-a-native-fskit-module)
- [License](#license)

## Install and uninstall

**From the app.** Open `NTFS Drives.app` and click **Install** in its menu bar panel (or **Update**, when the app carries a newer driver than the one installed). The app copies itself to the Applications folder, asks for your Mac password once, and installs the driver it carries inside itself. No Terminal needed. If macFUSE is missing, the panel says so and links to its download page first.

**From source.** `./install.sh` in the folder with the source builds the driver and the app, asks for your Mac password once, runs a write/verify self-test on a throwaway disk image, and only then offers to turn on automatic mode. Both ways run the same root step (`app/Resources/install-root.sh`).

**Uninstall.** **Settings → Status → Uninstall…** in the app, or `./uninstall.sh` in the folder with the source. Either removes the driver, the helper, the command line tool, the launch agent and the settings. macFUSE is left installed. Your drives are ejected first; if one cannot be (a file on it is open), nothing is removed and you are told, because taking the driver away from a drive it is still writing to would lose data.

## Use

**Menu bar app.** `NTFS Drives` puts a drive icon in the menu bar. Click it for a panel with one card per NTFS drive: its name, free space, whether it is *Read & Write* or *Read-Only*, and buttons for **Make Writable**, **Open in Finder** and **Eject** (the **⋯** menu has **Switch to Read-Only**, **First Aid**, **Rename**, **Speed Test** and **Details and Tools**). Problems are explained right on the card, with a **First Aid** button where that can help.

**BitLocker.** A drive encrypted with Windows BitLocker shows up with a lock badge and a **Locked** pill; macOS cannot read it on its own. Click **Unlock…**, type the drive's password (or switch to a 48-digit recovery key), and it is decrypted and mounted read-write like any other NTFS drive — nothing on the disk is ever written in the clear. The key is checked before mounting and is never stored: it is passed to the driver over a pipe for that one mount, so a drive that was ejected, unplugged or switched to read-only is locked again. First Aid and Rename are not available for BitLocker drives. From the terminal: `ntfsrw unlock <name>`. Decryption uses the open-source [dislocker](https://github.com/Aorimn/dislocker) library, built into the driver so there is just one ordinary mount.

**Search.** The magnifying glass in the panel (or **Search Files…** in a drive's **⋯** menu) opens a window that finds files and folders by name as you type. It reads the drive's file table directly instead of walking folders, so a drive with a few hundred thousand files is ready in about a second. Several words narrow the search, case and accents are ignored, and `*` and `?` make a pattern (`*.jpg`). Double-click a result to show it in Finder. Nothing is saved; the list is read again each time the window opens, and the ↻ button reads it again to pick up new files.

**Settings** (the gear in the panel) has three tabs:

- **General** — automatic mode, open a Finder window when a drive becomes writable, notifications, opening drives like ordinary folders in Finder, refusing names that Windows cannot tell apart, the desktop icon, open at login, language.
- **Drives** — per drive: what it is and how it is connected (with a warning when a USB 2.0 port or cable is the bottleneck), its health as the drive itself reports it (S.M.A.R.T., temperature, wear), its format, and whether to make it writable when connected or always keep it read-only. And the tools:
  - **First Aid** looks at the drive without changing anything: did Windows shut it down properly, is Windows hibernated on it, do the file table and its backup agree, has Windows asked for a disk check. **Repair** then fixes what can be fixed on a Mac. A hibernated Windows session is only discarded after a separate, explicit confirmation.
  - **Rename** writes the new name to the drive and reads it back.
  - **Speed Test** measures large-file reads and writes, random 4 KB reads and writes, and creating and deleting small files, in a hidden folder that is removed afterwards.
  - **Erase** turns the drive into an empty NTFS drive. Other external drives (ExFAT, FAT, Mac OS Extended) are listed below with **Erase as NTFS**. Internal disks are never offered.
- **Status** — the version and **Software Update**, what is installed, a one-click self-test, the log, and **Uninstall**.

Writable drives show a blue "NTFS" drive icon on the desktop and in Finder instead of macFUSE's grey "FUSE" one. The icon is served by the driver; nothing is saved onto the drive.

With automatic mode on, plug the drive in and wait a few seconds for the "ready" notification.

**Terminal.** The same actions are available as commands:

| Command | What it does |
| --- | --- |
| `ntfsrw` | Make every plugged-in NTFS drive writable |
| `ntfsrw status` | Show drives and whether each is read-write or read-only |
| `ntfsrw unlock <name>` | Unlock a BitLocker drive (asks for the password or recovery key) and mount it |
| `ntfsrw open <name>` | Open the drive in Finder with the sidebar and your default view |
| `ntfsrw eject [name]` | Flush, unmount and eject — use this before unplugging |
| `ntfsrw ro [name]` | Put a drive back on Apple's read-only driver and keep it there |
| `ntfsrw policy <name> rw\|ro` | Remember whether automatic mode should make this drive writable |
| `ntfsrw auto on` / `off` | Toggle automatic mode |
| `ntfsrw info [name]` | Connection, health (S.M.A.R.T., temperature) and format details |
| `ntfsrw check <name>` | First Aid, look only: nothing is changed |
| `ntfsrw repair <name>` | First Aid, fix. Add `--discard-hibernation` to throw away a hibernated Windows session |
| `ntfsrw rename <name> <new name>` | Rename the drive |
| `ntfsrw format <volume> <name>` | **Erase** an external volume and make it an empty NTFS drive (asks first) |
| `ntfsrw find <name> <words>` | Find files and folders by name; `*` and `?` make a pattern, like `*.jpg` |
| `ntfsrw speedtest <name>` | Measure the drive's speed |
| `ntfsrw doctor` | Check the installation |
| `ntfsrw selftest` | Re-run the write/verify test (never touches real drives) |

## Updates

Once a day the app asks GitHub for the newest release of this project (switch that off, or ask at once with **Check Now**, in **Settings → Status**). When there is a newer one, an **Update** button appears there and in the menu bar panel: it downloads the new app, checks it, puts it in the place of the old one and opens it again; the new app then updates the driver, which is where your Mac password is asked for. A release is only installed if it is signed with the same certificate as the copy you are running (see [Releases](#releases)); a copy that was built without a certificate says that a newer version exists and leaves it at that.

## Good to know

- **Always eject before unplugging**, using **Eject** in the menu bar app or `ntfsrw eject`. Both wait for the driver to finish writing. Pulling a writable NTFS drive mid-write can corrupt it, same as on Windows.
- **Ejecting takes a second, and Finder's eject is looked after.** macFUSE's kext-free mode runs a process of its own for every mounted drive. Whenever macOS synchronises the volume — before every unmount, and Finder does it once more before that — this process takes a time that grows with the square of the number of files it has seen there (macFUSE 5.5.0: half a minute for 6 000 files, hours after a big copy), and Finder does not respond meanwhile. So **Eject** in the app and `ntfsrw eject` do not ask macOS to unmount: they check that no program has a file open on the drive, stop macFUSE's process for it, and wait for the driver to finish writing and close the volume. An eject in Finder is noticed and finished the same way within a few seconds, whether the menu bar app is open or not: with every mount the tool starts the app's program once more without an icon, and that stays in the background for as long as a drive is mounted. The drive itself is then ejected as well, which Finder cannot do for these volumes (it would otherwise stay connected with nothing mounted, and automatic mode would make it writable again later); if another volume of that disk is in use it stays connected, and is left alone until you plug it in again or mount it yourself. Logging out, restarting and shutting down are looked after the same way: once the apps and Finder have quit, the mounts are ended before macOS unmounts them its own way (a shutdown used to wait for that, 25 seconds for a drive that had hardly been used). Without the app installed (the command line tool alone) there is nobody to do either: eject with `ntfsrw eject` first. If a program still has a file open the drive is not ejected and the program is named. To go back to ordinary unmounts: `defaults write com.ntfsrw.menu quickEject -bool false`.
- **Every mount is checked with a real write.** A drive only shows as *Read & Write* after a test file could be created on it and removed again.
- **"Windows left this drive hibernated"** — Windows Fast Startup leaves NTFS in a state that is unsafe to write. `ntfsrw` falls back to read-only and says why. Fix it in Windows with a full shut down (`shutdown /s /f /t 0`); or, if nothing in that Windows session matters, let First Aid discard it.
- **A drive Windows did not shut down cleanly** (unplugged without ejecting, a crash) is made writable as usual; its unfinished Windows journal is discarded in the process, as ntfs-3g has always done. First Aid tells you when that is the case before you decide.
- **Unplugged without ejecting.** If a writable drive disappears, the app clears away what is left of the mount and tells you. Run First Aid on it next time.
- **Names that differ only in capital letters.** NTFS keeps `Report.txt` and `report.txt` apart, and so does this driver, but Windows does not: of two such names in one folder it can open only one. So the second of two such names is not created; a copy or a save that would make one fails (Finder: “The operation can’t be completed”, error −50; Terminal: “Invalid argument” or “File exists”). Renaming `Report.txt` to `report.txt` works, and pairs that are on a drive already stay as they are. Names are still matched exactly on the Mac: `report.txt` does not open `Report.txt`. Switch the rule off in Settings → General.
- **What First Aid is not.** It repairs the file table backup and the boot sector backup, resets the journal and sets or clears the disk-check mark. It is not `chkdsk`: for real damage it says so and asks you to run `chkdsk /f` on a Windows PC.
- macFUSE's FSKit backend is newer than its kernel extension. Keep a backup of anything irreplaceable, as you would with any third-party file system driver.
- **Finder windows.** macFUSE's kext-free mode presents each drive to macOS through a small virtual disk image, so Finder would open it the way it opens a `.dmg`: no sidebar, icon view. To get an ordinary window straight away, `ntfsrw` keeps a small Finder settings file (`.DS_Store`, 16 KB, hidden on Windows too) in the top level of the drive: sidebar and toolbar on, in your default Finder view. Finder reads it when the drive is mounted, so the first time a drive is used it is mounted twice (a few seconds longer). A `.DS_Store` that is already on the drive is never touched. A view you switch to by hand lasts until the drive is ejected. Turn this off in Settings → General → Finder; the file is then removed the next time the drive is made writable.
- **Speed.** The driver reads and writes through the raw disk device with its own read-ahead (four requests at a time, the way NVMe drives like it), write-behind and a small cache for NTFS's own structures; macOS's buffered device is limited to a few hundred MB/s whatever the drive. On a 40 Gb/s NVMe enclosure this measured 1.1–3.0 GB/s reading, depending on where the file lies on the drive, and 1.5–2.0 GB/s writing large files (0.2–0.5 GB/s without it). Expect it to vary: these drives slow down when they get warm, and every request still passes from macOS through macFUSE to a user-space program and back. To go back to the buffered device: `defaults write com.ntfsrw.menu fastIO -bool false`, then eject and reconnect.
- Files and folders whose name starts with a dot (`.DS_Store`, `._…`, `.Spotlight-V100`, …) are created with the Windows *hidden* attribute, so the Mac's housekeeping files do not clutter the drive on Windows.
- **Permissions macOS may ask for:** access to removable volumes, and control of Finder (used by **Open in Finder**, and as a fallback for a drive that carries its own `.DS_Store`). Because the app is not signed with a developer certificate, macOS forgets these when the app is rebuilt; the installer only rebuilds it when its source changed. If you rebuild often, run `tools/make-signing-cert.sh` once: it makes a signing certificate of your own in your login keychain, the build uses it from then on, and the app keeps one identity (and its permissions) from build to build.
- Finder tags and other extended attributes are stored as NTFS named streams, which Windows ignores. Files Windows marks hidden (`$RECYCLE.BIN`, `System Volume Information`, …) are hidden in Finder too.

## Languages

The app and the `ntfsrw` command come in English and Simplified Chinese (简体中文). Both follow the language of macOS; **Settings → General → Language** picks one by hand, and the command follows that choice too. Columns of `ntfsrw status`, `info` and `speedtest`, and the help text, stay in English.

To add a language, add two files and run `tests/localization.sh`, which lists anything left untranslated:

- `app/Resources/<language>.lproj/Localizable.strings` for the app (copy `zh-Hans.lproj`; the keys are the English texts), plus a line in `Language.all` in `app/Sources/Localization.swift` and the language code in `CFBundleLocalizations` in `app/build-app.sh`;
- `share/locale/<language>.txt` for the command's messages (copy `zh-Hans.txt`).

## How it works

`ntfsrw` is a thin wrapper around two established open-source pieces. ntfs-3g, built from the official source and checksum-verified, does the reading and writing. macFUSE lets it run on macOS; its FSKit backend is used, so there is no kernel extension and no trip to Recovery mode. `ntfsrw` itself only does the tedious part: swap Apple's read-only mount for a writable one, and put things back cleanly.

1. `diskutil unmount` releases Apple's read-only mount.
2. `/usr/local/ntfs-rw/libexec/ntfsrw-grant` (the only part that runs as root) hands your user the device node for that one partition. It refuses anything that is not an external NTFS volume, an external ExFAT volume (which `ntfsrw format` needs in order to erase one as NTFS) or an external BitLocker volume. Because macOS keeps the device of an unrecognised volume to root, the helper is also what tells whether a volume is BitLocker: it reads the first sector and answers yes or no. `tests/grant.sh` checks these rules, and `tests/cli.sh` checks the command line tool; neither needs root or mounts anything through macFUSE.
3. `ntfs-3g` mounts the partition at `/Volumes/<name>` as your user.

Five patches are applied to ntfs-3g at build time (see `patches/README`): mount a disk device without running as root, use a custom volume icon, hide Windows-hidden files in Finder, fast I/O through the raw device, and a BitLocker I/O layer that decrypts through dislocker so the rest of the driver sees an ordinary NTFS volume. The raw-device one is the only sizeable one of the first four; `tests/rawio-fuzz.sh` checks it byte for byte against an in-memory model on a scratch RAM disk, including under the thread and address sanitizers. For BitLocker, `ntfsrw` uses the `ntfsbde` helper to detect the volume and verify the key (in a forked child, so the crash-prone library can never take the tool down with it) before mounting.

While the menu bar app is running it also shortens the wait after plugging in: it registers with Disk Arbitration to approve mounts of external NTFS volumes, holds back macOS's own read-only mount, and runs `ntfsrw automount <disk>` at once (about 3 s until the drive is writable, nearly all of it macFUSE bringing the volume up). Drives you keep read-only, and drives that could not be made writable, are left to macOS as before. Turn on **Open NTFS Drives at login** to have this all the time; without the app the launch agent below does the job a few seconds later. To switch the shortcut off: `defaults write com.ntfsrw.menu fastMount -bool false`.

Automatic mode is a per-user launch agent (`~/Library/LaunchAgents/com.ntfsrw.automount.plist`) that fires whenever a volume appears. It starts the app's own binary with `--automount`, which runs `ntfsrw automount`; started as a bare shell script, macOS's privacy system refuses to let it change disk access. Log: `~/Library/Logs/ntfsrw.log`.

## Releases

For whoever publishes the app. A release on GitHub is what the **Update** button installs, and copies of the app recognise a genuine one by its signature, so:

1. Once: `tools/make-signing-cert.sh` makes the signing certificate. Every release has to be signed with this same one, so keep it and a backup of it (Keychain Access can export it). If it is lost, copies in use refuse every later release and have to be replaced by hand.
2. Raise `VERSION` in `ntfsrw`, commit and push.
3. `tools/make-release.sh` builds everything and writes `NTFS-Drives-<version>.zip` (the app, with the driver in it) and its signature `NTFS-Drives-<version>.zip.sig` into `.build/release/`, then prints the `gh release create` command that publishes the two.

The app reads `https://api.github.com/repos/ivangong24/ntfs-rw/releases/latest` without signing in, so it only sees releases of a public repository (the address is `Update.repository` in `app/Sources/Updater.swift`). It takes a release that has a higher version, both files, and an archive that passes `codesign` against the running app's own requirement ("com.ntfsrw.menu, signed with this certificate") before anything is unpacked; the app inside is checked the same way once it lies next to the one it replaces. `tests/update.sh` plays this through with throwaway certificates and local files: a good release, a changed archive, another signer, an old release offered as new, a copy signed ad hoc.

## Why not a native FSKit module?

`ntfsrw` already runs on Apple's FSKit, through macFUSE's module; nothing here uses a kernel extension. A module of its own would remove the macFUSE dependency, but macOS only runs a file system module whose signature is backed by an Apple Developer account: a self-built module that claims the FSKit entitlement is killed at launch ("adhoc signed but contains restricted entitlements"). That is the trade: this project can be built, changed and installed by anyone, at the price of one extra component.

## License

`ntfsrw` and NTFS Drives are free software under the GNU General Public License, version 2 or (at your option) any later version. The text is in [`LICENSE`](../LICENSE). Copyright © 2026 ivangong24. There is no warranty.

It is the licence of what this project is built from, and what a release carries in built form:

- [ntfs-3g](https://github.com/tuxera/ntfs-3g) — GPL, version 2 or later. The files in `patches/` are changes to it, and `tools/ntfsfind.c` is built on its library.
- [dislocker](https://github.com/Aorimn/dislocker) — GPL, version 2 or later.
- [Mbed TLS](https://github.com/Mbed-TLS/mbedtls) — Apache 2.0 or GPL version 2 or later, used here under the GPL.

The source of a release is this repository at the release's tag: `build.sh` and `build-bde.sh` fetch exactly the versions of the three that were built, by checksum. macFUSE is not part of this project or of a release; it is installed separately and has a licence of its own.
