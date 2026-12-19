-- Finder opens macFUSE volumes like disk images: no sidebar, icon view.
-- ntfsrw normally prevents that with a Finder settings file on the drive (see
-- finder_settings in ntfsrw). This is the fallback for a drive where that file
-- is not in effect: it gives each newly opened bare window of a drive's top
-- level the look of an ordinary folder window, once, and then leaves it alone.
-- A window that already has its toolbar is never touched.
--
-- argv: 1 = view to apply ("list view", "column view" or "")
--       2 = comma-separated ids of windows already handled
--       3… = mount points of the drives
-- returns: comma-separated ids of the drive windows that are open now
on run argv
    set wantedView to item 1 of argv
    set handled to "," & (item 2 of argv) & ","
    set roots to {}
    repeat with i from 3 to count of argv
        set p to item i of argv
        if p does not end with "/" then set p to p & "/"
        set end of roots to p
    end repeat
    set openIds to ""
    tell application "Finder"
        repeat with i from 1 to (count of Finder windows)
            try
                set w to Finder window i
                set p to POSIX path of ((target of w) as alias)
                if roots contains p then
                    set wid to (id of w) as text
                    if handled does not contain ("," & wid & ",") then
                        if toolbar visible of w is false then
                            set toolbar visible of w to true
                            if wantedView is "list view" then set current view of w to list view
                            if wantedView is "column view" then set current view of w to column view
                        end if
                    end if
                    if openIds is not "" then set openIds to openIds & ","
                    set openIds to openIds & wid
                end if
            end try
        end repeat
    end tell
    return openIds
end run
