// Folder tree on the left: Favorites and Locations, loaded lazily, follows the current folder.
import AppKit

final class TreeNode {
    let url: URL?
    let title: String
    let isGroup: Bool
    let isVolume: Bool
    var children: [TreeNode]?        // nil = not loaded yet
    private(set) lazy var icon: NSImage? = {
        guard let url else { return nil }
        if !isVolume { return FolderArt.icon(for: url) }   // disks keep their macOS icons
        let i = NSWorkspace.shared.icon(forFile: url.path)
        i.size = NSSize(width: 16, height: 16)
        return i
    }()

    init(group title: String, children: [TreeNode]) {
        url = nil
        self.title = title
        isGroup = true
        isVolume = false
        self.children = children
    }

    init(url: URL, title: String? = nil, isVolume: Bool = false) {
        self.url = url.standardizedFileURL
        self.title = title ?? FS.displayName(url)
        self.isVolume = isVolume
        isGroup = false
    }

    func loadChildren(hidden: Bool) {
        guard children == nil, let url else { return }
        children = FS.subfolders(url, hidden: hidden).map { TreeNode(url: $0) }
    }
}

final class SidebarController: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let outline = NSOutlineView()
    let scroll = NSScrollView()
    var onSelect: ((URL) -> Void)?
    private var roots: [TreeNode] = []
    private var programmatic = false
    private var current: URL?

    override init() {
        super.init()
        let col = NSTableColumn(identifier: .init("tree"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 12
        outline.autoresizesOutlineColumn = false
        outline.dataSource = self
        outline.delegate = self
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask([.copy, .move], forLocal: false)

        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false

        rebuild()
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didMountNotification, object: nil)
        nc.addObserver(self, selector: #selector(volumesChanged), name: NSWorkspace.didUnmountNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(volumesChanged), name: .showHiddenChanged, object: nil)
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    private func rebuild() {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var favorites = [home,
                         home.appendingPathComponent("Desktop"),
                         home.appendingPathComponent("Documents"),
                         home.appendingPathComponent("Downloads"),
                         URL(fileURLWithPath: "/Applications")]
            .filter(FS.isDirectory)
            .map { TreeNode(url: $0) }
        let icloud = home.appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs")
        if FS.isDirectory(icloud) { favorites.append(TreeNode(url: icloud, title: "iCloud Drive")) }

        let volumes = (fm.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeLocalizedNameKey],
                                            options: [.skipHiddenVolumes]) ?? [])
            .map { v -> TreeNode in
                let name = (try? v.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
                return TreeNode(url: v, title: name, isVolume: true)
            }

        roots = [TreeNode(group: L("sidebar.favorites"), children: favorites),
                 TreeNode(group: L("sidebar.locations"), children: volumes)]
        outline.reloadData()
        roots.forEach { outline.expandItem($0) }
        if let current { reveal(current) }
    }

    @objc private func volumesChanged() { rebuild() }

    // MARK: Following the current folder

    /// Expands the tree down to `url` and selects it, without navigating again.
    func reveal(_ url: URL) {
        current = url.standardizedFileURL
        let target = url.standardizedFileURL
        let candidates = roots.flatMap { $0.children ?? [] }
        guard let root = candidates
            .filter({ $0.url.map { FS.contains($0, target) } ?? false })
            .max(by: { ($0.url?.path.count ?? 0) < ($1.url?.path.count ?? 0) })
        else { select(nil); return }

        var node = root
        let rest = target.path.dropFirst(root.url!.path.count).split(separator: "/")
        for component in rest {
            node.loadChildren(hidden: Settings.showHidden)
            outline.expandItem(node)
            guard let next = node.children?.first(where: { $0.url?.lastPathComponent == String(component) }) else { break }
            node = next
        }
        select(node)
    }

    private func select(_ node: TreeNode?) {
        programmatic = true
        defer { programmatic = false }
        guard let node else { outline.deselectAll(nil); return }
        let row = outline.row(forItem: node)
        if row >= 0 {
            outline.selectRowIndexes([row], byExtendingSelection: false)
            outline.scrollRowToVisible(row)
        }
    }

    // MARK: Data source

    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = item as? TreeNode else { return roots.count }
        node.loadChildren(hidden: Settings.showHidden)
        return node.children?.count ?? 0
    }

    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let node = item as? TreeNode else { return roots[index] }
        return node.children![index]
    }

    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let node = item as? TreeNode else { return false }
        if let children = node.children { return !children.isEmpty }
        return true                       // not loaded yet - assume it has subfolders
    }

    // MARK: Delegate

    func outlineView(_ ov: NSOutlineView, isGroupItem item: Any) -> Bool { (item as? TreeNode)?.isGroup ?? false }
    func outlineView(_ ov: NSOutlineView, shouldSelectItem item: Any) -> Bool { !((item as? TreeNode)?.isGroup ?? true) }
    func outlineView(_ ov: NSOutlineView, shouldShowOutlineCellForItem item: Any) -> Bool { !((item as? TreeNode)?.isGroup ?? false) }

    func outlineView(_ ov: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? TreeNode else { return nil }
        let id = NSUserInterfaceItemIdentifier(node.isGroup ? "group" : "folder")
        let cell = ov.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? makeCell(id, withIcon: !node.isGroup)
        cell.textField?.stringValue = node.title
        cell.imageView?.image = node.icon
        return cell
    }

    private func makeCell(_ id: NSUserInterfaceItemIdentifier, withIcon: Bool) -> NSTableCellView {
        let cell = NSTableCellView()
        cell.identifier = id
        let text = NSTextField(labelWithString: "")
        text.lineBreakMode = .byTruncatingTail
        text.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(text)
        cell.textField = text
        if withIcon {
            let image = NSImageView()
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 16),
                image.heightAnchor.constraint(equalToConstant: 16),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 6),
            ])
        } else {
            text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
        }
        NSLayoutConstraint.activate([
            text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
            text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    func outlineViewSelectionDidChange(_ note: Notification) {
        guard !programmatic, let node = outline.item(atRow: outline.selectedRow) as? TreeNode,
              let url = node.url else { return }
        current = url
        onSelect?(url)
    }

    // MARK: Dropping files onto folders

    func outlineView(_ ov: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        (item as? TreeNode)?.url as NSURL?
    }

    func outlineView(_ ov: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard let node = item as? TreeNode, let target = node.url else { return [] }
        ov.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return dropOperation(info, target: target)
    }

    func outlineView(_ ov: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let target = (item as? TreeNode)?.url else { return false }
        let op = dropOperation(info, target: target)
        guard !op.isEmpty else { return false }
        FS.transfer(draggedURLs(info), to: target, move: op == .move) { _, error in
            if let error { NSApp.presentError(error) }
        }
        return true
    }
}

// MARK: - Shared drag & drop rules

func draggedURLs(_ info: NSDraggingInfo) -> [URL] {
    (info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                         options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
}

/// Same disk: move; another disk or Option held: copy (like Explorer and Finder).
func dropOperation(_ info: NSDraggingInfo, target: URL) -> NSDragOperation {
    let urls = draggedURLs(info)
    guard !urls.isEmpty, !urls.contains(where: { FS.contains($0, target) }) else { return [] }
    let mask = info.draggingSourceOperationMask
    if mask == .copy { return .copy }                       // Option held
    if let first = urls.first, FS.sameVolume(first, target), mask.contains(.move) { return .move }
    return mask.contains(.copy) ? .copy : .generic
}
