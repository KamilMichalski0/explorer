# Explorer

A Windows Explorer-style file manager for macOS, written in Swift with AppKit and no
dependencies. Finder stays for the desktop and Open/Save dialogs; Explorer is for
browsing and managing files the Windows way.

## Features

- **Address bar** you can type or paste a path into (`~` works, Tab completes folder
  names, Esc reverts). Back, Forward and Up buttons.
- **Folder tree** on the left (Favorites and Locations), loaded lazily, always expanded
  to the folder you are in.
- **List view** with Name, Date Modified, Type and Size columns, folders first, click
  a header to sort, alternating rows, status bar with item and selection counts.
- **Windows keys**: Return opens, F2 renames (the name is selected without the
  extension), Delete moves to the Trash, Space shows Quick Look, Option+Left / Right / Up
  go back / forward / up.
- **Cut, copy, paste** files with Cmd+X / Cmd+C / Cmd+V, also to and from Finder.
  Name clashes get " (2)", " (3)"...
- **Right-click menu**: Open, Open With, Cut, Copy, Paste into Folder, Copy Path,
  Rename, Move to Trash, Open in Terminal, Show in Finder; on empty space New Folder,
  New Text Document, Paste, Refresh, Show Hidden Files.
- **Drag and drop** within the app, onto tree folders, and to or from other apps
  (same disk moves, another disk or Option copies).
- **Windows 11-style tabs** in the title bar: folder icon and name, close button, "+" for a
  new tab (opens Home), drag to reorder, drag a tab out of the strip in any direction and a new window
  follows the pointer at once; drop it on another Explorer window's tabs to merge (like Chrome);
  dragging the only tab moves the window, middle-click to close, right-click for Duplicate /
  Close Other Tabs / Close Tabs to the Right. Middle-click a folder or use "Open in New Tab"
  to open it in a background tab. Each tab keeps its own history, selection and scroll position.
  Cmd+T new tab, Cmd+W close tab, Ctrl+Tab / Ctrl+Shift+Tab switch, Cmd+1...9 pick a tab.
- Folders opened from outside (`open`, Open With, the Finder redirect) open as a new tab in the
  most recently used window, like links in Chrome; a new window only when none is open.
- Search field filters the current folder. New window with Cmd+N.
- **Cmd+Option+E** anywhere opens a new Explorer window (like Win+E).
- **Yellow folders** in the Windows colour scheme, with small glyphs on special folders
  (home, Desktop, Documents, Downloads, Applications, iCloud...), and a matching app icon -
  all drawn in code (`Sources/FolderArt.swift`).
- Live refresh when files change, remembers the last folder, window size and columns.
- `pl-spartcom-explorer://reveal?path=<path>` opens the folder containing `<path>` with it
  selected. The companion app FinderExplorer uses it to send folders that
  Finder opens to Explorer.
- Menu and UI follow the system language (English and Polish included).

## Installation

Requires macOS 13+ and the Xcode command line tools (`xcode-select --install`).

```sh
./make-cert.sh   # once: a local signing certificate, so folder access survives rebuilds
./build.sh       # builds, installs to /Applications and opens it
```

Run in the background from login, so Cmd+Option+E always works:

```sh
cp pl.spartcom.explorer.plist ~/Library/LaunchAgents/
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/pl.spartcom.explorer.plist
```

macOS asks once for access to Desktop, Documents and Downloads. Some system folders
need Full Disk Access (System Settings → Privacy & Security).

Settings without UI (`defaults write pl.spartcom.explorer <key> <value>`):
`terminalApp` - path of the terminal used by "Open in Terminal" (default Terminal.app).

## Code

- `Sources/Model.swift` - file items, file operations, clipboard with cut, folder watching
- `Sources/Sidebar.swift` - folder tree, drag and drop rules
- `Sources/FileList.swift` - list, keys, rename, context menu, Quick Look
- `Sources/BrowserWindow.swift` - window, address bar, navigation, search, status bar
- `Sources/FolderArt.swift` - yellow folder icons and the app icon
- `Sources/Tabs.swift` - the tab strip
- `Sources/main.swift` - app, menu bar, windows, global shortcut

`Explorer --snapshot out.png [folder] [more folders as tabs]` captures its own window as it
appears on screen and quits (an app may capture its own windows without the Screen Recording
permission), handy for checking the UI.

## License

MIT
