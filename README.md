# ntfsrw

Read and write NTFS external drives on macOS, without Paragon.

It comes as a menu bar app, **NTFS Drives**, and a command, `ntfsrw`. Underneath are [ntfs-3g](https://github.com/tuxera/ntfs-3g), the NTFS driver Linux has used for years, and [macFUSE](https://macfuse.github.io), which lets it run on macOS without a kernel extension.

## Install

1. Install [macFUSE](https://macfuse.github.io).
2. Download `NTFS-Drives-<version>.zip` from [Releases](https://github.com/ivangong24/ntfs-rw/releases) and open **NTFS Drives**.
3. Click **Install** in its menu bar panel. It moves itself to the Applications folder and asks for your Mac password once.

macOS does not know the developer of this app, so the first time you open it, allow it under **System Settings → Privacy & Security → Open Anyway**. If macOS asks about macFUSE, allow it under **System Settings → General → Login Items & Extensions → File System Extensions**.

### From source

```sh
git clone https://github.com/ivangong24/ntfs-rw.git
cd ntfs-rw
./install.sh
```

This needs the Xcode Command Line Tools and [Homebrew](https://brew.sh), with `brew install autoconf automake libtool pkgconf`. The script builds the driver and the app, installs macFUSE if it is missing, asks for your Mac password once, and runs a self-test on a throwaway disk image.

## Use

Plug in an NTFS drive and click the drive icon in the menu bar. Every drive has a card with:

- **Make Writable**, **Open in Finder** and **Eject**
- **⋯** for Switch to Read-Only, First Aid, Rename, Speed Test, and Details and Tools
- **Unlock…** on a BitLocker drive (password or recovery key; it is never stored)

The magnifying glass finds files by name. With **Make drives writable automatically** on, a drive is ready a few seconds after you plug it in.

**Always eject before unplugging**, in the app, in Finder or with `ntfsrw eject`.

The same from Terminal:

| Command | What it does |
| --- | --- |
| `ntfsrw` | Make every plugged-in NTFS drive writable |
| `ntfsrw status` | List the drives and whether each is writable |
| `ntfsrw eject [name]` | Finish writing and eject |
| `ntfsrw ro [name]` | Keep a drive read-only |
| `ntfsrw unlock <name>` | Unlock a BitLocker drive |
| `ntfsrw check <name>` | First Aid: look, change nothing |
| `ntfsrw auto on` / `off` | Automatic mode |
| `ntfsrw help` | All commands |

## Good to know

- **A drive stays read-only when Windows left it hibernated** (Fast Startup). Shut Windows down fully, or let First Aid discard the hibernated session.
- **Two names that differ only in capital letters** (`Report.txt`, `report.txt`) are not allowed in one folder, because Windows can open only one of them. The switch is in Settings → General.
- **Keep a backup** of anything irreplaceable, as with any third-party file system driver.
- The app and the command come in English and Simplified Chinese (简体中文).

## Update

The app asks GitHub once a day for a newer release. When there is one, click **Update** in **Settings → Status** or in the menu bar panel. A copy built from source is updated with `git pull` and `./install.sh`.

## Uninstall

**Settings → Status → Uninstall…** in the app, or `./uninstall.sh` in the source folder. macFUSE is left installed.

## More

[docs/details.md](docs/details.md) has the rest: every feature and command, ejecting, speed, Finder windows, how it works, adding a language, publishing a release, and why it needs macFUSE.

## License

GPL, version 2 or later: see [`LICENSE`](LICENSE) and [the details](docs/details.md#license). Copyright © 2026 ivangong24. There is no warranty.
