// The file list: columns, sorting, open, rename in place, drag & drop, context menu, Quick Look.
import AppKit
import Quartz

/// Table with Explorer keys: Return opens, Delete trashes, F2 renames, Space previews,
/// Option+arrows go back / forward / up.
final class FileTableView: NSTableView {
    weak var controller: FileListController?

    override func keyDown(with e: NSEvent) {
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        switch (e.keyCode, mods) {
        case (36, []), (76, []): controller?.openSelection()
        case (51, []), (117, []): controller?.trashSelection()
        case (120, []): controller?.renameSelection()
        case (49, []): controller?.toggleQuickLook()
        case (123, .option): NSApp.sendAction(#selector(BrowserWindowController.goBack(_:)), to: nil, from: self)
        case (124, .option): NSApp.sendAction(#selector(BrowserWindowController.goForward(_:)), to: nil, from: self)
        case (126, .option): NSApp.sendAction(#selector(BrowserWindowController.goUp(_:)), to: nil, from: self)
        default: super.keyDown(with: e)
        }
    }

    /// Middle click on a folder opens it in a new tab, like in Windows 11.
    override func otherMouseUp(with event: NSEvent) {
        guard event.buttonNumber == 2 else { return super.otherMouseUp(with: event) }
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        controller?.openInNewTab(row: row)
    }

    // Quick Look asks the responder chain who controls the panel.
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }
    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = controller
        panel.delegate = controller
    }
    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
        panel.delegate = nil
    }
}

final class FileListController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate,
                                NSMenuDelegate, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    let table = FileTableView()
    let scroll = NSScrollView()

    private(set) var dir = FileManager.default.homeDirectoryForCurrentUser
    private var items: [FileItem] = []
    private var noAccess = false
    private(set) var shown: [FileItem] = []
    var filter = "" { didSet { apply(keeping: selectedURLs) } }

    var onNavigate: ((URL) -> Void)?
    var onOpenInNewTab: ((URL) -> Void)?
    var onStatus: ((String) -> Void)?

    private let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    override init() {
        super.init()
        table.controller = self
        for (id, key, width) in [("name", "col.name", 320.0), ("date", "col.date", 150.0),
                                 ("kind", "col.kind", 160.0), ("size", "col.size", 90.0)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = L(key)
            c.width = width
            c.minWidth = 60
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            table.addTableColumn(c)
        }
        table.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        table.menu = NSMenu()
        table.menu?.delegate = self
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: false)
        table.setDraggingSourceOperationMask([.copy, .move, .generic], forLocal: true)
        table.autosaveName = "ExplorerFileList"
        table.autosaveTableColumns = true

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
    }

    // MARK: Loading

    func load(_ url: URL, selecting: [URL] = []) {
        dir = url.standardizedFileURL
        reload(selecting: selecting)
        table.scrollRowToVisible(max(0, table.selectedRow))
    }

    func reload(selecting: [URL]? = nil) {
        let keep = selecting ?? selectedURLs
        do {
            items = try FS.list(dir, hidden: true)
            noAccess = false
        } catch {
            items = []
            noAccess = true
        }
        apply(keeping: keep)
    }

    private func apply(keeping keep: [URL]) {
        let hidden = Settings.showHidden
        let needle = filter.trimmingCharacters(in: .whitespaces)
        shown = items.filter { (hidden || !$0.isHidden) && (needle.isEmpty || $0.displayName.localizedCaseInsensitiveContains(needle)) }
        sort()
        table.reloadData()
        select(keep)
        updateStatus()
    }

    private func sort() {
        let d = table.sortDescriptors.first ?? NSSortDescriptor(key: "name", ascending: true)
        let asc = d.ascending
        shown.sort { a, b in
            if a.isDirectory != b.isDirectory { return a.isDirectory }        // folders first, like Explorer
            let r: ComparisonResult
            switch d.key {
            case "date": r = compare(a.modified ?? .distantPast, b.modified ?? .distantPast)
            case "kind": r = a.kind.localizedStandardCompare(b.kind)
            case "size": r = compare(a.size ?? -1, b.size ?? -1)
            default: r = .orderedSame
            }
            if r == .orderedSame {
                let byName = a.displayName.localizedStandardCompare(b.displayName)
                return d.key == "name" || d.key == nil ? (asc ? byName == .orderedAscending : byName == .orderedDescending)
                                                       : byName == .orderedAscending
            }
            return asc ? r == .orderedAscending : r == .orderedDescending
        }
    }

    private func compare<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
        a < b ? .orderedAscending : (a > b ? .orderedDescending : .orderedSame)
    }

    var selectedURLs: [URL] { table.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0].url : nil } }

    func select(_ urls: [URL]) {
        let wanted = Set(urls.map(\.standardizedFileURL))
        let rows = IndexSet(shown.indices.filter { wanted.contains(shown[$0].url.standardizedFileURL) })
        table.selectRowIndexes(rows, byExtendingSelection: false)
        if let first = rows.first { table.scrollRowToVisible(first) }
    }

    private func updateStatus() {
        if noAccess { onStatus?(L("status.noAccess")); return }
        var text = String(format: L("status.items"), shown.count)
        let sel = table.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0] : nil }
        if !sel.isEmpty {
            text += "     " + String(format: L("status.selected"), sel.count)
            let bytes = sel.compactMap(\.size).reduce(0, +)
            if bytes > 0 { text += "  (" + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file) + ")" }
        }
        onStatus?(text)
    }

    // MARK: Table data

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tv: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        guard let col, row < shown.count else { return nil }
        let item = shown[row]
        let isName = col.identifier.rawValue == "name"
        let cell = tv.makeView(withIdentifier: col.identifier, owner: nil) as? NSTableCellView
            ?? makeCell(col.identifier, withIcon: isName)
        switch col.identifier.rawValue {
        case "name":
            cell.textField?.stringValue = item.displayName
            cell.textField?.isEditable = !item.isLocalizedSystemFolder
            cell.imageView?.image = item.icon
            cell.alphaValue = item.isHidden || isCutPending(item.url) ? 0.5 : 1
        case "date": cell.textField?.stringValue = item.modified.map(dateFormat.string) ?? ""
        case "kind": cell.textField?.stringValue = item.isDirectory ? L("kind.folder") : item.kind
        case "size": cell.textField?.stringValue = item.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
        default: break
        }
        return cell
    }

    private func isCutPending(_ url: URL) -> Bool {
        Clipboard.isCut && Clipboard.urls.contains(url)
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingMiddle
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        if withIcon {
            text.isEditable = true            // rename in place (F2 or a slow second click)
            text.delegate = self
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            ])
        } else {
            text.textColor = .secondaryLabelColor
            text.lineBreakMode = .byTruncatingTail
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4).isActive = true
        }
        NSLayoutConstraint.activate([
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func tableView(_ tv: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        apply(keeping: selectedURLs)
    }

    func tableViewSelectionDidChange(_ note: Notification) {
        updateStatus()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible {
            QLPreviewPanel.shared().reloadData()
        }
    }

    // MARK: Open

    @objc private func doubleClicked() {
        guard table.clickedRow >= 0 else { return }
        openSelection()
    }

    @objc func openSelection() {
        let sel = table.selectedRowIndexes.compactMap { $0 < shown.count ? shown[$0] : nil }
        if sel.count == 1, sel[0].isDirectory { onNavigate?(sel[0].url); return }
        for item in sel {
            if item.isDirectory { onNavigate?(item.url) } else { NSWorkspace.shared.open(item.url) }
        }
    }

    func openInNewTab(row: Int) {
        guard row >= 0, row < shown.count, shown[row].isDirectory else { return }
        onOpenInNewTab?(shown[row].url)
    }

    @objc private func openSelectedInNewTab() {
        for url in selectedURLs where FS.isDirectory(url) { onOpenInNewTab?(url) }
    }

    @objc private func openWith(_ sender: NSMenuItem) {
        guard let app = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(selectedURLs, withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Rename

    @objc func renameSelection() {
        let row = table.selectedRow
        guard row >= 0, table.selectedRowIndexes.count == 1 else { return }
        if shown[row].isLocalizedSystemFolder { NSSound.beep(); return }   // Desktop, Documents... stay as they are
        table.editColumn(table.column(withIdentifier: .init("name")), row: row, with: nil, select: true)
        // Like Explorer: select the name without the extension.
        if let editor = table.currentEditor() as? NSTextView, !shown[row].isDirectory {
            let stem = (shown[row].name as NSString).deletingPathExtension
            editor.setSelectedRange(NSRange(location: 0, length: (stem as NSString).length))
        }
    }

    func controlTextDidEndEditing(_ note: Notification) {
        guard let field = note.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard row >= 0, row < shown.count else { return }
        let item = shown[row]
        let newName = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !item.isLocalizedSystemFolder, !newName.isEmpty, newName != item.name, !newName.contains("/") else {
            field.stringValue = item.displayName
            return
        }
        let dest = item.url.deletingLastPathComponent().appendingPathComponent(newName)
        do {
            try FileManager.default.moveItem(at: item.url, to: dest)
            reload(selecting: [dest])
        } catch {
            field.stringValue = item.displayName
            NSApp.presentError(error)
        }
    }

    // MARK: File operations

    @objc func trashSelection() {
        let urls = selectedURLs
        guard !urls.isEmpty else { return }
        let next = table.selectedRowIndexes.first ?? 0
        if let error = FS.trash(urls) { NSApp.presentError(error) }
        reload(selecting: [])
        if !shown.isEmpty {
            table.selectRowIndexes([min(next, shown.count - 1)], byExtendingSelection: false)
        }
    }

    @objc func copySelection() { if !selectedURLs.isEmpty { Clipboard.put(selectedURLs, cut: false); table.reloadData() } }
    @objc func cutSelection() {
        guard !selectedURLs.isEmpty else { return }
        let keep = selectedURLs
        Clipboard.put(keep, cut: true)
        table.reloadData()
        select(keep)
    }

    @objc func pasteHere() { paste(into: dir) }

    @objc private func pasteIntoSelectedFolder() {
        if let target = selectedURLs.first { paste(into: target) }
    }

    private func paste(into target: URL) {
        let urls = Clipboard.urls
        guard !urls.isEmpty else { return }
        let move = Clipboard.isCut
        FS.transfer(urls, to: target, move: move) { [weak self] created, error in
            if move { Clipboard.clearCut() }
            if let error { NSApp.presentError(error) }
            if target.standardizedFileURL == self?.dir { self?.reload(selecting: created) } else { self?.reload() }
        }
    }

    @objc func copyPath() {
        let urls = selectedURLs.isEmpty ? [dir] : selectedURLs
        Clipboard.putText(urls.map(\.path).joined(separator: "\n"))
    }

    @objc private func copyFolderPath() { Clipboard.putText(dir.path) }

    @objc func newFolder() {
        let url = FS.uniqueURL(for: L("new.folder"), in: dir)
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            createdThenRename(url)
        } catch { NSApp.presentError(error) }
    }

    @objc func newTextFile() {
        let url = FS.uniqueURL(for: L("new.textfile"), in: dir)
        if FileManager.default.createFile(atPath: url.path, contents: Data()) { createdThenRename(url) }
    }

    private func createdThenRename(_ url: URL) {
        reload(selecting: [url])
        table.window?.makeFirstResponder(table)
        renameSelection()
    }

    @objc func openTerminal() {
        let target = selectedURLs.count == 1 && FS.isDirectory(selectedURLs[0]) ? selectedURLs[0] : dir
        NSWorkspace.shared.open([target], withApplicationAt: Settings.terminalApp, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc func showInFinder() {
        // Tell FinderExplorer (if it sends Finder's folders here) to leave this Finder window alone.
        DistributedNotificationCenter.default().postNotificationName(
            .init("pl.spartcom.explorer.opensFinder"), object: nil, userInfo: nil, deliverImmediately: true)
        if selectedURLs.isEmpty { NSWorkspace.shared.open(dir) }
        else { NSWorkspace.shared.activateFileViewerSelecting(selectedURLs) }
    }

    @objc private func refreshNow() { reload() }
    @objc private func toggleHiddenNow() { Settings.showHidden.toggle() }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        if row >= 0, !table.selectedRowIndexes.contains(row) {
            table.selectRowIndexes([row], byExtendingSelection: false)
        }
        func add(_ key: String, _ sel: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: L(key), action: enabled ? sel : nil, keyEquivalent: "")
            item.target = self
        }

        if row >= 0 {
            let sel = selectedURLs
            add("menu.open", #selector(openSelection))
            if sel.allSatisfy(FS.isDirectory) { add("menu.openInNewTab", #selector(openSelectedInNewTab)) }
            if sel.count == 1, let only = shown.first(where: { $0.url == sel[0] }), !only.isDirectory {
                let apps = NSWorkspace.shared.urlsForApplications(toOpen: only.url).prefix(15)
                if !apps.isEmpty {
                    let sub = NSMenu()
                    for app in apps {
                        let i = sub.addItem(withTitle: FS.displayName(app).replacingOccurrences(of: ".app", with: ""),
                                            action: #selector(openWith(_:)), keyEquivalent: "")
                        i.target = self
                        i.representedObject = app
                        let icon = NSWorkspace.shared.icon(forFile: app.path)
                        icon.size = NSSize(width: 16, height: 16)
                        i.image = icon
                    }
                    menu.addItem(withTitle: L("menu.openWith"), action: nil, keyEquivalent: "").submenu = sub
                }
            }
            menu.addItem(.separator())
            add("menu.cut", #selector(cutSelection))
            add("menu.copy", #selector(copySelection))
            if sel.count == 1, FS.isDirectory(sel[0]) {
                add("menu.pasteInto", #selector(pasteIntoSelectedFolder), enabled: !Clipboard.urls.isEmpty)
            }
            add("menu.copyPath", #selector(copyPath))
            menu.addItem(.separator())
            add("menu.rename", #selector(renameSelection), enabled: sel.count == 1)
            add("menu.trash", #selector(trashSelection))
            menu.addItem(.separator())
            if sel.count == 1, FS.isDirectory(sel[0]) { add("menu.terminal", #selector(openTerminal)) }
            add("menu.showInFinder", #selector(showInFinder))
        } else {
            table.deselectAll(nil)
            let new = NSMenu()
            for (key, sel) in [("menu.newFolder", #selector(newFolder)), ("menu.newTextFile", #selector(newTextFile))] {
                new.addItem(withTitle: L(key), action: sel, keyEquivalent: "").target = self
            }
            menu.addItem(withTitle: L("menu.new"), action: nil, keyEquivalent: "").submenu = new
            menu.addItem(.separator())
            add("menu.paste", #selector(pasteHere), enabled: !Clipboard.urls.isEmpty)
            add("menu.copyPath", #selector(copyFolderPath))
            menu.addItem(.separator())
            add("menu.terminal", #selector(openTerminal))
            add("menu.showInFinder", #selector(showInFinder))
            menu.addItem(.separator())
            add("menu.refresh", #selector(refreshNow))
            let hidden = menu.addItem(withTitle: L("menu.showHidden"), action: #selector(toggleHiddenNow), keyEquivalent: "")
            hidden.target = self
            hidden.state = Settings.showHidden ? .on : .off
        }
    }

    // MARK: Drag & drop

    func tableView(_ tv: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        row < shown.count ? shown[row].url as NSURL : nil
    }

    func tableView(_ tv: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation op: NSTableView.DropOperation) -> NSDragOperation {
        if op == .on, row < shown.count, shown[row].isDirectory {
            return dropOperation(info, target: shown[row].url)
        }
        tv.setDropRow(-1, dropOperation: .on)                       // drop into the current folder
        return dropOperation(info, target: dir)
    }

    func tableView(_ tv: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation op: NSTableView.DropOperation) -> Bool {
        let target = row >= 0 && row < shown.count && shown[row].isDirectory ? shown[row].url : dir
        let operation = dropOperation(info, target: target)
        guard !operation.isEmpty else { return false }
        FS.transfer(draggedURLs(info), to: target, move: operation == .move) { [weak self] created, error in
            if let error { NSApp.presentError(error) }
            if target == self?.dir { self?.reload(selecting: created) }
        }
        return true
    }

    // MARK: Quick Look

    func toggleQuickLook() {
        let panel = QLPreviewPanel.shared()!
        if panel.isVisible { panel.orderOut(nil) } else { panel.makeKeyAndOrderFront(nil) }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { selectedURLs.count }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> QLPreviewItem! {
        selectedURLs[index] as NSURL
    }
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        if event.type == .keyDown { table.keyDown(with: event); return true }   // arrows move through files
        return false
    }
}
