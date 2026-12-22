import AppKit

private enum LibraryStyle {
    // A broad pool of warm light, with a faint violet cast only in the shade.
    static let paper = [
        adaptiveInk(0xfafaf8, 0x2d2d2d),
        headerTone,
        canvasTone,
        adaptiveInk(0xebeaee, 0x201f22),
    ]
    static let ink = adaptiveInk(0x242a27, 0xe5e8e4)
    static let secondary = adaptiveInk(0x5c625f, 0xb0b3af)
    static let openPurple = adaptiveInk(0x685f83, 0xc5bcde)
    static let actionText = adaptiveInk(0xffffff, 0x1e1a28)
    static let control = raisedTone
    static let iris = adaptiveInk(0x615e6c, 0xc7c4cf)
    static let selected = adaptiveInk(0xe8e7eb, 0x39383e)

    static func titleFont(_ size: CGFloat) -> NSFont {
        NSFont(name: "STSongti-SC-Bold", size: size) ?? .systemFont(ofSize: size, weight: .semibold)
    }
}

private final class LibraryRows: NSView {
    override var isFlipped: Bool { true }
}

final class LibraryView: NSView {
    private weak var desk: Desk?
    private let wordmark = NSImageView()
    private let resume = LibraryAction(.resume, "返回阅读")
    private let create = LibraryAction(.create, "新建")
    private let open = LibraryAction(.open, "打开")
    private let section = RecentHeading(labelWithString: "最近打开")
    private let empty = label("暂无最近打开的文稿", 14, .regular, LibraryStyle.secondary)
    private let undoClear = Tool("arrow.uturn.backward", "撤销清空") {}
    private struct UndoState {
        let history: Desk.RecentHistory
        let position: CGPoint
        let deadline: TimeInterval
    }
    private var undoState: UndoState?
    private var expiry: Timer?
    private let mist = PaperMist()
    private var reflowTimer: Timer?
    private var heldSize = CGSize.zero
    private func cancelReflow() {
        reflowTimer?.invalidate()
        reflowTimer = nil
    }
    private let switcher = NSSegmentedControl()
    private let list = NSScrollView()
    private let rows = LibraryRows()
    private var items = [LibraryFile]()
    private var resetScroll = true
    private var gallery: Bool { switcher.selectedSegment == 0 }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { true }

    init(_ d: Desk) {
        desk = d
        super.init(frame: NSRect(x: 0, y: 0, width: 1100, height: 700))
        wordmark.imageScaling = .scaleProportionallyUpOrDown
        wordmark.setAccessibilityLabel("Clio")
        updateWordmark()
        resume.handler = { [weak d] in d?.leaveHome() }
        resume.isHidden = d.tabs.isEmpty
        if !d.tabs.isEmpty {
            resume.toolTip = "返回当前阅读" + (d.tabs.count > 1 ? "（共\(d.tabs.count)份文稿）" : "")
        }
        create.handler = { [weak self] in self?.newDocumentMenu() }
        open.handler = { [weak d] in _ = d?.choose() }
        open.keyEquivalent = "\r"
        open.toolTip = "打开文稿或文件夹（⌘O）"
        section.attributedStringValue = NSAttributedString(
            string: "最近打开",
            attributes: [
                .font: LibraryStyle.titleFont(17), .kern: 1,
                .foregroundColor: LibraryStyle.ink,
            ])
        section.wantsLayer = true
        section.onHold = { [weak self] in self?.clearHistory() }
        undoClear.isHidden = true
        undoClear.handler = { [weak self] in self?.undoClearHistory() }
        undoClear.normal = LibraryStyle.control
        undoClear.tint = irisInk
        undoClear.layer?.shadowOpacity = 0.09
        undoClear.layer?.shadowRadius = 6
        undoClear.layer?.shadowOffset = CGSize(width: 0, height: -2)
        empty.alignment = .center
        rows.wantsLayer = true
        rows.addSubview(empty)
        switcher.segmentCount = 2
        switcher.trackingMode = .selectOne
        switcher.segmentStyle = .texturedRounded
        switcher.selectedSegmentBezelColor = LibraryStyle.selected
        switcher.setAccessibilityLabel("文稿排列方式")
        switcher.selectedSegment = UserDefaults.standard.bool(forKey: "clioLibraryList") ? 1 : 0
        updateSwitcher()
        switcher.target = self
        switcher.action = #selector(changeLayout)
        list.drawsBackground = false
        list.automaticallyAdjustsContentInsets = false
        list.hasVerticalScroller = true
        list.autohidesScrollers = true
        list.scrollerStyle = .overlay
        list.documentView = rows
        list.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(loadVisible), name: NSView.boundsDidChangeNotification,
            object: list.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(recentsChanged), name: Desk.recentsChanged, object: nil)
        // Keep the departing ink behind the next page when the gap closes.
        for view in [wordmark, resume, create, open, section, switcher, mist, list, undoClear] as [NSView] {
            addSubview(view)
        }
        reloadRows()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            expireUndo()
            cancelReflow()
            mist.stop()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateWordmark()
        needsDisplay = true
    }

    private func updateWordmark() {
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        wordmark.image = NSImage(named: dark ? "ClioCameoDark" : "ClioCameoLight")
    }

    private func newDocumentMenu() {
        let menu = NSMenu()
        let md = Choice("Markdown文稿", "n") { [weak desk] in desk?.add() }
        md.image = systemIcon("square.and.pencil")
        let tex = Choice("LaTeX文稿", "n", [.command, .shift]) { [weak desk] in desk?.add("tex") }
        tex.image = systemIcon("chevron.left.forwardslash.chevron.right")
        let txt = Choice("纯文本文稿") { [weak desk] in desk?.add("txt") }
        txt.image = systemIcon("doc.plaintext")
        menu.addItem(md)
        menu.addItem(tex)
        menu.addItem(txt)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: create.bounds.maxY + 4), in: create)
    }

    private func updateSwitcher() {
        for (i, symbol) in ["square.grid.2x2", "list.bullet"].enumerated() {
            let title = i == 0 ? "缩略图" : "列表"
            let tint = i == switcher.selectedSegment ? LibraryStyle.iris : LibraryStyle.secondary
            let icon = systemIcon(symbol, 13)?.withSymbolConfiguration(.init(paletteColors: [tint]))
            icon?.accessibilityDescription = title
            switcher.setImage(icon, forSegment: i)
            switcher.setWidth(32, forSegment: i)
            switcher.setToolTip(title, forSegment: i)
        }
    }

    @objc private func changeLayout() {
        cancelReflow()
        mist.stop()
        updateSwitcher()
        UserDefaults.standard.set(!gallery, forKey: "clioLibraryList")
        resetScroll = true
        needsLayout = true
    }

    @objc private func recentsChanged(_ notification: Notification) {
        guard let sender = notification.object as? Desk, sender !== desk, window != nil else { return }
        if sender.recent.isEmpty { expireUndo() }
        reloadRows()
    }

    private func clearHistory() {
        guard let history = desk?.clearRecentHistory() else { return }
        let position = list.documentVisibleRect.origin
        expireUndo()
        mist.stop()
        for item in items where list.documentVisibleRect.intersects(item.frame) {
            item.dissolve(in: mist)
        }
        reloadRows(keepingMist: true)
        layoutSubtreeIfNeeded()
        mist.revealEmpty(empty)
        undoClear.isHidden = false
        PaperMist.appear(undoClear)
        let duration: TimeInterval = 4
        undoState = UndoState(history: history, position: position, deadline: CACurrentMediaTime() + duration)
        let timer = Timer(timeInterval: duration, repeats: false) {
            [weak self] _ in self?.expireUndo()
        }
        expiry = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func expireUndo() {
        expiry?.invalidate()
        expiry = nil
        undoState = nil
        undoClear.isHidden = true
    }

    private func undoClearHistory() {
        guard let state = undoState else { return }
        expireUndo()
        guard CACurrentMediaTime() < state.deadline else { return }
        desk?.restoreRecentHistory(state.history)
        reloadRows()
        layoutSubtreeIfNeeded()
        let clip = list.contentView
        clip.scroll(to: clip.constrainBoundsRect(CGRect(origin: state.position, size: clip.bounds.size)).origin)
        list.reflectScrolledClipView(clip)
        loadVisible()
        PaperMist.appear(rows)
    }

    func removeRecord(_ file: URL) {
        guard let index = items.firstIndex(where: { $0.file.path == file.path }) else { return }
        let item = items.remove(at: index)
        item.dissolve(in: mist)
        item.removeButton.removeFromSuperview()
        item.removeFromSuperview()
        section.canClear = !items.isEmpty
        cancelReflow()
        // Leave real hit targets under their covers until the ink is nearly gone.
        // Repeated removals share a single reflow from the last visible layout.
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            heldSize = bounds.size
            let timer = Timer(timeInterval: PaperMist.reflowDelay, repeats: false) { [weak self] _ in
                self?.closeRecentGap()
            }
            reflowTimer = timer
            RunLoop.main.add(timer, forMode: .common)
        } else {
            closeRecentGap()
        }
    }

    private func closeRecentGap() {
        cancelReflow()
        let previous = items.map { item in
            let origin = mist.location(of: item)
            return (item, CGPoint(x: origin.x + item.bounds.midX, y: origin.y))
        }
        needsLayout = true
        layoutSubtreeIfNeeded()
        if !empty.isHidden { PaperMist.appear(empty) }
        for (remaining, center) in previous {
            mist.closeGap(from: center, item: remaining, button: remaining.removeButton, gallery: gallery)
        }
    }

    func reloadRows(keepingMist: Bool = false) {
        guard let d = desk else { return }
        section.cancelHold()
        cancelReflow()
        if !keepingMist { mist.stop() }
        for item in items {
            item.removeButton.removeFromSuperview()
            item.removeFromSuperview()
        }
        items.removeAll()
        let urls = d.recent
        section.canClear = !urls.isEmpty
        let dates = d.recentDates
        for url in urls {
            let examples = d.example(url)
            let page =
                url.ext == "pdf"
                ? (examples ? 1 : UserDefaults.standard.integer(forKey: "page:" + url.path)) : 0
            let detail: String
            if examples {
                detail =
                    ["pdf": "示例 · 插图与引用", "tex": "示例 · 编译预览", "md": "示例 · 公式与表格"][url.ext] ?? ""
            } else {
                let location = url.folder.lastPathComponent
                let time = dates[url.path].map(Self.relativeTime) ?? location
                let kind =
                    [
                        "md": "Markdown", "markdown": "Markdown", "mdown": "Markdown", "tex": "LaTeX",
                        "latex": "LaTeX", "cliospace": "工作空间",
                    ][url.ext] ?? url.ext.uppercased()
                let info = url.ext == "pdf" ? "第\(page + 1)页" : kind
                let duplicate = urls.contains { $0 != url && $0.name == url.name }
                let exists = fm.fileExists(atPath: url.path)
                detail = [exists ? info : "文件已移走", duplicate ? location : time].filter { !$0.isEmpty }.joined(
                    separator: " · ")
            }
            let item = LibraryFile(url, page: page, detail: detail)
            item.handler = { [weak d] in
                if !examples && !fm.fileExists(atPath: url.path) {
                    switch confirm("找不到“" + url.name + "”", url.folder.path, buttons: ["重新定位…", "取消", "移除记录"]) {
                    case 0: if d?.choose() != nil { d?.forget(url) }
                    case 2: d?.forget(url)
                    default: break
                    }
                    return
                }
                if examples { d?.sample(url.ext) } else { d?.open(url) }
            }
            item.removeButton.handler = { [weak d] in d?.forget(url) }
            let menu = NSMenu()
            if !examples {
                item.toolTip = (url.path as NSString).abbreviatingWithTildeInPath
                menu.addItem(Choice("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
            }
            menu.addItem(Choice("从最近打开中移除") { [weak d] in d?.forget(url) })
            item.menu = menu
            items.append(item)
            rows.addSubview(item)
            rows.addSubview(item.removeButton)
        }
        resetScroll = true
        needsLayout = true
    }

    private static func relativeTime(_ date: Date) -> String {
        let elapsed = max(0, Int(-date.timeIntervalSinceNow))
        if elapsed < 60 { return "刚刚" }
        if elapsed < 3600 { return "\(elapsed / 60)分钟前" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "\(elapsed / 3600)小时前" }
        if calendar.isDateInYesterday(date) { return "昨天" }
        let format = DateFormatter()
        format.dateFormat = calendar.isDate(date, equalTo: Date(), toGranularity: .year) ? "M月d日" : "yyyy年M月d日"
        return format.string(from: date)
    }

    override func layout() {
        super.layout()
        if reflowTimer != nil {
            guard bounds.size != heldSize else { return }
            cancelReflow()
        }
        let columns = bounds.width >= 1110 ? 4 : 3
        let width = min(columns == 4 ? 948 : 730, floor(bounds.width * 0.80))
        let left = floor((bounds.width - width) / 2)
        let cover = min(154, floor(bounds.width * 0.159), floor(bounds.height * 0.28))
        let coverHeight = round(cover * 1.38)
        let gap = min(42, round(bounds.width * 0.042))
        let topInset = min(27, round(bounds.width * 0.026))
        let headerHeight = 58 + gap + 28 + topInset
        // Keep the header anchored in the upper-middle regardless of recent document count.
        let top = max(46, min(88, floor(bounds.height * 0.11)))
        wordmark.frame = NSRect(x: left, y: top + 7, width: 88, height: 44)
        resume.isHidden = desk?.tabs.isEmpty != false
        resume.frame = NSRect(x: left + width - 298, y: top + 12, width: 102, height: 34)
        create.frame = NSRect(x: left + width - 186, y: top + 12, width: 99, height: 34)
        open.frame = NSRect(x: left + width - 77, y: top + 12, width: 77, height: 34)
        let second = top + 58 + gap
        section.frame = NSRect(x: left - 2, y: second + 2, width: 76, height: 24)
        undoClear.frame = NSRect(x: floor(bounds.midX - 54), y: bounds.maxY - 56, width: 108, height: 32)
        switcher.frame = NSRect(x: left + width - 70, y: second, width: 70, height: 28)
        empty.isHidden = !items.isEmpty
        let start = top + headerHeight - 10
        list.frame = NSRect(
            x: left - 8, y: start, width: width + 16, height: max(0, bounds.height - start - 15))
        mist.frame = list.frame
        let step = gallery ? coverHeight + 91 : 76
        let cols = gallery ? min(columns, max(1, items.count)) : 1
        let count = (items.count + cols - 1) / cols
        let size = list.contentSize
        let span = min((size.width - 6) / CGFloat(cols), gallery ? 300 : size.width)
        let origin = (size.width - span * CGFloat(cols)) / 2
        rows.frame = NSRect(x: 0, y: 0, width: size.width, height: max(size.height, CGFloat(count) * step))
        empty.frame = NSRect(x: 0, y: round(size.height * 0.36), width: size.width, height: 24)
        for (i, item) in items.enumerated() {
            item.coverWidth = gallery ? cover : 35
            item.frame = NSRect(
                x: round(origin + CGFloat(i % cols) * span), y: CGFloat(i / cols) * step,
                width: floor(span), height: step)
            let x = gallery ? item.frame.midX + cover / 2 - 9 : item.frame.maxX - 32
            let y = gallery ? item.frame.minY : item.frame.midY - 11
            item.removeButton.frame = NSRect(x: round(x), y: round(y), width: 22, height: 22)
        }
        if resetScroll {
            list.contentView.scroll(to: .zero)
            list.reflectScrolledClipView(list.contentView)
            resetScroll = false
        }
        loadVisible()
    }
    @objc private func loadVisible() {
        let visible = list.documentVisibleRect.insetBy(dx: 0, dy: -50)
        for item in items where visible.intersects(item.frame) { item.loadPreview() }
    }
    override func draw(_ dirtyRect: NSRect) {
        guard bounds.width > 0, bounds.height > 0,
            let context = NSGraphicsContext.current?.cgContext,
            let light = NSGradient(
                colors: LibraryStyle.paper, atLocations: [0, 0.36, 0.68, 1], colorSpace: .sRGB)
        else { return }
        // Normalize the two axes separately so the light reaches across wide windows.
        context.saveGState()
        context.scaleBy(x: bounds.width, y: bounds.height * 1.2)
        let center = CGPoint(x: wordmark.frame.midX / bounds.width, y: -0.04)
        light.draw(
            fromCenter: center, radius: 0, toCenter: center, radius: 1.13,
            options: [.drawsAfterEndingLocation])
        context.restoreGState()
        // Continue the title area into the paper without drawing an empty bar.
        let height = WorkspaceHeader.height
        NSGradient(starting: headerTone, ending: headerTone.withAlphaComponent(0))?.draw(
            from: CGPoint(x: 0, y: height * 0.65), to: CGPoint(x: 0, y: height * 2.3),
            options: [.drawsBeforeStartingLocation])
    }
}

private class LibraryButton: NSButton {
    var handler: (() -> Void)?
    private(set) var over = false
    private var area: NSTrackingArea?
    override var isFlipped: Bool { true }
    override var isHighlighted: Bool { didSet { needsDisplay = true } }

    init(_ name: String) {
        super.init(frame: .zero)
        title = name
        setAccessibilityLabel(name)
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(invoke)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracker = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        area = tracker
        addTrackingArea(tracker)
    }
    override func mouseEntered(with event: NSEvent) {
        over = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        over = false
        needsDisplay = true
    }

    func text(
        _ string: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat, width: CGFloat,
        align: NSTextAlignment = .left, tracking: CGFloat = 0, suffix: String = ""
    ) {
        let style = NSMutableParagraphStyle()
        style.alignment = align
        style.lineBreakMode = .byTruncatingMiddle
        let text = NSMutableAttributedString(
            string: string,
            attributes: [.font: font, .foregroundColor: color, .kern: tracking, .paragraphStyle: style])
        if !suffix.isEmpty {
            let range = NSRange(location: text.length - suffix.utf16.count, length: suffix.utf16.count)
            text.addAttributes(
                [.font: NSFont(name: "IowanOldStyle-Roman", size: 15) ?? font, .kern: 0], range: range)
        }
        let height = ceil(text.size().height)
        text.draw(in: NSRect(x: x, y: round(y - height / 2), width: width, height: height + 1))
    }
}

private final class LibraryAction: LibraryButton {
    enum Role { case open, create, resume }
    let role: Role
    init(_ role: Role, _ title: String) {
        self.role = role
        super.init(title)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        func symbol(_ name: String, _ center: CGFloat, _ size: CGFloat, _ color: NSColor) {
            guard let icon = systemIcon(name, size)?.withSymbolConfiguration(.init(paletteColors: [color]))
            else { return }
            icon.draw(
                in: NSRect(
                    x: round(center - icon.size.width / 2), y: round(bounds.midY - icon.size.height / 2),
                    width: icon.size.width, height: icon.size.height))
        }
        let primary = role == .open
        let base = primary ? LibraryStyle.openPurple : LibraryStyle.control
        let ink = primary ? LibraryStyle.actionText : LibraryStyle.ink
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 1), xRadius: 7, yRadius: 7)
        base.setFill()
        path.fill()
        if over || isHighlighted {
            ink.withAlphaComponent(isHighlighted ? 0.17 : 0.065).setFill()
            path.fill()
        }
        NSColor.labelColor.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 0.65
        path.stroke()
        if role == .resume {
            symbol("arrow.uturn.backward", 20, 12.5, LibraryStyle.iris)
            text(
                title, font: NSFont(name: "PingFangSC-Regular", size: 13) ?? .systemFont(ofSize: 13),
                color: ink, x: 34, y: bounds.midY, width: 58)
            return
        }
        symbol(primary ? "folder" : "plus", 22, 13, ink)
        text(
            title, font: NSFont(name: "PingFangSC-Regular", size: 13) ?? .systemFont(ofSize: 13),
            color: ink, x: 36, y: bounds.midY, width: 31)
        if !primary { symbol("chevron.down", 79, 10, ink) }
    }
}

private final class LibraryFile: LibraryButton {
    let removeButton: CloseButton
    let file: URL
    let page: Int
    private let detail: String
    private var preview: NSImage?
    private var request: Operation?
    var coverWidth: CGFloat = 154 { didSet { if oldValue != coverWidth { needsDisplay = true } } }

    init(_ url: URL, page: Int, detail: String) {
        file = url
        self.page = page
        self.detail = detail
        removeButton = CloseButton("移除打开记录　" + url.name, circle: true)
        removeButton.toolTip = "从最近打开中移除，保留原文件"
        super.init(url.ext == "cliospace" ? url.stem : url.name)
        setAccessibilityHelp(detail)
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit { request?.cancel() }

    func loadPreview() {
        guard request == nil, file.ext != "cliospace" else { return }
        request = LibraryPreview.request(file, page: page) { [weak self] image in
            self?.preview = image
            self?.needsDisplay = true
        }
    }

    private var pageRect: CGRect {
        let lift: CGFloat =
            over && !isHighlighted && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 3 : 0
        let height = round(coverWidth * 1.38)
        let gallery = coverWidth > 35
        return NSRect(
            x: gallery ? round(bounds.midX - coverWidth / 2) : 17,
            y: gallery ? 10 - lift : round(bounds.midY - height / 2), width: coverWidth, height: height)
    }

    func dissolve(in mist: PaperMist) {
        mist.dissolve(self, page: pageRect)
    }

    override func draw(_ dirtyRect: NSRect) {
        let gallery = coverWidth > 35
        let highlight = isHighlighted || over
        let page = pageRect
        let height = page.height
        if highlight && !gallery {
            LibraryStyle.selected.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 2), xRadius: 9, yRadius: 9).fill()
        }
        let outline = NSBezierPath(roundedRect: page, xRadius: 2, yRadius: 2)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.shadowBlurRadius = gallery ? 9 : 4
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.12)
        shadow.set()
        NSColor.white.setFill()
        outline.fill()
        NSGraphicsContext.restoreGraphicsState()
        if file.ext == "cliospace" {
            let color = LibraryStyle.iris
            color.withAlphaComponent(0.075).setFill()
            outline.fill()
            let edge = page.width * (gallery ? 0.38 : 0.78)
            let rect = CGRect(
                x: page.midX - edge / 2, y: page.midY - edge / 2 - (gallery ? 10 : 0), width: edge, height: edge
            )
            let mark = systemIcon("rectangle.split.2x1", edge)?.withSymbolConfiguration(
                .init(paletteColors: [color]))
            mark?.draw(
                in: rect, from: .zero, operation: .sourceOver, fraction: 0.9, respectFlipped: true, hints: nil)
            if gallery {
                text(
                    "工作空间", font: .systemFont(ofSize: 12, weight: .medium), color: color,
                    x: page.minX, y: page.midY + edge / 2 + 7, width: page.width, align: .center)
            }
        } else if let preview {
            NSGraphicsContext.saveGraphicsState()
            outline.addClip()
            NSGraphicsContext.current?.imageInterpolation = .high
            preview.draw(
                in: page, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
        } else {
            let kind = file.ext.isEmpty ? "…" : String(file.ext.uppercased().prefix(5))
            text(
                kind, font: .systemFont(ofSize: gallery ? 14 : 8, weight: .medium), color: .darkGray,
                x: page.minX, y: page.midY, width: page.width, align: .center)
        }
        (highlight && gallery ? LibraryStyle.iris : NSColor.black.withAlphaComponent(0.12)).setStroke()
        outline.lineWidth = highlight && gallery ? 1.5 : 0.5
        outline.stroke()
        let detailWidth = gallery ? bounds.width - 16 : min(218, bounds.width * 0.38)
        let suffix = file.pathExtension.isEmpty || file.ext == "cliospace" ? "" : "." + file.pathExtension
        text(
            title, font: LibraryStyle.titleFont(16), color: highlight ? LibraryStyle.iris : LibraryStyle.ink,
            x: gallery ? 8 : 68, y: gallery ? height + 38 : bounds.midY,
            width: gallery ? bounds.width - 16 : bounds.width - detailWidth - 122,
            align: gallery ? .center : .left, tracking: 0.24, suffix: suffix)
        text(
            detail, font: .systemFont(ofSize: 12), color: LibraryStyle.secondary,
            x: gallery ? 8 : bounds.width - detailWidth - 42, y: gallery ? height + 63 : bounds.midY,
            width: detailWidth, align: gallery ? .center : .right)
    }
}

final class ImageStage: NSView {
    let scale = ZoomButton()
    let scroll = NSScrollView(), imageView = NSImageView()
    init(_ image: NSImage) {
        super.init(frame: NSRect(x: 0, y: 0, width: 700, height: 610))
        scroll.backgroundColor = canvasTone
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.allowsMagnification = true
        scale.stage = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateScale), name: NSScrollView.didEndLiveMagnifyNotification,
            object: scroll)
        scroll.minMagnification = 0.1
        scroll.maxMagnification = 12
        imageView.image = image
        imageView.imageScaling = .scaleProportionallyUpOrDown
        scroll.documentView = imageView
        addSubview(scroll)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        scroll.frame = bounds
        imageView.frame = NSRect(origin: .zero, size: scroll.contentSize)
    }
    func fitWindow() {
        scroll.magnification = 1
        scale.sync()
    }
    var actualSizeFactor: CGFloat {
        guard let img = imageView.image, img.size.width > 0, img.size.height > 0,
            scroll.contentSize.width > 0, scroll.contentSize.height > 0
        else { return 1 }
        let fitRatio = min(
            scroll.contentSize.width / img.size.width, scroll.contentSize.height / img.size.height)
        guard fitRatio > 0.01 else { return 1 }
        return min(12, max(0.1, 1 / fitRatio))
    }
    @objc private func updateScale() { scale.sync() }
}
