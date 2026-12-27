import AppKit
import PDFKit
import UniformTypeIdentifiers

final class WorkspaceHeader: NSView {
    static let height: CGFloat = 39
    weak var desk: Desk?
    private(set) var bars = [PaneBar(), PaneBar()]
    var first: PaneBar { bars[0] }
    var second: PaneBar { bars[1] }
    func bar(for doc: Document) -> PaneBar? { bars.first { $0.doc === doc } }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if hit is PaneBar, let d = desk, d.tree?.dividers.contains(where: { $0.frame.contains(point) }) == true
        {
            return nil
        }
        return hit === self ? nil : hit
    }
    func refresh() {
        guard let d = desk else { return }
        let groups = d.groups
        while bars.count < groups.count { bars.append(PaneBar()) }
        for (i, bar) in bars.enumerated() {
            if i >= groups.count {
                bar.render(d, nil, leading: false)
                bar.removeFromSuperview()
                continue
            }
            if bar.superview !== self { addSubview(bar) }
            bar.render(d, groups[i].selected, leading: i == 0)
        }
        needsLayout = true
        needsDisplay = true
    }
    override func layout() {
        super.layout()
        guard let d = desk, !isHidden else { return }
        d.alignWindowButtons()
        for (bar, g) in zip(bars, d.groups) {
            let r = g.frame
            bar.frame = CGRect(
                x: r.minX, y: r.maxY - Self.height - frame.minY + 1, width: r.width, height: Self.height - 1)
            bar.needsLayout = true
        }
        needsDisplay = true
    }
    override func draw(_ rect: NSRect) {
        guard let d = desk else { return }
        for bar in bars where bar.superview === self {
            let r = bar.frame
            guard r.width > 0, rect.intersects(r.insetBy(dx: 0, dy: -1)) else { continue }
            headerTone.setFill()
            r.fill()
            bar.drawTint(in: r)
            dividerTone.setFill()
            CGRect(x: r.minX, y: r.minY - 1, width: r.width, height: 1).fill()
        }
        for handle in d.tree?.dividers ?? [] where handle.across {
            guard let region = handle.branch?.area else { continue }
            let gap = CGRect(
                x: handle.frame.minX, y: region.maxY - frame.minY - Self.height, width: PaneDivider.thickness,
                height: Self.height)
            guard gap.intersects(bounds) else { continue }
            PaneDivider.paint(gap, across: true, hot: handle.hover)
        }
    }
    func syncActiveAppearance() {
        needsDisplay = true
        for bar in bars { bar.refreshTabHighlights() }
    }
    private static func icon(for url: URL) -> String {
        let ext = url.ext
        if ext == "pdf" { return "doc.richtext" }
        if ["tex", "latex"].contains(ext) { return "chevron.left.forwardslash.chevron.right" }
        if ["md", "markdown", "mdown"].contains(ext) { return "note.text" }
        if UTType(filenameExtension: ext)?.conforms(to: .image) == true { return "photo" }
        return "doc.plaintext"
    }
    func comparisonMenu(for source: Document? = nil, side: SplitSide? = nil) -> NSMenu? {
        guard let d = desk, let doc = source ?? d.active, let g = d.group(of: doc) else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        guard let side else {
            for dir in [SplitSide.right, .down] {
                let item = NSMenuItem(title: dir.title, action: nil, keyEquivalent: "")
                item.image = systemIcon(dir.symbol, 14)
                item.submenu = comparisonMenu(for: doc, side: dir)
                item.isEnabled = d.canSplit(g, to: dir)
                menu.addItem(item)
            }
            if d.groups.count > 1 {
                menu.addItem(.separator())
                if d.groups.count > 2 {
                    menu.addItem(Choice("合并此栏") { [weak d, weak g] in if let g { d?.merge(g) } })
                }
                menu.addItem(Choice("合并所有分栏") { [weak d, weak doc] in d?.endComparison(keeping: doc) })
            }
            return menu
        }
        if g.documents.count > 1 {
            menu.addItem(
                Choice("移出当前标签") { [weak d, weak doc, weak g] in
                    if let doc, let g { _ = d?.divide(g, adding: doc, side: side) }
                })
            menu.addItem(.separator())
        }
        let openOthers = g.documents.filter { $0 !== doc }
        for other in openOthers {
            let item = Choice(d.displayTitle(other)) { [weak d, weak other, weak g] in
                if let other, let g { _ = d?.divide(g, adding: other, side: side) }
            }
            item.image = systemIcon(other.icon, 13)
            item.toolTip = other.file?.path
            menu.addItem(item)
        }
        let openPaths = Set(d.tabs.compactMap { $0.file?.standardizedFileURL.path })
        let recents = d.recent.filter { url in
            url.ext != "cliospace" && !openPaths.contains(url.standardizedFileURL.path)
                && fm.fileExists(atPath: url.path)
        }.prefix(5)
        if !recents.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let heading = NSMenuItem(title: "最近", action: nil, keyEquivalent: "")
            heading.isEnabled = false
            menu.addItem(heading)
            for url in recents {
                let item = Choice(url.name) { [weak d, weak doc] in
                    if let doc {
                        d?.focus(doc)
                        d?.openForComparison(url, side: side)
                    }
                }
                item.image = systemIcon(Self.icon(for: url), 13)
                item.toolTip = url.path
                menu.addItem(item)
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let chooseItem = Choice("打开文件…") { [weak d, weak doc] in
            if let doc {
                d?.focus(doc)
                d?.selectOtherFile(side: side)
            }
        }
        chooseItem.image = systemIcon("folder", 13)
        menu.addItem(chooseItem)
        let noteItem = Choice("新建笔记") { [weak d, weak doc] in
            guard let d, let doc else { return }
            d.focus(doc)
            d.addForComparison("md", side: side)
        }
        noteItem.image = systemIcon("note.text", 13)
        menu.addItem(noteItem)
        let txtItem = Choice("新建纯文本") { [weak d, weak doc] in
            guard let d, let doc else { return }
            d.focus(doc)
            d.addForComparison("txt", side: side)
        }
        txtItem.image = systemIcon("doc.plaintext", 13)
        menu.addItem(txtItem)
        return menu
    }
    func showComparisonMenu(from anchor: NSView? = nil, for doc: Document? = nil) {
        guard let menu = comparisonMenu(for: doc) else { return }
        let bar = bars.first { $0.doc === desk?.active } ?? first
        let b = anchor ?? bar.compareButton ?? bar
        menu.presentBelow(b, trailing: true)
    }
}

extension Desk {
    func displayTitle(_ doc: Document) -> String {
        guard let file = doc.file, tabs.contains(where: { $0 !== doc && $0.title == doc.title }) else {
            return doc.title
        }
        return doc.title + " · " + (doc.sample ? "示例" : file.folder.name)
    }
    func listMenu(on host: NSView, for source: Document) {
        documentMenu(for: source).presentBelow(host)
    }
    func documentMenu(for source: Document) -> NSMenu {
        let menu = NSMenu()
        let comparing = right != nil
        for doc in group(of: source)?.documents ?? [] {
            let item = Choice(displayTitle(doc)) { [weak self, weak doc, weak source] in
                guard let s = self, let doc, let source else { return }
                if comparing { s.focus(source) }
                s.activate(doc)
            }
            item.toolTip = doc.file?.path
            item.image = systemIcon(doc.icon, 13)
            item.state = source === doc ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if comparing {
            let openHere = Choice("打开文件…") { [weak self, weak source] in
                guard let s = self, let source else { return }
                let p = NSOpenPanel()
                p.allowsMultipleSelection = false
                p.canChooseDirectories = false
                p.prompt = "打开"
                if p.runModal() == .OK, let url = p.url {
                    s.openIntoPane(url, replacing: source)
                }
            }
            openHere.image = systemIcon("folder", 13)
            menu.addItem(openHere)
            let newHere = Choice("新建笔记") { [weak self, weak source] in
                if let source { self?.addIntoPane("md", replacing: source) }
            }
            newHere.image = systemIcon("note.text", 13)
            menu.addItem(newHere)
            let newTxtHere = Choice("新建纯文本") { [weak self, weak source] in
                if let source { self?.addIntoPane("txt", replacing: source) }
            }
            newTxtHere.image = systemIcon("doc.plaintext", 13)
            menu.addItem(newTxtHere)
            menu.addItem(.separator())
            let exitItem = Choice("合并所有分栏") { [weak self, weak source] in
                self?.endComparison(keeping: source)
            }
            exitItem.image = systemIcon("rectangle.split.2x1", 13)
            menu.addItem(exitItem)
        } else {
            menu.addItem(
                Choice("打开文档…") { [weak self, weak source] in
                    if let source { self?.focus(source) }
                    self?.choose()
                })
        }
        return menu
    }
}

private final class FileTab: NSView {
    weak var desk: Desk?
    weak var doc: Document?
    private let pane: Bool
    private var selected: Bool { desk?.group(of: doc)?.selected === doc }
    private let icon = NSImageView(), glyph = NSImageView()
    private let activateButton = TabButton()
    private let close: CloseButton
    let title: String
    private var area: NSTrackingArea?
    private var over = false
    override var mouseDownCanMoveWindow: Bool { false }
    init(desk: Desk, doc: Document, pane: Bool) {
        self.desk = desk
        self.doc = doc
        self.pane = pane
        title = desk.displayTitle(doc)
        close = CloseButton("关闭　" + title)
        super.init(frame: .zero)
        activateButton.document = doc
        activateButton.isBordered = false
        activateButton.title = ""
        activateButton.setButtonType(.momentaryChange)
        activateButton.target = self
        activateButton.action = #selector(pick)
        activateButton.toolTip = (doc.folderPreview ? "临时预览，双击保留标签\n" : "") + (doc.file?.path ?? doc.title)
        activateButton.setAccessibilityLabel(title + (doc.dirty ? "（有修改）" : doc.folderPreview ? "（临时预览）" : ""))
        icon.image = systemIcon(doc.folderPreview ? "eye" : doc.icon, 14)
        icon.contentTintColor = doc.tabTone
        addSubview(icon)
        addSubview(glyph)
        addSubview(activateButton)
        close.handler = { [weak desk, weak doc] in if let doc { desk?.close(doc) } }
        addSubview(close)

        let menu = NSMenu()
        menu.autoenablesItems = false
        if doc.folderPreview {
            menu.addItem(Choice("保留标签") { [weak doc] in doc?.keepTab() })
            menu.addItem(.separator())
        }
        if let g = desk.group(of: doc) {
            for side in [SplitSide.right, .down] {
                let item: NSMenuItem
                if g.documents.count > 1 {
                    item = Choice(side.title) { [weak desk, weak doc, weak g] in
                        if let doc, let g { _ = desk?.divide(g, adding: doc, side: side) }
                    }.when { [weak g, weak desk] in g.map { desk?.canSplit($0, to: side) == true } ?? false }
                } else {
                    item = NSMenuItem(title: side.title, action: nil, keyEquivalent: "")
                    item.submenu = desk.header.comparisonMenu(for: doc, side: side)
                    item.isEnabled = desk.canSplit(g, to: side)
                }
                item.image = systemIcon(side.symbol, 13)
                menu.addItem(item)
            }
            if desk.groups.count > 1 {
                menu.addItem(Choice("合并此栏") { [weak desk, weak g] in if let g { desk?.merge(g) } })
            }
            menu.addItem(.separator())
        }
        if desk.tabs.count > 1 {
            menu.addItem(
                Choice("移至新窗口") { [weak doc, weak desk] in if let doc { desk?.onDetachToNewWindow?(doc) } })
        }
        if let file = doc.file, !doc.sample {
            menu.addItem(Choice("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([file]) })
        }
        menu.addItem(Choice("关闭") { [weak desk, weak doc] in if let doc { desk?.close(doc) } })
        activateButton.menu = menu
        updateGlyph()
    }
    required init?(coder: NSCoder) { fatalError() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let a = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self,
            userInfo: nil)
        area = a
        addTrackingArea(a)
    }
    private func updateGlyph() {
        if pane && selected && doc?.dirty != true && doc?.external != true {
            glyph.image = systemIcon("chevron.down", 10)
            glyph.contentTintColor = quietInk
        } else if doc?.dirty == true || doc?.external == true {
            glyph.image = systemIcon("circle.fill", 7)
            glyph.contentTintColor = doc?.external == true ? amberInk : irisInk
        } else {
            glyph.image = nil
        }
        needsDisplay = true
    }
    override func mouseEntered(with event: NSEvent) {
        over = true
        updateGlyph()
    }
    override func mouseExited(with event: NSEvent) {
        over = false
        updateGlyph()
    }
    override func layout() {
        super.layout()
        icon.frame = CGRect(x: 9, y: (bounds.height - 18) / 2, width: 17, height: 18)
        if pane && selected {
            glyph.isHidden = bounds.width < 105 && doc?.dirty != true && doc?.external != true
            glyph.frame = CGRect(x: bounds.width - 39, y: (bounds.height - 16) / 2, width: 14, height: 16)
        } else {
            glyph.isHidden = glyph.image == nil
            glyph.frame = CGRect(x: 20, y: 5, width: 9, height: 9)
        }
        activateButton.frame = CGRect(x: 0, y: 0, width: bounds.width - 25, height: bounds.height)
        close.frame = CGRect(x: bounds.width - 24, y: (bounds.height - 22) / 2, width: 21, height: 22)
    }
    @objc func pick() {
        guard let desk, let doc else { return }
        if pane && selected && !doc.folderPreview {
            if desk.active !== doc && desk.active?.reader?.commitInlineIfNeeded() != false {
                desk.active = doc
                desk.setWindowTitle()
                desk.header.syncActiveAppearance()
            }
            desk.listMenu(on: self, for: doc)
        } else {
            desk.activate(doc)
        }
    }
    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.6, dy: 0.6), xRadius: 7, yRadius: 7)
        if selected, let doc {
            let focused = doc.active
            let base = focused ? adaptiveInk(0xffffff, 0x414144) : raisedTone
            base.withAlphaComponent(pane && !focused ? 0.68 : 1).setFill()
            bg.fill()
            let edge = pane ? doc.tabTone.withAlphaComponent(focused ? 0.24 : 0.13) : dividerTone
            edge.setStroke()
            bg.lineWidth = pane ? 0.65 : 1
            bg.stroke()
        }
        if over || activateButton.isHighlighted {
            NSColor.labelColor.withAlphaComponent(activateButton.isHighlighted ? 0.085 : 0.045).setFill()
            bg.fill()
        }
        let font = NSFont.systemFont(
            ofSize: 12.5, weight: selected && doc?.folderPreview != true ? .semibold : .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingMiddle
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: selected && doc?.active == true ? primaryInk : quietInk,
            .paragraphStyle: paragraph,
        ]
        let text = title as NSString
        let size = text.size(withAttributes: attrs)
        let trailingSpace: CGFloat = pane && !glyph.isHidden ? 73 : 58
        text.draw(
            in: NSRect(
                x: 31, y: floor((bounds.height - size.height) / 2), width: max(0, bounds.width - trailingSpace),
                height: ceil(size.height) + 1), withAttributes: attrs)
    }
}

final class PaneBar: NSView {
    weak var desk: Desk?
    weak var doc: Document?
    weak var cropButton: Tool?
    private(set) var navigatorButton: Tool?
    weak var writingButton: Tool?
    weak var modeControl: NSControl?
    weak var compareButton: NSView?
    weak var swapButton: Tool?
    weak var exitCompareButton: Tool?
    weak var optionsButton: Tool?
    private var leading = true, lastWidth: CGFloat = -1
    private var pins: [NSView] = []
    private var pages: [NSView] = []
    private var files: [FileTab] = []
    private var trigger: Tool?, allFiles: Tool?
    private var strip: SingleAxisScrollView?
    private var tabWidth: CGFloat = 0
    private let fade = CAGradientLayer()
    func insertion(at x: CGFloat, in group: TabGroup) -> (Int, CGFloat) {
        if let strip, tabWidth > 0 {
            let left = strip.frame.minX, right = strip.frame.maxX
            let offset = strip.contentView.bounds.minX
            let slot = Int(((min(right, max(left, x)) - left + offset) / tabWidth).rounded())
            let index = min(group.documents.count, max(0, slot))
            return (index, min(right, max(left, left + CGFloat(index) * tabWidth - offset)))
        }
        for tab in files where x < tab.frame.midX {
            if let i = group.documents.firstIndex(where: { $0 === tab.doc }) { return (i, tab.frame.minX) }
        }
        if let last = files.last, let i = group.documents.firstIndex(where: { $0 === last.doc }) {
            return (i + 1, last.frame.maxX)
        }
        return (group.documents.count, leadingInset)
    }
    private var isPane: Bool { desk?.right != nil }
    var bandTone: NSColor? { isPane ? doc?.bandTone : nil }

    // Start beside the selected title and diffuse toward the tools. All
    // outside edges meet the same neutral that surrounds an unsplit document.
    func drawTint(in rect: CGRect) {
        guard let color = bandTone, rect.width > 0 else { return }
        let titleEdge = files.first { $0.doc === doc }.map { convert($0.bounds, from: $0).maxX } ?? rect.width * 0.32
        let x = max(0.23, min(0.64, (titleEdge + 5) / rect.width))
        // A single wash on light paper. No vertical shading or specular edge.
        let paper = adaptiveInk(0xfafaf9, 0x29292a)
        paper.setFill()
        rect.fill()
        let ramp: [CGFloat] = [0, x * 0.32, x * 0.74, x, x + (1 - x) * 0.25, x + (1 - x) * 0.68, 1]
        let strength: [CGFloat] = [0, 0.30, 0.88, 1, 0.84, 0.20, 0]
        NSGradient(
            colors: strength.map { color.withAlphaComponent($0) }, atLocations: ramp,
            colorSpace: .sRGB)?.draw(in: rect, angle: 0)
    }
    private var slim: Bool {
        let multiple = (desk?.group(of: doc)?.documents.count ?? 0) > 1
        return (isPane && bounds.width - leadingInset < (multiple ? 620 : 510))
            || (!isPane && bounds.width - leadingInset < 590)
    }
    private var leadingInset: CGFloat {
        guard leading else { return 8 }
        if let folder = desk?.folder {
            if folder.dockWidth > 0 { return 8 }
            return window?.styleMask.contains(.fullScreen) == true ? 44 : 112
        }
        if window?.styleMask.contains(.fullScreen) == true { return 12 }
        guard let button = window?.standardWindowButton(.zoomButton), !button.isHidden else { return 14 }
        let edge = button.convert(button.bounds, to: self).maxX
        return min(98, max(78, ceil(edge) + 15))
    }
    override var mouseDownCanMoveWindow: Bool { true }
    func refreshTabHighlights() {
        for tab in files { tab.needsDisplay = true }
    }
    func render(_ d: Desk, _ document: Document?, leading: Bool) {
        desk = d
        doc = document
        self.leading = leading
        lastWidth = -1
        if document == nil { reset() }
        needsLayout = true
    }
    private func reset() {
        if let strip {
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: strip.contentView)
            strip.layer?.mask = nil
            self.strip = nil
        }
        // A background build may refresh the header while a percentage or page jump is active.
        let scale = doc?.zoomButton
        let page = doc?.visiblePDF?.pageButton
        for v in subviews
        where v !== scale && v !== scale?.minusButton && v !== scale?.plusButton && v !== page {
            v.removeFromSuperview()
        }
        pins = []
        pages = []
        files = []
        trigger = nil
        allFiles = nil
        cropButton = nil
        navigatorButton = nil
        writingButton = nil
        modeControl = nil
        compareButton = nil
        swapButton = nil
        exitCompareButton = nil
        optionsButton = nil
    }
    private static let modes = ["源码", "并排", "预览"]
    func modeMenu(_ editor: Editor) -> NSMenu {
        let m = NSMenu()
        for (id, title) in Self.modes.enumerated() {
            let item = Choice(title) { [weak editor] in editor?.chooseMode(id) }
            item.image = systemIcon(
                ["chevron.left.forwardslash.chevron.right", "rectangle.split.2x1", "eye"][id], 13)
            item.state = (!editor.isWriting && id == editor.mode) ? .on : .off
            m.addItem(item)
        }
        if !editor.isWriting && editor.mode == 1 {
            m.addItem(.separator())
            let sync = Choice("同步滚动") { [weak editor] in editor?.toggleLink() }
            sync.state = editor.linked ? .on : .off
            sync.image = systemIcon("link", 13)
            m.addItem(sync)
        }
        return m
    }
    private func rebuild() {
        reset()
        guard let d = desk, let doc else { return }
        let width = bounds.width
        let room = width - leadingInset
        let compact = isPane || width < 870
        let mini = isPane && room < 360
        let tight = d.folder != nil && isPane && room < 260
        func action(
            _ icon: String, _ caption: String, _ help: String? = nil, selected: Bool = false,
            _ run: @escaping () -> Void
        ) -> Tool {
            Tool(icon, help == nil ? "" : caption, help ?? caption, selected: selected, run)
        }
        if doc.reader?.organizer == nil {
            if let r = doc.visiblePDF, !slim || r.preview || (d.folder != nil && (!tight || !r.editing)) {
                let title = r.preview ? "PDF侧栏" : "文档侧栏"
                let toggle = action(
                    "sidebar.left", (r.navigatorVisible ? "收起" : "展开") + title + "  ⌥⌘S",
                    selected: r.navigatorVisible
                ) { [weak r] in
                    r?.toggleNavigator()
                }
                navigatorButton = toggle
                if !r.preview || doc.editor?.mode == 2 { pins.append(toggle) }
            } else if let e = doc.editor, doc.kind == "md", !slim {
                let toggle = action(
                    "sidebar.left", (e.outlineVisible ? "收起" : "展开") + "文档大纲  ⌥⌘S",
                    selected: e.outlineVisible
                ) { [weak e] in
                    e?.toggleOutline()
                }
                navigatorButton = toggle
                pins.append(toggle)
            }
            if let r = doc.reader {
                if !compact && r.canGoBack {
                    pins.append(action("chevron.backward", "返回跳转前的阅读位置  ⌘[") { r.goBack() })
                }
                if !compact && r.canGoForward {
                    pins.append(action("chevron.forward", "前往下一阅读位置  ⌘]") { r.goForward() })
                }
            }
            if let e = doc.editor, doc.kind == "tex", !isPane && e.mode != 2 && d.folder == nil {
                pins.append(
                    action("folder", "项目文件  ⌥⌘P", selected: e.projectTreeVisible) { [weak e] in
                        e?.toggleProjectTree()
                    })
            }
            if let e = doc.editor, doc.kind == "tex" || doc.kind == "md" {
                if doc.kind == "tex" && !mini {
                    let compile = action(
                        e.busy ? "hourglass" : "play.fill", compact ? "" : "编译",
                        "\(e.buildStatus) · \(e.compiler.rawValue)  ⌘B"
                    ) { [weak doc] in doc?.compile() }
                    compile.tint = e.issue.isEmpty ? adaptiveInk(0x405e4e, 0xb5cdbc) : .systemOrange
                    compile.isEnabled = !e.busy
                    pages.append(compile)
                }
                let useWriting = doc.kind == "md" && WritingFeature.enabled
                let collapsed = (isPane || d.folder != nil) && room < 680
                if useWriting {
                    let writingCompact = (isPane && room < 460) || (!isPane && room < 500)
                    let symbol = systemIcon("pencil.line", 13) != nil ? "pencil.line" : "square.and.pencil"
                    let help =
                        e.isWriting
                        ? "退出写作，返回\(e.presentation.returnLayout.title)  ⌘/"
                        : "进入写作  ⌘/"
                    let write = action(
                        symbol, writingCompact ? "" : "写作", help, selected: e.isWriting
                    ) { [weak e] in e?.toggleWriting() }
                    write.image = systemIcon(symbol, 12.5)
                    write.setAccessibilityLabel(e.isWriting ? "写作（已开启）" : "写作")
                    write.setAccessibilityValue(e.isWriting ? 1 : 0)
                    write.pillActive = e.isWriting

                    let caption = e.isWriting ? "布局" : Self.modes[e.mode]
                    let writingSymbol =
                        systemIcon("rectangle.3.group", 12.5) != nil
                        ? "rectangle.3.group" : "rectangle.split.2x1"
                    let layoutIcon =
                        e.isWriting
                        ? writingSymbol
                        : [
                            "chevron.left.forwardslash.chevron.right", "rectangle.lefthalf.filled", "eye",
                        ][e.mode]
                    let tip = e.isWriting ? "显示布局" : "显示模式 · " + caption
                    let layoutBtn = Tool(
                        mini ? layoutIcon : "chevron.down", mini ? "" : caption, tip, selected: !e.isWriting
                    ) {}
                    if !mini {
                        layoutBtn.image = systemIcon("chevron.down", 9.5)
                        layoutBtn.imagePosition = .imageTrailing
                    } else {
                        layoutBtn.image = systemIcon(layoutIcon, 12.5)
                    }
                    layoutBtn.pillActive = !e.isWriting
                    layoutBtn.setAccessibilityLabel("显示布局")
                    layoutBtn.handler = { [weak self, weak e, weak layoutBtn] in
                        guard let self, let e, let layoutBtn else { return }
                        self.modeMenu(e).presentBelow(layoutBtn)
                    }
                    writingButton = write
                    modeControl = layoutBtn
                    let group = WritingModeGroup(write: write, layout: layoutBtn)
                    pages.append(group)
                    if !e.isWriting && e.mode == 1 && !mini && room >= 560 {
                        pages.append(action("link", "同步滚动", selected: e.linked) { [weak e] in e?.toggleLink() })
                    }
                } else if collapsed {
                    let caption = Self.modes[e.mode]
                    let symbol = [
                        "chevron.left.forwardslash.chevron.right", "rectangle.lefthalf.filled", "eye",
                    ][e.mode]
                    let tip = "显示模式 · " + caption
                    let button = Tool(mini ? symbol : "chevron.down", mini ? "" : caption, tip) {}
                    if !mini {
                        button.image = systemIcon("chevron.down", 10)
                        button.imagePosition = .imageTrailing
                    }
                    button.handler = { [weak self, weak e, weak button] in
                        guard let self, let e, let button else { return }
                        self.modeMenu(e).presentBelow(button)
                    }
                    modeControl = button
                    pages.append(button)
                } else {
                    let segment = Segment(Self.modes, e.mode) { [weak e] n in
                        e?.chooseMode(n)
                    }
                    segment.setAccessibilityLabel("显示模式")
                    modeControl = segment
                    pages.append(segment)
                }
                if !useWriting && !collapsed && e.mode == 1 {
                    pages.append(action("link", "同步滚动", selected: e.linked) { [weak e] in e?.toggleLink() })
                }
                if !isPane { pages.append(separator(true)) }
                if e.mode == 1, let nav = navigatorButton { pages.append(nav) }
            }
            if let r = doc.visiblePDF, !slim, doc.reader != nil || doc.editor?.mode == 2 {
                pages.append(r.pageButton)
            }
            if let zoom = doc.zoomButton {
                zoom.sync()
                if isPane || width < 830 {
                    pages.append(zoom)
                } else {
                    pages += [zoom.minusButton, zoom, zoom.plusButton]
                }
            }
            if !slim { pages.append(separator(true)) }
            if doc.canCapture, !tight {
                let shot = action("camera.viewfinder", "框选截图", selected: doc.cropping) { [weak doc] in
                    doc?.capture()
                }
                if shot.image == nil { shot.image = systemIcon("camera", 14) }
                pages.append(shot)
                cropButton = shot
            }
            if let r = doc.reader, !mini || r.editing {
                let edit = action(
                    r.editing ? "" : "pencil.tip", r.editing ? "完成" : (compact ? "" : "编辑"),
                    "编辑PDF  ⌘E", selected: r.editing
                ) { r.toggleEditing() }
                edit.strong = r.editing
                pages.append(edit)
            }
            if doc.kind != "image" && !slim {
                pages.append(
                    action("magnifyingglass", "查找  ⌘F") { [weak d, weak doc] in
                        if let doc {
                            d?.focus(doc)
                            d?.find()
                        }
                    })
            }
        }
        if doc.external && !mini {
            let save = action("exclamationmark.triangle", "磁盘版本已更改，点击刷新文档") { [weak doc] in
                doc?.refreshDocument()
            }
            save.tint = .systemOrange
            pages.append(save)
        }
        let lastPair = d.groups.count == 2 && !leading
        if lastPair && d.canLink && !mini {
            pages.append(action("link", "同步两份PDF的滚动", selected: d.linkedPDF) { [weak d] in d?.toggleLinked() })
        }
        if lastPair && !slim {
            let across = d.tree?.dividers.first?.across == true
            let swap = action(
                across ? "arrow.left.arrow.right" : "arrow.up.arrow.down", across ? "交换左右栏" : "交换上下栏"
            ) { [weak d] in d?.swapPanes() }
            pages.append(swap)
            swapButton = swap
        }
        if !mini {
            let splitBtn = Tool("rectangle.split.2x1", "", "拆分此栏") {}
            splitBtn.handler = { [weak d, weak doc, weak splitBtn] in
                d?.header.showComparisonMenu(from: splitBtn, for: doc)
            }
            pages.append(splitBtn)
            compareButton = splitBtn
        }
        if lastPair && !slim {
            let exitBtn = action("rectangle", "合并分栏  ⌘\\", selected: true) { [weak d] in
                d?.endComparison()
            }
            pages.append(exitBtn)
            exitCompareButton = exitBtn
        }
        let menu = options(doc)
        pages.append(menu)
        optionsButton = menu
        let controls = pins + pages
        var total: CGFloat = 0
        for v in controls {
            if v.superview !== self { addSubview(v) }
            let isRule = v is Surface
            var w = ceil(v.intrinsicContentSize.width)
            var h = ceil(v.intrinsicContentSize.height)
            if isRule {
                w = 1
                h = 15
            }
            if v is NSSegmentedControl {
                w += 4
                h = max(24, h)
            }
            if v is WritingModeGroup { h = 24 }
            if v is NSTextField { w = min(100, w) }
            if v === doc.visiblePDF?.pageButton { w = max(w, 64) }
            if v is ZoomButton { w = max(mini ? 50 : 62, w) }
            if mini && room < 260, let button = v as? Tool, button.title.isEmpty { w = min(w, 26) }
            if v === doc.zoomButton?.minusButton || v === doc.zoomButton?.plusButton { w = 20 }
            v.frame.size = NSSize(width: max(1, w), height: max(1, h))
            total += w + (isRule ? 16 : 6)
        }
        let group = d.group(of: doc)
        let shown = group?.documents ?? [doc]
        let space = room - total - 14
        if !isPane || space > 134 {
            let plus = more("plus", "在此栏打开或新建") { [weak d, weak doc] in
                guard let d, let doc else { return [] }
                return [
                    (
                        "打开文档…       ⌘O",
                        {
                            d.focus(doc)
                            d.choose()
                        }
                    ), ("打开文件夹…    ⇧⌘O", { d.chooseFolder() }), ("", {}),
                    ("新建笔记         ⌘N", { d.addIntoPane("md", replacing: doc) }),
                    ("新建TeX文档  ⇧⌘N", { d.addIntoPane("tex", replacing: doc) }),
                    ("新建纯文本", { d.addIntoPane("txt", replacing: doc) }),
                ]
            }
            addSubview(plus)
            trigger = plus
        }
        let limit = max(1, Int((space - (trigger == nil ? 0 : 30)) / (isPane ? 112 : 129)))
        if shown.count > limit {
            let scroll = SingleAxisScrollView(horizontal: true)
            scroll.wantsLayer = true
            scroll.documentView = NSView()
            scroll.horizontalLineScroll = 36
            scroll.setAccessibilityLabel("本栏标签")
            addSubview(scroll)
            strip = scroll
            if !isPane || space >= 120 {
                let list = Tool("chevron.down", "", "本栏的所有文档") {}
                list.handler = { [weak list, weak d, weak doc] in
                    if let list, let doc { d?.listMenu(on: list, for: doc) }
                }
                allFiles = list
                addSubview(list)
            }
        } else {
            group?.tabOffset = 0
            group?.revealSelectedTab = true
            for t in shown {
                let tab = FileTab(desk: d, doc: t, pane: isPane && shown.count == 1)
                addSubview(tab)
                files.append(tab)
            }
        }
        for v in [
            doc.visiblePDF?.pageButton, doc.zoomButton, doc.zoomButton?.minusButton,
            doc.zoomButton?.plusButton,
        ].compactMap({ $0 }) where v.superview === self && !pages.contains(where: { $0 === v }) {
            v.removeFromSuperview()
        }
    }

    func revealSelection() {
        guard let group = desk?.group(of: doc) else { return }
        group.revealSelectedTab = true
        if let strip { positionTabs(strip, group) }
    }

    private func positionTabs(_ strip: SingleAxisScrollView, _ group: TabGroup) {
        let clip = strip.contentView
        var rect = clip.bounds
        rect.origin.x = group.tabOffset
        if group.revealSelectedTab, let index = group.documents.firstIndex(where: { $0 === group.selected }) {
            let start = CGFloat(index) * tabWidth
            rect.origin.x = min(start, max(rect.minX, start + tabWidth - rect.width))
        }
        let origin = clip.constrainBoundsRect(rect).origin
        group.tabOffset = origin.x
        clip.scroll(to: origin)
        strip.reflectScrolledClipView(clip)
        updateVisibleTabs()
    }

    @objc private func scrolledTabs(_ note: Notification) {
        guard let clip = note.object as? NSClipView, let group = desk?.group(of: doc),
            group.tabOffset != clip.bounds.minX else { return }
        group.revealSelectedTab = false
        group.tabOffset = clip.bounds.minX
        updateVisibleTabs()
    }

    // Only visible tabs need buttons, tracking areas and context menus.
    private func updateVisibleTabs() {
        guard let strip, let host = strip.documentView, let desk, let group = desk.group(of: doc),
            tabWidth > 0 else { return }
        let visible = strip.contentView.bounds
        let start = max(0, Int(floor(visible.minX / tabWidth)))
        let end = min(group.documents.count, Int(ceil(visible.maxX / tabWidth)))
        var next = [FileTab]()
        for i in start..<max(start, end) {
            let item = group.documents[i]
            let tab = files.first { $0.doc === item } ?? FileTab(desk: desk, doc: item, pane: isPane && allFiles == nil)
            if tab.superview !== host { host.addSubview(tab) }
            tab.frame = CGRect(x: CGFloat(i) * tabWidth, y: 0, width: tabWidth - 2, height: 30)
            next.append(tab)
        }
        for old in files where !next.contains(where: { $0 === old }) { old.removeFromSuperview() }
        files = next
        let solid = NSColor.black.cgColor, clear = NSColor.clear.cgColor
        let amount = min(0.16, 10 / max(1, visible.width))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fade.frame = strip.bounds
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        fade.locations = [0, NSNumber(value: Double(amount)), NSNumber(value: Double(1 - amount)), 1]
        fade.colors = [visible.minX > 0 ? clear : solid, solid, solid, visible.maxX < host.frame.width ? clear : solid]
        if strip.layer?.mask !== fade { strip.layer?.mask = fade }
        CATransaction.commit()
        if isPane { superview?.needsDisplay = true }
    }

    override func layout() {
        super.layout()
        guard let doc, bounds.width > 0 else { return }
        defer { lastWidth = bounds.width }
        if lastWidth < 0 || abs(lastWidth - bounds.width) > 0.2 { rebuild() }
        let mid = bounds.height * 0.5
        var x = leadingInset
        var edge = bounds.width - 9
        func place(_ v: NSView, x: CGFloat) {
            v.frame.origin = NSPoint(x: x, y: floor(mid - v.frame.height * 0.5))
        }
        for v in pins {
            place(v, x: x)
            x += v.frame.width + 2
        }
        x += 3
        let zoomMinus = doc.zoomButton?.minusButton
        let zoomPlus = doc.zoomButton?.plusButton
        let reversed = Array(pages.reversed())
        for (i, v) in reversed.enumerated() {
            let next = i + 1 < reversed.count ? reversed[i + 1] : nil
            let innerZoomGap =
                (v === zoomPlus && next === doc.zoomButton)
                || (v === doc.zoomButton && next === zoomMinus)
            let rightMargin: CGFloat =
                v is Surface
                ? 8 : (v === zoomPlus || v === doc.zoomButton && next === zoomMinus) ? 2 : isPane ? 1 : 3
            let leftMargin: CGFloat =
                v is Surface ? 8 : innerZoomGap ? 0 : isPane ? 1 : 3
            edge -=
                v.frame.width
                + (i > 0 && (reversed[i - 1] === zoomPlus || reversed[i - 1] === doc.zoomButton)
                    && (v === doc.zoomButton || v === zoomMinus) ? 0 : rightMargin)
            place(v, x: edge)
            edge -= leftMargin
        }
        let room = edge - x - 5 - (trigger == nil ? 0 : 30) - (allFiles == nil ? 0 : 30)
        if let strip, let group = desk?.group(of: doc) {
            let width = max(46, floor(room))
            let fresh = strip.frame.width == 0
            if fresh || strip.frame.width != width {
                strip.frame = CGRect(x: x, y: floor(mid - 15), width: width, height: 30)
                tabWidth = min(width, isPane ? 136 : 156)
                strip.documentView?.frame.size = CGSize(width: CGFloat(group.documents.count) * tabWidth, height: 30)
                strip.layoutSubtreeIfNeeded()
                positionTabs(strip, group)
                if fresh {
                    strip.contentView.postsBoundsChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(scrolledTabs(_:)),
                        name: NSView.boundsDidChangeNotification, object: strip.contentView)
                }
            }
            x += width
        } else {
            let equal = floor(room / CGFloat(max(files.count, 1)))
            for tab in files {
                let name = (tab.title as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: .medium)
                ]).width
                let ideal = isPane ? min(270, max(96, name + 82)) : min(210, max(109, name + 65))
                let w = max(46, min(equal, ideal))
                tab.frame = NSRect(x: x, y: floor(mid - 15), width: w - 2, height: 30)
                x += w
            }
        }
        for btn in [allFiles, trigger].compactMap({ $0 }) {
            btn.frame = NSRect(x: x, y: floor(mid - 14), width: 28, height: 28)
            x += 29
        }
    }

    private func engineChoices(_ e: Editor, _ d: Document) -> [(String, () -> Void)] {
        var opts: [(String, () -> Void)] = []
        for engine in Compiler.allCases {
            opts.append(
                (
                    (engine == e.compiler ? "✓  " : "") + engine.rawValue,
                    {
                        guard e.compiler != engine else { return }
                        e.compiler = engine
                        if e.live { e.build() }
                        self.desk?.toolbar()
                    }
                ))
        }
        opts.append(("", {}))
        opts.append(
            (
                e.live ? "暂停自动编译" : "启用自动编译",
                {
                    if e.live {
                        e.live = false
                        e.pending?.cancel()
                        e.queueAgain = false
                        self.desk?.toolbar()
                    } else {
                        d.compile()
                    }
                }
            ))
        opts.append(
            (
                "选择主文件…",
                {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.init(filenameExtension: "tex") ?? .plainText]
                    p.directoryURL = e.file?.folder
                    if p.runModal() == .OK {
                        e.root = p.url
                        e.live = false
                        d.compile()
                    }
                }
            ))
        if e.root != nil {
            opts.append(
                (
                    "自动识别主文件",
                    {
                        e.root = nil
                        e.live = false
                        self.desk?.toolbar()
                    }
                ))
        }
        if !e.issue.isEmpty { opts.append(("查看编译错误", { e.showIssue() })) }
        return opts
    }
    private func options(_ doc: Document) -> Tool {
        let b = Tool("ellipsis", "", "更多文档操作") {}
        b.handler = { [weak b, weak doc, weak desk, weak self] in
            guard let self, let b, let desk, let d = doc else { return }
            desk.focus(d)
            let m = NSMenu()
            m.autoenablesItems = false
            func add(_ name: String, _ icon: String, _ enabled: Bool = true, _ run: @escaping () -> Void) {
                let item = Choice(name) { run() }
                item.image = systemIcon(icon, 13)
                item.isEnabled = enabled
                m.addItem(item)
            }
            if d.canRefresh {
                add("刷新文档", "arrow.clockwise") { d.refreshDocument() }
            }
            if d.kind != "image" {
                add("保存", "square.and.arrow.down", d.dirty || d.file == nil || d.sample) {
                    d.saveInteractive()
                }
                add("另存为…", "doc.on.doc") { d.saveInteractive(as: true) }
            }
            if d.kind == "pdf" { add("导出…", "square.and.arrow.up") { d.exportCopy() } }
            if d.kind == "md" || d.kind == "tex" {
                add("导出PDF…", "square.and.arrow.up", d.kind != "tex" || d.editor?.buildStatus == "已更新") {
                    if d.kind == "tex", d.editor?.exportReady != true {
                        desk.toolbar()
                        alert("预览已过期", "请先重新编译后再导出PDF。")
                        return
                    }
                    desk.exportPDF()
                }
            }
            if let e = d.editor, d.kind == "tex" {
                add("打包工程…", "archivebox", e.buildStatus == "已更新") {
                    if !e.exportReady {
                        desk.toolbar()
                        alert("预览已过期", "请先重新编译后再打包工程。")
                        return
                    }
                    d.packageProject()
                }
                m.addItem(.separator())
                add(e.projectTreeVisible ? "收起项目文件" : "TeX项目文件", "folder") {
                    if desk.folder?.shown == true { desk.folder?.toggleVisibility() }
                    e.toggleProjectTree()
                }
                if self.isPane && self.bounds.width - self.leadingInset < 360 {
                    add("编译", "play.fill", !e.busy) { d.compile() }
                }
                let settings = NSMenuItem(title: "编译选项", action: nil, keyEquivalent: "")
                settings.image = systemIcon("slider.horizontal.3", 13)
                let sub = NSMenu()
                for (name, action) in self.engineChoices(e, d) {
                    sub.addItem(name.isEmpty ? .separator() : Choice(name, "", .command, action))
                }
                settings.submenu = sub
                m.addItem(settings)
            }
            let slim = self.slim
            if slim && d.kind != "image" { add("查找…", "magnifyingglass") { desk.find() } }
            if let r = d.visiblePDF, r.organizer == nil {
                m.addItem(.separator())
                if self.navigatorButton == nil { add("文档侧栏", "sidebar.left") { r.toggleNavigator() } }
                if r.pageButton.superview == nil { add("前往页面…", "number") { r.pickPage() } }
                add(r.bookmarks[r.number] == nil ? "添加书签" : "移除书签", "bookmark") { r.toggleBookmark() }
                if r.pdf.currentSelection != nil { add("固定选区", "pin") { r.pin() } }
            }
            if d.canCapture && self.cropButton == nil { add("框选截图", "camera.viewfinder") { d.capture() } }
            if let r = d.reader, r.organizer == nil {
                if self.isPane && self.bounds.width - self.leadingInset < 360 && !r.editing {
                    add("编辑PDF", "pencil.tip") { r.toggleEditing() }
                }
                add("组织页面", "square.grid.2x2") { r.toggleOrganizer() }
                m.addItem(.separator())
                add("打开笔记", "note.text") { r.excerpt?("", r.number) }
            } else if d.kind == "md" || d.kind == "tex" {
                m.addItem(.separator())
                if d.kind == "md", self.navigatorButton == nil, let e = d.editor {
                    add(e.outlineVisible ? "收起文档大纲" : "文档大纲", "sidebar.left") { e.toggleOutline() }
                }
                add("打开笔记", "note.text") { desk.openNotes(d, "", d.visiblePDF?.number ?? 0) }
            }
            if self.isPane && self.compareButton == nil {
                m.addItem(.separator())
                let split = NSMenuItem(title: "分栏", action: nil, keyEquivalent: "")
                split.image = systemIcon("rectangle.split.2x1", 13)
                split.submenu = desk.header.comparisonMenu(for: d)
                m.addItem(split)
            }
            if desk.groups.count == 2 && !self.leading && self.swapButton == nil {
                if desk.canLink && self.bounds.width - self.leadingInset < 360 {
                    add(desk.linkedPDF ? "停止同步滚动" : "同步滚动", "link") { desk.toggleLinked() }
                }
                let across = desk.tree?.dividers.first?.across == true
                add(across ? "交换左右栏" : "交换上下栏", across ? "arrow.left.arrow.right" : "arrow.up.arrow.down") {
                    desk.swapPanes()
                }
            }
            if !m.items.isEmpty && (d.file != nil && !d.sample || desk.tabs.count > 1) {
                m.addItem(.separator())
            }
            if let file = d.file, !d.sample {
                add("在访达中显示", "folder") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
            }
            if desk.tabs.count > 1 {
                add("移至新窗口", "macwindow.badge.plus") { desk.onDetachToNewWindow?(d) }
            }

            m.presentBelow(b, trailing: true)
        }
        return b
    }
}
