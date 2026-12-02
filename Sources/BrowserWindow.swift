// One Explorer window: navigation buttons, editable address bar, search, tree, file list, status bar.
import AppKit
import Quartz

final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSSearchFieldDelegate,
                                      NSMenuItemValidation {
    let sidebar = SidebarController()
    let list = FileListController()
    var onClose: ((BrowserWindowController) -> Void)?
    /// A tab torn off the strip (its state, the screen point, the grab offset inside the tab):
    /// the app opens a window for it and returns the carrier that follows the mouse.
    var onTearOffTab: ((TabState, NSPoint, CGFloat) -> TabCarrier?)?
    /// The single tab was dragged: the app returns a carrier that moves this window.
    var onCarryWindow: ((BrowserWindowController, NSPoint) -> TabCarrier?)?

    private let tabBar = TabBarView()
    private var tabs: [TabState] = []
    private var active = 0
    /// Where the last background tab went, so the next one lands after it (like Chrome).
    private var lastBackgroundTab: Int?

    private let address = NSTextField()
    private let search = NSSearchField()
    private let status = NSTextField(labelWithString: "")
    private var backButton: NSButton!, forwardButton: NSButton!, upButton: NSButton!

    private(set) var current: URL
    private var backStack: [URL] = []
    private var forwardStack: [URL] = []
    private let watcher = DirectoryWatcher()

    init(url: URL) {
        current = url
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 660),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.minSize = NSSize(width: 600, height: 320)
        window.tabbingMode = .disallowed                      // our own Windows 11-style tabs instead
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        // An empty compact toolbar makes the title bar 40 pt tall; the tabs live inside it.
        window.toolbar = NSToolbar(identifier: "ExplorerTitlebar")
        window.toolbarStyle = .unifiedCompact
        tabs = [TabState(url: url)]
        super.init(window: window)
        window.delegate = self
        buildLayout()
        if !window.setFrameUsingName("ExplorerWindow") { window.center() }
        window.setFrameAutosaveName("ExplorerWindow")

        sidebar.onSelect = { [weak self] url in self?.navigate(to: url) }
        list.onNavigate = { [weak self] url in self?.navigate(to: url) }
        list.onStatus = { [weak self] text in self?.status.stringValue = text }
        list.onOpenInNewTab = { [weak self] url in self?.openInNewTab(url) }
        tabBar.onSelect = { [weak self] i in self?.activate(i) }
        tabBar.onClose = { [weak self] i in self?.closeTab(at: i) }
        tabBar.onNew = { [weak self] in self?.newTab(nil) }
        tabBar.onMove = { [weak self] from, to in self?.moveTab(from, to) }
        tabBar.onDuplicate = { [weak self] i in self?.duplicateTab(i) }
        tabBar.onCloseOthers = { [weak self] i in self?.closeOtherTabs(i) }
        tabBar.onCloseToRight = { [weak self] i in self?.closeTabsToRight(i) }
        tabBar.onTearOff = { [weak self] i, point, grabX in self?.tearOff(i, at: point, grabX: grabX) }
        NotificationCenter.default.addObserver(self, selector: #selector(hiddenChanged), name: .showHiddenChanged, object: nil)
        navigate(to: url, record: false)
        window.initialFirstResponder = list.table
    }

    required init?(coder: NSCoder) { fatalError() }
    deinit { NotificationCenter.default.removeObserver(self) }

    // MARK: Layout

    private func button(_ symbol: String, _ tipKey: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: L(tipKey))!,
                         target: self, action: action)
        b.isBordered = false
        b.toolTip = L(tipKey)
        b.contentTintColor = .secondaryLabelColor
        b.widthAnchor.constraint(equalToConstant: 26).isActive = true
        return b
    }

    private func buildLayout() {
        guard let content = window?.contentView else { return }

        backButton = button("chevron.left", "go.back", #selector(goBack(_:)))
        forwardButton = button("chevron.right", "go.forward", #selector(goForward(_:)))
        upButton = button("arrow.up", "go.up", #selector(goUp(_:)))
        let refresh = button("arrow.clockwise", "menu.refresh", #selector(refresh(_:)))

        address.placeholderString = L("address.placeholder")
        address.font = .systemFont(ofSize: 13)
        address.lineBreakMode = .byTruncatingHead
        address.usesSingleLineMode = true
        address.cell?.isScrollable = true
        address.delegate = self
        address.target = self
        address.action = #selector(addressEntered)

        search.placeholderString = L("search.placeholder")
        search.delegate = self
        search.widthAnchor.constraint(equalToConstant: 200).isActive = true

        let stack = NSStackView(views: [backButton, forwardButton, upButton, refresh, address, search])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = FillView(color: TabColors.active)         // same colour as the selected tab
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: bar.topAnchor), stack.bottomAnchor.constraint(equalTo: bar.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor),
        ])

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(sidebar.scroll)
        split.addArrangedSubview(list.scroll)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        split.setHoldingPriority(NSLayoutConstraint.Priority(250), forSubviewAt: 1)
        split.autosaveName = "ExplorerSplit"

        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor

        let line1 = NSBox(), line2 = NSBox()
        [line1, line2].forEach { $0.boxType = .separator }

        // The tab strip goes into the title bar itself, behind the window buttons: views placed
        // under a title bar are covered by it, views inside it are drawn and clickable.
        if let close = window?.standardWindowButton(.closeButton), let titlebar = close.superview,
           let zoom = window?.standardWindowButton(.zoomButton) {
            tabBar.frame = titlebar.bounds
            tabBar.autoresizingMask = [.width, .height]
            titlebar.addSubview(tabBar, positioned: .below, relativeTo: close)
            tabBar.leadingInset = zoom.frame.maxX + 14
        }

        for v in [bar, line1, split, line2, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.heightAnchor.constraint(equalToConstant: 44),
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line1.topAnchor.constraint(equalTo: bar.bottomAnchor),
            line1.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line1.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            split.topAnchor.constraint(equalTo: line1.bottomAnchor),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            line2.topAnchor.constraint(equalTo: split.bottomAnchor),
            line2.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line2.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            status.topAnchor.constraint(equalTo: line2.bottomAnchor, constant: 4),
            status.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            status.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            status.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -5),
            sidebar.scroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 140),
        ])
        content.layoutSubtreeIfNeeded()
        if UserDefaults.standard.object(forKey: "NSSplitView Subview Frames ExplorerSplit") == nil {
            split.setPosition(230, ofDividerAt: 0)
        }
    }

    // MARK: Navigation

    func navigate(to url: URL, record: Bool = true, selecting: [URL] = []) {
        let target = url.standardizedFileURL
        guard FS.isDirectory(target) else { Log.write("navigate refused (not a folder): \(target.path)"); NSSound.beep(); return }
        Log.write("navigate \(target.path)")
        if record, target != current {
            backStack.append(current)
            forwardStack.removeAll()
        }
        current = target
        if tabs.indices.contains(active) { tabs[active].url = target }
        list.load(target, selecting: selecting)
        address.stringValue = target.path
        window?.title = FS.displayName(target)
        window?.representedURL = target
        window?.standardWindowButton(.documentIconButton)?.image = FolderArt.icon(for: target)
        sidebar.reveal(target)
        watcher.watch(target) { [weak self] in self?.list.reload() }
        search.stringValue = ""
        list.filter = ""
        Settings.lastFolder = target
        backButton.isEnabled = !backStack.isEmpty
        forwardButton.isEnabled = !forwardStack.isEmpty
        upButton.isEnabled = target.path != "/"
        refreshTabBar()
    }

    // MARK: Tabs

    /// Moves the red / yellow / green buttons down so they line up with the tabs
    /// (AppKit puts them back on resize and full screen, so this runs again then).
    private func alignWindowButtons() {
        guard let window, !window.styleMask.contains(.fullScreen) else { return }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let b = window.standardWindowButton(type), let container = b.superview else { continue }
            // Centre of the button at the centre of the tabs, measured from the top of the title bar.
            let centreFromTop = container.frame.height - TabBarView.tabHeight / 2
            let y = container.frame.height - centreFromTop - b.frame.height / 2
            b.setFrameOrigin(NSPoint(x: b.frame.minX, y: max(0, y)))
        }
    }

    func windowDidResize(_ note: Notification) { alignWindowButtons() }
    func windowDidExitFullScreen(_ note: Notification) { alignWindowButtons() }

    private func refreshTabBar() {
        tabBar.update(tabs.map { (FS.displayName($0.url), FolderArt.icon(for: $0.url), $0.url.path) }, selected: active)
    }

    /// Stores the live state (history, selection, scroll) into the active tab.
    private func saveActive() {
        guard tabs.indices.contains(active) else { return }
        tabs[active].url = current
        tabs[active].back = backStack
        tabs[active].forward = forwardStack
        tabs[active].selection = list.selectedURLs
        tabs[active].scroll = list.scroll.contentView.bounds.origin
    }

    /// Shows tab `i` without saving the one being left (used after it was removed).
    private func load(_ i: Int) {
        active = i
        lastBackgroundTab = nil
        let t = tabs[i]
        backStack = t.back
        forwardStack = t.forward
        navigate(to: t.url, record: false, selecting: t.selection)
        list.scroll.contentView.scroll(to: t.scroll)
        list.scroll.reflectScrolledClipView(list.scroll.contentView)
    }

    func activate(_ i: Int) {
        guard tabs.indices.contains(i), i != active else { return }
        saveActive()
        load(i)
    }

    /// Cmd+T and the + button: a new tab with the home folder, like Windows 11.
    @objc func newTab(_ sender: Any?) {
        saveActive()
        tabs.append(TabState(url: FileManager.default.homeDirectoryForCurrentUser))
        load(tabs.count - 1)
        window?.makeFirstResponder(list.table)
    }

    /// A folder from outside the app: a new tab at the end, shown at once (like a link in Chrome).
    func openTabInFront(_ url: URL, selecting: [URL] = []) {
        saveActive()
        tabs.append(TabState(url: url.standardizedFileURL, selection: selecting))
        load(tabs.count - 1)
        window?.makeFirstResponder(list.table)
    }

    /// Middle click or "Open in new tab": opens next to the current tab, in the background.
    func openInNewTab(_ url: URL) {
        saveActive()
        let at = min((lastBackgroundTab.map { max($0, active) } ?? active) + 1, tabs.count)
        tabs.insert(TabState(url: url.standardizedFileURL), at: at)
        lastBackgroundTab = at
        refreshTabBar()
    }

    func closeTab(at i: Int) {
        guard tabs.indices.contains(i) else { return }
        lastBackgroundTab = nil
        if tabs.count == 1 { window?.performClose(nil); return }
        saveActive()
        tabs.remove(at: i)
        if i < active { active -= 1; refreshTabBar() }
        else if i == active { load(min(i, tabs.count - 1)) }
        else { refreshTabBar() }
    }

    @objc func closeTab(_ sender: Any?) { closeTab(at: active) }

    private func moveTab(_ from: Int, _ to: Int) {
        lastBackgroundTab = nil
        saveActive()
        let t = tabs.remove(at: from)
        tabs.insert(t, at: to)
        if active == from { active = to }
        else if from < active && to >= active { active -= 1 }
        else if from > active && to <= active { active += 1 }
        refreshTabBar()
    }

    private func duplicateTab(_ i: Int) {
        saveActive()
        tabs.insert(tabs[i], at: i + 1)
        load(i + 1)
    }

    private func closeOtherTabs(_ i: Int) {
        saveActive()
        tabs = [tabs[i]]
        load(0)
    }

    private func closeTabsToRight(_ i: Int) {
        saveActive()
        tabs.removeSubrange((i + 1)...)
        if active > i { load(i) } else { refreshTabBar() }
    }

    private func tearOff(_ i: Int, at point: NSPoint, grabX: CGFloat) -> TabCarrier? {
        guard tabs.count > 1 else { return onCarryWindow?(self, point) }
        saveActive()
        let state = tabs[i]
        closeTab(at: i)
        return onTearOffTab?(state, point, grabX)
    }

    // Used by the app to move tabs between windows.
    var tabStripLeadingInset: CGFloat { tabBar.leadingInset }
    var tabCount: Int { tabs.count }

    /// The tab strip in screen coordinates (where dropped tabs are taken in).
    var tabStripScreenRect: NSRect? {
        guard let window, tabBar.window != nil else { return nil }
        return window.convertToScreen(tabBar.convert(tabBar.bounds, to: nil))
    }

    /// The slot a tab dropped at screen x would take.
    func tabSlot(forScreenX x: CGFloat) -> Int {
        guard let rect = tabStripScreenRect, !tabs.isEmpty else { return 0 }
        let width = tabBar.subviews.compactMap { $0 as? TabItemView }.first?.frame.width ?? TabBarView.maxTabWidth
        let slot = Int(((x - rect.minX - tabBar.leadingInset) / width).rounded())
        return min(max(slot, 0), tabs.count)
    }

    /// All tabs with the current one's live state saved, and which one is active.
    func allTabs() -> (tabs: [TabState], active: Int) {
        saveActive()
        return (tabs, active)
    }

    /// Takes in tabs dragged from another window and shows the one that was active there.
    func insertTabs(_ incoming: [TabState], at slot: Int, showing shown: Int = 0) {
        saveActive()
        let at = min(max(slot, 0), tabs.count)
        tabs.insert(contentsOf: incoming, at: at)
        load(at + min(max(shown, 0), incoming.count - 1))
    }

    /// Takes over a tab torn off another window (its folder, history and selection).
    func adopt(_ state: TabState) {
        tabs = [state]
        backStack = state.back
        forwardStack = state.forward
        active = 0
        navigate(to: state.url, record: false, selecting: state.selection)
    }

    @objc func nextTab(_ sender: Any?) { activate((active + 1) % tabs.count) }
    @objc func previousTab(_ sender: Any?) { activate((active - 1 + tabs.count) % tabs.count) }
    /// Cmd+1...Cmd+8 pick a tab, Cmd+9 the last one (menu item tag = number).
    @objc func selectTabByNumber(_ sender: NSMenuItem) {
        activate(sender.tag == 9 ? tabs.count - 1 : min(sender.tag - 1, tabs.count - 1))
    }

    @objc func goBack(_ sender: Any?) {
        guard let prev = backStack.popLast() else { return }
        forwardStack.append(current)
        navigate(to: prev, record: false)
    }

    @objc func goForward(_ sender: Any?) {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(current)
        navigate(to: next, record: false)
    }

    @objc func goUp(_ sender: Any?) {
        guard current.path != "/" else { return }
        let from = current
        navigate(to: current.deletingLastPathComponent(), selecting: [from])   // keep the folder we came from selected
    }

    @objc func goHome(_ sender: Any?) { navigate(to: FileManager.default.homeDirectoryForCurrentUser) }
    @objc func goDesktop(_ sender: Any?) { navigate(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")) }
    @objc func goDownloads(_ sender: Any?) { navigate(to: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")) }
    @objc func goApplications(_ sender: Any?) { navigate(to: URL(fileURLWithPath: "/Applications")) }

    @objc func refresh(_ sender: Any?) { list.reload() }

    @objc private func hiddenChanged() { list.reload() }

    // MARK: Address bar

    @objc func focusAddress(_ sender: Any?) {
        window?.makeFirstResponder(address)
        address.currentEditor()?.selectAll(nil)
    }

    @objc private func addressEntered() {
        var text = address.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("file://"), let u = URL(string: text) { text = u.path }
        text = (text as NSString).expandingTildeInPath
        if !text.hasPrefix("/") { text = current.appendingPathComponent(text).path }   // relative to the current folder
        let url = URL(fileURLWithPath: text).standardizedFileURL
        if FS.isDirectory(url) {
            navigate(to: url)
        } else if FileManager.default.fileExists(atPath: url.path) {
            navigate(to: url.deletingLastPathComponent(), selecting: [url])
        } else {
            NSSound.beep()
            return
        }
        window?.makeFirstResponder(list.table)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        if control === address, sel == #selector(NSResponder.cancelOperation(_:)) {
            address.stringValue = current.path                           // Esc: revert and go back to the list
            window?.makeFirstResponder(list.table)
            return true
        }
        if control === address, sel == #selector(NSResponder.insertTab(_:)) {
            completeAddress(textView)
            return true
        }
        return false
    }

    /// Tab completes the folder name being typed, like a shell.
    private func completeAddress(_ textView: NSTextView) {
        let text = (textView.string as NSString).expandingTildeInPath
        let parent = text.hasSuffix("/") ? text : (text as NSString).deletingLastPathComponent
        let prefix = text.hasSuffix("/") ? "" : (text as NSString).lastPathComponent
        let matches = FS.subfolders(URL(fileURLWithPath: parent), hidden: prefix.hasPrefix("."))
            .map(\.lastPathComponent)
            .filter { $0.lowercased().hasPrefix(prefix.lowercased()) }
        guard !matches.isEmpty else { NSSound.beep(); return }
        var common = matches[0]
        for m in matches.dropFirst() { common = String(common.commonPrefix(with: m, options: .caseInsensitive)) }
        var completed = (parent as NSString).appendingPathComponent(common)
        if matches.count == 1 { completed += "/" }
        textView.string = completed
        textView.setSelectedRange(NSRange(location: (completed as NSString).length, length: 0))
    }

    // MARK: Search

    func controlTextDidChange(_ note: Notification) {
        if (note.object as? NSSearchField) === search { list.filter = search.stringValue }
    }

    @objc func focusSearch(_ sender: Any?) { window?.makeFirstResponder(search) }

    // MARK: Edit and file actions (menu bar, responder chain)

    @objc func copy(_ sender: Any?) { list.copySelection() }
    @objc func cut(_ sender: Any?) { list.cutSelection() }
    @objc func paste(_ sender: Any?) { list.pasteHere() }
    @objc func moveToTrash(_ sender: Any?) { list.trashSelection() }
    @objc func copyPath(_ sender: Any?) { list.copyPath() }
    @objc func renameItem(_ sender: Any?) { list.renameSelection() }
    @objc func newFolder(_ sender: Any?) { list.newFolder() }
    @objc func newTextFile(_ sender: Any?) { list.newTextFile() }
    @objc func openTerminalHere(_ sender: Any?) { list.openTerminal() }
    @objc func showInFinder(_ sender: Any?) { list.showInFinder() }
    @objc func toggleHidden(_ sender: Any?) { Settings.showHidden.toggle() }
    @objc func quickLook(_ sender: Any?) { list.toggleQuickLook() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let hasSelection = !list.selectedURLs.isEmpty
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)), #selector(moveToTrash(_:)), #selector(quickLook(_:)):
            return hasSelection
        case #selector(renameItem(_:)): return list.selectedURLs.count == 1
        case #selector(paste(_:)): return !Clipboard.urls.isEmpty
        case #selector(goBack(_:)): return !backStack.isEmpty
        case #selector(goForward(_:)): return !forwardStack.isEmpty
        case #selector(goUp(_:)): return current.path != "/"
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return tabs.count > 1
        case #selector(toggleHidden(_:)):
            item.state = Settings.showHidden ? .on : .off
            return true
        default: return true
        }
    }

    // Quick Look when the focus is elsewhere in the window.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = list; panel.delegate = list }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { panel.dataSource = nil; panel.delegate = nil }

    // MARK: Window

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        alignWindowButtons()
    }

    func windowDidBecomeKey(_ note: Notification) {
        alignWindowButtons()
        if window?.firstResponder === window { window?.makeFirstResponder(list.table) }
    }

    func windowWillClose(_ note: Notification) {
        Log.write("window closed: \(current.path)")
        watcher.stop()
        onClose?(self)
    }
}
