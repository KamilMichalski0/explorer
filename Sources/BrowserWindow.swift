// One Explorer window: navigation buttons, editable address bar, search, tree, file list, status bar.
import AppKit
import Quartz

final class BrowserWindowController: NSWindowController, NSWindowDelegate, NSTextFieldDelegate, NSSearchFieldDelegate,
                                      NSMenuItemValidation {
    let sidebar = SidebarController()
    let list = FileListController()
    var onClose: ((BrowserWindowController) -> Void)?
    var onNewTab: ((BrowserWindowController) -> Void)?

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
        window.tabbingMode = .automatic
        window.tabbingIdentifier = "ExplorerWindow"
        super.init(window: window)
        window.delegate = self
        buildLayout()
        if !window.setFrameUsingName("ExplorerWindow") { window.center() }
        window.setFrameAutosaveName("ExplorerWindow")

        sidebar.onSelect = { [weak self] url in self?.navigate(to: url) }
        list.onNavigate = { [weak self] url in self?.navigate(to: url) }
        list.onStatus = { [weak self] text in self?.status.stringValue = text }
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

        let bar = NSStackView(views: [backButton, forwardButton, upButton, refresh, address, search])
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 8, left: 10, bottom: 8, right: 10)
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)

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

        for v in [bar, line1, split, line2, status] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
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

    /// Cmd+T and the + button in the tab bar.
    override func newWindowForTab(_ sender: Any?) { onNewTab?(self) }

    func windowDidBecomeKey(_ note: Notification) {
        if window?.firstResponder === window { window?.makeFirstResponder(list.table) }
    }

    func windowWillClose(_ note: Notification) {
        Log.write("window closed: \(current.path)")
        watcher.stop()
        onClose?(self)
    }
}
