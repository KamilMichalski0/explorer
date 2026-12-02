// App: menu bar, windows and tabs, the global Cmd+Option+E shortcut (like Win+E).
// Started with --background (login agent) it waits without a window or Dock icon.
import AppKit
import Carbon
import ScreenCaptureKit

private var hotKeyAction: (() -> Void)?

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windows: [BrowserWindowController] = []
    private var hotKey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ note: Notification) {
        Log.trim()
        Log.write("launch \(CommandLine.arguments.dropFirst().joined(separator: " "))")
        installExitLogging()
        buildMainMenu()
        registerHotKey()
        if CommandLine.arguments.contains("--background") {
            NSApp.setActivationPolicy(.accessory)
        } else {
            openWindow()
        }
        snapshotIfRequested()
    }

    /// Developer aid: `Explorer --snapshot <file.png> [folder] [more folders as tabs]` captures its own
    /// window as it appears on screen (ScreenCaptureKit, own windows need no permission) and quits.
    private func snapshotIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return }
        let out = URL(fileURLWithPath: args[i + 1])
        if i + 2 < args.count { windows.last?.navigate(to: URL(fileURLWithPath: args[i + 2])) }
        for extra in args.dropFirst(i + 3) { windows.last?.openInNewTab(URL(fileURLWithPath: extra)) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            guard let number = NSApp.windows.first(where: { $0.isVisible && $0.contentView != nil })?.windowNumber
            else { exit(1) }
            SCShareableContent.getCurrentProcessShareableContent { content, error in
                guard let scw = content?.windows.first(where: { $0.windowID == CGWindowID(number) }) else {
                    FileHandle.standardError.write("snapshot: \(String(describing: error))\n".data(using: .utf8)!)
                    exit(1)
                }
                let cfg = SCStreamConfiguration()
                cfg.width = Int(scw.frame.width * 2)
                cfg.height = Int(scw.frame.height * 2)
                cfg.ignoreShadowsSingleWindow = true
                SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: scw),
                                                 configuration: cfg) { image, error in
                    guard let image else {
                        FileHandle.standardError.write("snapshot: \(String(describing: error))\n".data(using: .utf8)!)
                        exit(1)
                    }
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?.write(to: out)
                    exit(0)
                }
            }
        }
    }

    func applicationWillTerminate(_ note: Notification) { Log.write("terminate (quit)") }

    /// Records how the process ends, so a vanished window can be explained afterwards.
    private func installExitLogging() {
        atexit { Log.write("exit") }
        for sig in [SIGTERM, SIGHUP, SIGINT] {
            signal(sig, SIG_IGN)
            let src = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            src.setEventHandler {
                Log.write("signal \(sig) from another process")
                exit(128 + sig)
            }
            src.resume()
            signalSources.append(src)
        }
    }
    private var signalSources: [DispatchSourceSignal] = []

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { openWindow() }
        return true
    }

    /// `open -a Explorer /some/folder` and "Open With > Explorer".
    func application(_ app: NSApplication, open urls: [URL]) {
        for url in urls {
            // pl-spartcom-explorer://reveal?path=/x/y opens /x with y selected (sent by FinderExplorer
            // for "Show in Finder", where y may itself be a folder).
            if url.scheme == "pl-spartcom-explorer", url.host == "reveal",
               let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                   .queryItems?.first(where: { $0.name == "path" })?.value {
                let item = URL(fileURLWithPath: path)
                openFromOutside(item.deletingLastPathComponent(), selecting: [item])
                continue
            }
            if FS.isDirectory(url) { openFromOutside(url) }
            else { openFromOutside(url.deletingLastPathComponent(), selecting: [url]) }
        }
    }

    /// A folder sent from outside (Finder redirect, `open`, Open With): a new tab in the most
    /// recently used window, like a link in Chrome; a new window only when there is none.
    private func openFromOutside(_ url: URL, selecting: [URL] = []) {
        let front = NSApp.orderedWindows.compactMap { w in windows.first { $0.window === w } }.first
            ?? windows.last
        guard let wc = front, let w = wc.window else { openWindow(at: url, selecting: selecting); return }
        NSApp.setActivationPolicy(.regular)
        if w.isMiniaturized { w.deminiaturize(nil) }
        wc.openTabInFront(url, selecting: selecting)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: Windows

    @discardableResult
    func openWindow(at url: URL? = nil, selecting: [URL] = []) -> BrowserWindowController {
        NSApp.setActivationPolicy(.regular)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let start = url ?? Settings.lastFolder.flatMap { FS.isDirectory($0) ? $0 : nil } ?? home
        let wc = BrowserWindowController(url: start)
        if !selecting.isEmpty { wc.navigate(to: start, record: false, selecting: selecting) }
        wc.onClose = { [weak self] closed in
            self?.windows.removeAll { $0 === closed }
            if self?.windows.isEmpty == true { NSApp.setActivationPolicy(.accessory) }
        }
        wc.onTearOffTab = { [weak self] state, point, grabX in self?.tearOffWindow(state, at: point, grabX: grabX) }
        wc.onCarryWindow = { [weak self] carried, point in
            guard let self, let w = carried.window else { return nil }
            let topLeft = NSPoint(x: w.frame.minX, y: w.frame.maxY)
            return WindowCarrier(app: self, carried: carried, offset: NSPoint(x: point.x - topLeft.x, y: topLeft.y - point.y))
        }
        if let last = windows.last?.window, let w = wc.window {
            w.setFrameTopLeftPoint(w.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
        }
        windows.append(wc)
        wc.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
        return wc
    }

    /// A tab dragged out of a window: a new window appears at once with the tab under the pointer.
    private func tearOffWindow(_ state: TabState, at point: NSPoint, grabX: CGFloat) -> TabCarrier? {
        let wc = openWindow(at: state.url)
        wc.adopt(state)
        // Offset from the window's top left corner to the pointer: the grab point in the first tab.
        let offset = NSPoint(x: wc.tabStripLeadingInset + grabX, y: TabBarView.tabHeight / 2 + 6)
        let carrier = WindowCarrier(app: self, carried: wc, offset: offset)
        carrier.move(to: point)
        return carrier
    }

    /// The Explorer window whose tab strip is under a screen point, other than `excluded`.
    func stripTarget(at point: NSPoint, excluding excluded: BrowserWindowController) -> BrowserWindowController? {
        windows.first { wc in
            wc !== excluded && wc.window?.isVisible == true && wc.window?.isMiniaturized == false
                && (wc.tabStripScreenRect?.insetBy(dx: 0, dy: -8).contains(point) ?? false)
        }
    }

    @objc func newWindow(_ sender: Any?) { openWindow() }

    // MARK: Global shortcut

    private func registerHotKey() {
        hotKeyAction = { [weak self] in self?.openWindow() }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            DispatchQueue.main.async { hotKeyAction?() }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x4558_504C), id: 1)   // "EXPL"
        RegisterEventHotKey(UInt32(kVK_ANSI_E), UInt32(cmdKey | optionKey), id,
                            GetApplicationEventTarget(), 0, &hotKey)
    }

    // MARK: Menu bar

    /// Cmd+Shift+] / [ (macOS habit) and Cmd+1...9: work from the keyboard, not shown in the menu.
    private func hiddenTabShortcuts() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        func hidden(_ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags, tag: Int = 0) {
            let i = NSMenuItem(title: "", action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.tag = tag
            i.isHidden = true
            i.allowsKeyEquivalentWhenHidden = true
            items.append(i)
        }
        hidden(#selector(BrowserWindowController.nextTab(_:)), "]", [.command, .shift])
        hidden(#selector(BrowserWindowController.previousTab(_:)), "[", [.command, .shift])
        for n in 1...9 { hidden(#selector(BrowserWindowController.selectTabByNumber(_:)), "\(n)", .command, tag: n) }
        return items
    }

    private func buildMainMenu() {
        let main = NSMenu()
        func submenu(_ titleKey: String, _ items: [NSMenuItem]) -> NSMenu {
            let holder = NSMenuItem()
            let menu = NSMenu(title: L(titleKey))
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
            return menu
        }
        func item(_ key: String, _ action: Selector, _ eq: String = "",
                  _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: L(key), action: action, keyEquivalent: eq)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }
        let up = String(UnicodeScalar(NSUpArrowFunctionKey)!)
        let backspace = String(UnicodeScalar(NSBackspaceCharacter)!)

        _ = submenu("Explorer", [
            item("app.about", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
            .separator(),
            item("app.hide", #selector(NSApplication.hide(_:)), "h"),
            item("app.hideOthers", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            item("app.showAll", #selector(NSApplication.unhideAllApplications(_:))),
            .separator(),
            item("app.quit", #selector(NSApplication.terminate(_:)), "q"),
        ])
        _ = submenu("menu.file", [
            item("file.newWindow", #selector(newWindow(_:)), "n", target: self),
            item("file.newTab", #selector(BrowserWindowController.newTab(_:)), "t"),
            item("menu.newFolder", #selector(BrowserWindowController.newFolder(_:)), "n", [.command, .shift]),
            item("menu.newTextFile", #selector(BrowserWindowController.newTextFile(_:)), "n", [.command, .option]),
            .separator(),
            item("menu.trash", #selector(BrowserWindowController.moveToTrash(_:)), backspace),
            item("menu.terminal", #selector(BrowserWindowController.openTerminalHere(_:))),
            item("menu.showInFinder", #selector(BrowserWindowController.showInFinder(_:))),
            .separator(),
            item("tab.close", #selector(BrowserWindowController.closeTab(_:)), "w"),
            item("file.close", #selector(NSWindow.performClose(_:)), "w", [.command, .shift]),
        ])
        _ = submenu("menu.edit", [
            item("menu.cut", #selector(BrowserWindowController.cut(_:)), "x"),
            item("menu.copy", #selector(BrowserWindowController.copy(_:)), "c"),
            item("menu.paste", #selector(BrowserWindowController.paste(_:)), "v"),
            item("edit.selectAll", #selector(NSResponder.selectAll(_:)), "a"),
            .separator(),
            item("menu.copyPath", #selector(BrowserWindowController.copyPath(_:)), "c", [.command, .option]),
            item("menu.rename", #selector(BrowserWindowController.renameItem(_:))),
            .separator(),
            item("edit.find", #selector(BrowserWindowController.focusSearch(_:)), "f"),
        ])
        _ = submenu("menu.view", [
            item("menu.showHidden", #selector(BrowserWindowController.toggleHidden(_:)), ".", [.command, .shift]),
            item("menu.refresh", #selector(BrowserWindowController.refresh(_:)), "r"),
            item("view.quickLook", #selector(BrowserWindowController.quickLook(_:)), "y"),
        ])
        _ = submenu("menu.go", [
            item("go.back", #selector(BrowserWindowController.goBack(_:)), "["),
            item("go.forward", #selector(BrowserWindowController.goForward(_:)), "]"),
            item("go.up", #selector(BrowserWindowController.goUp(_:)), up),
            .separator(),
            item("go.home", #selector(BrowserWindowController.goHome(_:)), "h", [.command, .shift]),
            item("go.desktop", #selector(BrowserWindowController.goDesktop(_:)), "d", [.command, .shift]),
            item("go.downloads", #selector(BrowserWindowController.goDownloads(_:)), "l", [.command, .option]),
            item("go.applications", #selector(BrowserWindowController.goApplications(_:)), "a", [.command, .shift]),
            .separator(),
            item("go.address", #selector(BrowserWindowController.focusAddress(_:)), "l"),
        ])
        let windowMenu = submenu("menu.window", [
            item("window.minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            item("window.zoom", #selector(NSWindow.performZoom(_:))),
            .separator(),
            item("tab.next", #selector(BrowserWindowController.nextTab(_:)), "\t", .control),
            item("tab.previous", #selector(BrowserWindowController.previousTab(_:)), "\t", [.control, .shift]),
        ] + hiddenTabShortcuts())
        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }
}

// Build step: `Explorer --render-icon <dir.iconset>` writes the app icon images and quits.
if let i = CommandLine.arguments.firstIndex(of: "--render-icon"), i + 1 < CommandLine.arguments.count {
    do { try FolderArt.renderIconset(to: URL(fileURLWithPath: CommandLine.arguments[i + 1])); exit(0) }
    catch { FileHandle.standardError.write("\(error)\n".data(using: .utf8)!); exit(1) }
}

/// Moves a window with the mouse (a torn-off tab, or a single-tab window being dragged).
/// Over another window's tab strip it turns see-through; dropped there, its tabs join that window.
final class WindowCarrier: TabCarrier {
    private weak var app: AppDelegate?
    private let carried: BrowserWindowController
    private let offset: NSPoint                       // pointer position relative to the window's top left

    init(app: AppDelegate, carried: BrowserWindowController, offset: NSPoint) {
        self.app = app
        self.carried = carried
        self.offset = offset
    }

    func move(to p: NSPoint) {
        guard let w = carried.window else { return }
        w.setFrameTopLeftPoint(NSPoint(x: p.x - offset.x, y: p.y + offset.y))
        w.alphaValue = app?.stripTarget(at: p, excluding: carried) != nil ? 0.55 : 1
    }

    func drop(at p: NSPoint) {
        guard let w = carried.window else { return }
        w.alphaValue = 1
        if let target = app?.stripTarget(at: p, excluding: carried) {
            let moving = carried.allTabs()
            let slot = target.tabSlot(forScreenX: p.x)
            w.close()
            target.insertTabs(moving.tabs, at: slot, showing: moving.active)
            target.window?.makeKeyAndOrderFront(nil)
            return
        }
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(p) }) ?? NSScreen.main {
            w.setFrame(w.constrainFrameRect(w.frame, to: screen), display: true)   // stay on screen
        }
        w.makeKeyAndOrderFront(nil)
    }
}

// One instance at a time; a second launch just opens a window in the first one.
if !CommandLine.arguments.contains("--snapshot"),
   let other = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
    .first(where: { $0.processIdentifier != getpid() }) {
    if !CommandLine.arguments.contains("--background") {
        other.activate()
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }
    exit(0)
}

// Explorer does not restore windows, so never show the "reopen windows?" prompt after a crash.
UserDefaults.standard.set(true, forKey: "ApplePersistenceIgnoreState")

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
