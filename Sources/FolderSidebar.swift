import AppKit

/// Read one level only. Never descend into packages, hidden folders, aliases
/// or a symlink back to an ancestor. The TeX project index remains independent.
final class FolderEntry {
    let url: URL
    let directory: Bool
    var children: [FolderEntry]?
    var loading = false
    init(_ url: URL, directory: Bool) {
        self.url = url
        self.directory = directory
    }
    private static let extensions = TeXTreeNode.keptExtensions.union([
        "text", "csv", "tsv", "json", "yaml", "yml", "toml", "rst", "org", "typ", "ltx",
        "heic", "heif", "gif", "tif", "tiff", "bmp", "avif", "ico", "icns",
    ])
    static func contents(of url: URL) throws -> [FolderEntry] {
        let keys: Set<URLResourceKey> = [
            .isDirectoryKey, .isRegularFileKey, .isPackageKey,
            .isSymbolicLinkKey, .isAliasFileKey,
        ]
        let items = try fm.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles])
        return items.compactMap { item -> FolderEntry? in
            guard !item.name.hasPrefix("."), let flags = try? item.resourceValues(forKeys: keys),
                flags.isSymbolicLink != true, flags.isAliasFile != true, flags.isPackage != true
            else { return nil }
            if flags.isDirectory == true {
                guard !TeXTreeNode.ignoredDirectories.contains(item.name) else { return nil }
                return FolderEntry(item.normalized, directory: true)
            }
            guard flags.isRegularFile == true, extensions.contains(item.ext) else { return nil }
            return FolderEntry(item.normalized, directory: false)
        }.sorted {
            if $0.directory != $1.directory { return $0.directory }
            return $0.url.name.localizedStandardCompare($1.url.name) == .orderedAscending
        }
    }
}

private final class FolderRow: NSTableRowView {
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        get { .normal }
        set {}
    }
    override func drawSelection(in dirtyRect: NSRect) {
        let fill = isEmphasized ? 0.15 : 0.095
        teal.withAlphaComponent(fill).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0.5), xRadius: 6, yRadius: 6).fill()
    }
}

final class FolderOutline: NSOutlineView {
    var draggedURL: URL?
    var confirm: (() -> Void)?
    var peek: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: confirm?()
        case 49: peek?()
        default: super.keyDown(with: event)
        }
    }
}

/// One per window, outside the pane tree. The folder stays put when the user
/// swaps PDFs or moves a tab. Document outlines belong to their own Reader.
final class FolderSidebar: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private weak var desk: Desk?
    private(set) var root: FolderEntry
    private(set) var shown = true
    private(set) var floating = false
    var dockWidth: CGFloat { shown && !floating ? frame.width : 0 }
    var preferredWidth: CGFloat = 238
    private var dragWidth: CGFloat = 0
    var expanded = Set<String>()
    private var selection: URL?
    private var revealing = false
    private var ticket = 0
    private let scroll = NSScrollView()
    private let title = Tool("chevron.down", "", "文件夹选项") {}
    let toggle = Tool("folder", "", "收起文件夹") {}
    private let handle = EdgeHandle(.vertical)
    private let status = label("正在读取…", 12, .regular, .secondaryLabelColor)
    let outline = FolderOutline()
    init(_ url: URL, desk: Desk) {
        self.desk = desk
        root = FolderEntry(url, directory: true)
        super.init(frame: .zero)
        wantsLayer = true
        autoresizesSubviews = false
        title.image = systemIcon("chevron.down", 10)
        title.imagePosition = .imageTrailing
        title.alignment = .left
        title.font = .systemFont(ofSize: 12.5, weight: .medium)
        title.handler = { [weak self] in self?.showMenu() }
        toggle.handler = { [weak self] in self?.toggleVisibility() }
        handle.onBegin = { [weak self] in self?.dragWidth = self?.frame.width ?? 238 }
        handle.onDrag = { [weak self] delta in
            guard let self else { return }
            self.preferredWidth = min(400, max(196, (self.dragWidth + delta).rounded()))
            self.desk?.placeViews()
        }
        FileTreeRow.configure(outline)
        outline.style = .plain
        outline.autoresizingMask = [.width]
        outline.columnAutoresizingStyle = .noColumnAutoresizing
        outline.tableColumns.first?.resizingMask = []
        outline.delegate = self
        outline.dataSource = self
        outline.target = self
        outline.action = #selector(openSelection)
        outline.doubleAction = #selector(keepSelection)
        outline.confirm = { [weak self] in self?.openSelected(keep: true) }
        outline.peek = { [weak self] in self?.openSelected(keep: false) }
        outline.setDraggingSourceOperationMask(.copy, forLocal: true)
        outline.setDraggingSourceOperationMask([], forLocal: false)
        outline.setAccessibilityLabel("文件夹中的文稿")
        scroll.documentView = outline
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        status.alignment = .center
        for view in [scroll, title, toggle, status, handle] as [NSView] { addSubview(view) }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    func place(in area: CGRect) {
        guard let desk else { return }
        let minReading = max(500, desk.tree?.minimum.width ?? 0)
        let allowed = area.width - minReading
        floating = shown && allowed < 196
        let width = min(preferredWidth, floating ? floor(area.width * 0.44) : max(196, allowed))
        let left: CGFloat = window?.styleMask.contains(.fullScreen) == true ? 10 : 78
        let h = WorkspaceHeader.height
        let next =
            shown
            ? CGRect(x: 0, y: 0, width: width, height: area.height)
            : CGRect(x: left, y: area.maxY - h, width: 30, height: h)
        if frame != next { frame = next }
        toggle.frame = CGRect(x: shown ? left : 0, y: bounds.maxY - 33, width: 28, height: 28)
        if toggle.chosen != shown { toggle.chosen = shown }
        title.isHidden = !shown
        scroll.isHidden = !shown
        handle.isHidden = !shown || floating
        status.isHidden = !shown || !(root.children ?? []).isEmpty
        if shown {
            title.frame = CGRect(
                x: toggle.frame.maxX + 1, y: bounds.maxY - 33,
                width: max(1, width - toggle.frame.maxX - 10), height: 28)
            scroll.frame = CGRect(x: 5, y: 4, width: width - 12, height: max(1, area.height - h - 14))
            fitColumn()
            status.frame = CGRect(x: 10, y: floor(area.midY), width: width - 20, height: 20)
            handle.frame = CGRect(x: width - 7, y: 0, width: 7, height: area.height)
        }
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 12
        layer?.shadowOpacity = floating ? 0.15 : 0
        needsDisplay = true
    }
    private func fitColumn() {
        scroll.tile()
        let w = scroll.contentSize.width
        guard w > 0 else { return }
        if abs(outline.frame.width - w) > 0.5 {
            outline.setFrameSize(CGSize(width: w, height: outline.frame.height))
        }
        if let column = outline.tableColumns.first, abs(column.width - w) > 0.5 { column.width = w }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard shown else { return }
        headerTone.setFill()
        bounds.fill()
        dividerTone.setFill()
        CGRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        CGRect(x: 0, y: bounds.maxY - WorkspaceHeader.height, width: bounds.width, height: 1).fill()
    }
    func toggleVisibility() {
        guard let desk else { return }
        shown.toggle()
        if shown {
            desk.hideProjectTrees()
            select(desk.active?.file, force: true)
        } else if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: self) {
            desk.focusContent()
        }
        updateLabel()
        desk.arrangeFolder()
    }
    private func updateLabel() {
        title.title = root.url.name
        title.toolTip = root.url.path
        title.setAccessibilityLabel(root.url.name + "，文件夹选项")
        title.style()
        let help = (shown ? "收起文件夹" : "展开文件夹") + "  ⌥⌘P"
        toggle.setAccessibilityLabel(help)
        toggle.toolTip = help
    }
    private func showMenu() {
        popup(
            title,
            [
                ("刷新文件列表", { [weak self] in self?.refresh() }),
                (
                    "在访达中显示",
                    { [weak self] in
                        if let url = self?.root.url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                ),
                ("", {}),
                ("打开其他文件夹…", { [weak self] in self?.desk?.chooseFolder() }),
                ("关闭文件夹", { [weak self] in self?.desk?.closeFolder() }),
            ])
    }
    func refresh() {
        ticket += 1
        root = FolderEntry(root.url, directory: true)
        updateLabel()
        selection = desk?.active?.file
        revealing = true
        outline.reloadData()
        status.stringValue = "正在读取…"
        status.isHidden = !shown
        load(root)
    }

    private func load(_ entry: FolderEntry) {
        guard entry.directory, !entry.loading, entry.children == nil else { return }
        entry.loading = true
        let generation = ticket
        let url = entry.url
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak entry] in
            let result = Result { try FolderEntry.contents(of: url) }
            DispatchQueue.main.async { [weak self, weak entry] in
                guard let self, let entry, self.ticket == generation else { return }
                entry.loading = false
                switch result {
                case .success(let children):
                    entry.children = children
                    if entry === self.root {
                        self.status.stringValue = "没有可显示的文稿"
                        self.status.isHidden = !self.shown || !children.isEmpty
                        self.outline.reloadData()
                    } else {
                        self.outline.reloadItem(entry, reloadChildren: true)
                    }
                    for item in children where item.directory && self.expanded.contains(item.url.path) {
                        self.outline.expandItem(item)
                    }
                    self.fitColumn()
                    if self.revealing { self.revealSelection() }
                case .failure(let error):
                    if entry === self.root {
                        self.status.stringValue = "无法读取文件夹"
                        self.status.toolTip = error.localizedDescription
                    } else {
                        self.outline.collapseItem(entry)
                        alert("无法读取“\(url.name)”", error.localizedDescription)
                    }
                }
            }
        }
    }

    func select(_ url: URL?, force: Bool = false) {
        guard force || url != selection else { return }
        selection = url
        revealing = true
        if shown { revealSelection() }
    }
    private func revealSelection() {
        guard let target = selection, shown else {
            revealing = false
            outline.deselectAll(nil)
            return
        }
        var node = root
        let path = target.path
        while let items = node.children {
            guard
                let next = items.first(where: {
                    $0.directory ? path.hasPrefix($0.url.path + "/") : $0.url.path == path
                })
            else { break }
            if !next.directory {
                let row = outline.row(forItem: next)
                guard row >= 0 else { break }
                revealing = false
                if row != outline.selectedRow {
                    outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                    outline.scrollRowToVisible(row)
                }
                return
            }
            if !outline.isItemExpanded(next) { outline.expandItem(next) }
            node = next
        }
        revealing = node.loading
        outline.deselectAll(nil)
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        ((item as? FolderEntry) ?? root).children?.count ?? 0
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FolderEntry)?.directory == true
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? FolderEntry) ?? root).children![index]
    }
    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let entry = notification.userInfo?["NSObject"] as? FolderEntry else { return }
        expanded.insert(entry.url.path)
        load(entry)
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
        if let entry = notification.userInfo?["NSObject"] as? FolderEntry {
            expanded.remove(entry.url.path)
            if selection?.path.hasPrefix(entry.url.path + "/") == true { revealing = false }
        }
    }
    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let key = NSUserInterfaceItemIdentifier("folder-file-row")
        let row = outlineView.makeView(withIdentifier: key, owner: nil) as? FolderRow ?? FolderRow()
        row.identifier = key
        return row
    }
    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let entry = item as? FolderEntry else { return nil }
        let cell = FileTreeRow.dequeue(outlineView)
        cell.render(url: entry.url, isDirectory: entry.directory)
        cell.toolTip = entry.directory ? entry.url.name : entry.url.name + "\n单击预览，双击保留标签，拖到文档边缘分栏"
        return cell
    }
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let entry = item as? FolderEntry, !entry.directory else { return nil }
        outline.draggedURL = entry.url
        return entry.url as NSURL
    }
    @objc private func openSelection() { openSelected(keep: false) }
    @objc private func keepSelection() {
        guard outline.selectedRow >= 0,
            (outline.item(atRow: outline.selectedRow) as? FolderEntry)?.directory == false
        else { return }
        openSelected(keep: true)
    }
    func openSelected(keep: Bool) {
        guard let desk, outline.selectedRow >= 0,
            let entry = outline.item(atRow: outline.selectedRow) as? FolderEntry
        else { return }
        if entry.directory {
            if outline.isItemExpanded(entry) { outline.collapseItem(entry) } else { outline.expandItem(entry) }
        } else {
            guard desk.open(entry.url, preview: !keep) != nil else {
                select(desk.active?.file, force: true)
                return
            }
            if floating && keep { toggleVisibility() }
        }
    }
}
