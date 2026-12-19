#!/usr/bin/env python3
"""Regenerate share/finder/*.DS_Store.

macFUSE's kext-free mode presents a drive to macOS through a virtual disk
image, and Finder opens such a volume like a .dmg: a bare window without
sidebar or toolbar, in icon view. Finder does honour a .DS_Store in the root
of the volume, read when the volume is mounted. These are the smallest files
that make it open an ordinary window: toolbar and sidebar on, in one of the
four view styles (named as in Finder's FXPreferredViewStyle preference).
No window position or size is stored, so Finder uses its own.

ntfsrw copies the matching file to a drive when it makes it writable, unless
the drive already has a .DS_Store that is not one of these.

Only needed when changing the files; they are checked in. Requires the
`ds_store` package (pip install ds_store).
"""
import os
import ds_store

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "..", "share", "finder")
WINDOW = {
    "ShowSidebar": True,
    "ShowToolbar": True,
    "ShowStatusBar": False,
    "ShowPathbar": False,
    "ShowTabView": False,
    "ContainerShowSidebar": True,
    "SidebarWidth": 168,
}

os.makedirs(OUT, exist_ok=True)
for style in ("Nlsv", "clmv", "icnv", "glyv"):      # list, column, icon, gallery
    path = os.path.join(OUT, style + ".DS_Store")
    if os.path.exists(path):
        os.remove(path)
    with ds_store.DSStore.open(path, "w+") as d:
        d["."]["bwsp"] = WINDOW
        d["."]["vSrn"] = ("long", 1)
        d["."]["vstl"] = ("type", style.encode())
    print(path, os.path.getsize(path), "bytes")
