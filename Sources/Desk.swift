import AppKit
import PDFKit
import WebKit

final class Desk: NSObject, NSWindowDelegate {
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 1100, height: 750),
        styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered,
        defer: false)
    let root = DropRoot(canvasTone), header = WorkspaceHeader(), split = PaneDeck()
    var tabs = [Document](), active: Document?
    var showingHome = false
    var readingDocument: Document? { showingHome ? nil : active }
    var tree: PaneTree?
    var folder: FolderSidebar?
    var workspace: WorkspaceBinding?
    var findWorkspace: ((URL) -> Desk?)?
    var newWorkspaceWindow: (() -> Desk?)?
    private var nextCheckpoint = Date.distantPast
    var groups: [TabGroup] { tree?.leaves ?? [] }
    var left: Document? { groups.first?.selected }
    var right: Document? { groups.dropFirst().first?.selected }
    var monitor: Any?, timer: Timer?
    private var chromeClick = false
    var frameBeforeFill: CGRect?
    var desktopFill: DesktopFill?
    var updateCommands: (() -> Void)?
    var onClosed: ((Desk) -> Void)?
    var onDetachToNewWindow: ((Document) -> Void)?
    var findOpenDocument: ((URL) -> (Desk, Document)?)?
    var allTabs: (() -> [Document])?
    var isPrimary = true
    var linkedPDF = false, syncingViews = false, arranging = false
    private var priorPair: [ObjectIdentifier] = []
    private var landing: LibraryView?
    private var comparisonEditors = [Editor]()
    let examples = Bundle.main.resourceURL!.appendingPathComponent("Examples", isDirectory: true).normalized
    private var exampleNames: [String] { ["圆柱绕流.pdf", "圆柱绕流.tex", "阅读笔记.md"] }
    func example(_ url: URL) -> Bool {
        exampleNames.contains(url.name) && (url.folder.path == examples.path || url.normalized.folder.path == examples.path)
    }
    // URL equality also compares the base URL. A relative bundle URL and a
    // URL received from Finder can point to precisely the same file.
    private func historyKey(_ url: URL) -> String {
        let canonical = url.normalized
        return example(canonical) ? "example:" + canonical.name : canonical.path
    }
    private func uniqueRecents(_ files: [URL]) -> [URL] {
        var seen = Set<String>()
        return Array(files.filter { seen.insert(historyKey($0)).inserted }.prefix(20))
    }
    var recent: [URL] {
        let defaults = UserDefaults.standard
        var paths = defaults.stringArray(forKey: "clioRecent") ?? []
        if !defaults.bool(forKey: "clioSeededExamples") {
            paths += exampleNames.map { "example:" + $0 }
        }
        return uniqueRecents(
            paths.compactMap { path -> URL? in
                if path.hasPrefix("example:") {
                    let name = String(path.dropFirst("example:".count))
                    return exampleNames.contains(name) ? examples.appendingPathComponent(name) : nil
                }
                guard path.hasPrefix("/"), !path.contains("/.build/Checks/") else { return nil }
                return URL(fileURLWithPath: path).normalized
            })
    }
    var recentDates: [String: Date] {
        UserDefaults.standard.dictionary(forKey: "clioRecentDates") as? [String: Date] ?? [:]
    }
    static let recentsChanged = Notification.Name("ClioRecentsChanged")
    struct RecentHistory {
        let files: [URL]
        let dates: [String: Date]
    }
    var visible: [Document] { groups.map(\.selected) }
    var pair: [ObjectIdentifier] { right == nil ? [] : visible.map(ObjectIdentifier.init) }

    deinit { cleanup() }
    func cleanup() {
        timer?.invalidate()
        timer = nil
        NotificationCenter.default.removeObserver(
            self, name: NSApplication.didChangeScreenParametersNotification, object: nil)
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
    func setup() {
        updateRecents(recent, notify: false)
        window.acceptsMouseMovedEvents = true
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = "Clio"
        window.backgroundColor = canvasTone
        window.isReleasedWhenClosed = false
        updateWindowLimits()
        window.titlebarSeparatorStyle = .none
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        if let vf = NSScreen.main?.visibleFrame {
            window.setContentSize(NSSize(width: min(1180, vf.width * 0.88), height: min(870, vf.height * 0.89)))
        }
        window.center()
        #if !CLIO_QA
            if isPrimary { window.setFrameAutosaveName("ClioWindow") }
        #endif
        fitWindowOnScreen()
        NotificationCenter.default.addObserver(
            self, selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        window.contentView = root
        window.delegate = self
        root.desk = self
        root.registerForDraggedTypes(DropRoot.fileTypes)
        header.desk = self
        root.addSubview(split)
        root.addSubview(header)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .keyDown, .mouseMoved, .scrollWheel, .otherMouseDown,
        ]) {
            [weak self] event in
            guard let s = self, event.window === s.window else { return event }
            if s.root.subviews.last is PinPreview { return event }
            if event.type == .leftMouseDown || event.type == .rightMouseDown {
                for doc in s.visible {
                    guard let reader = doc.reader, let card = reader.annotationEditor else { continue }
                    if card.bounds.contains(card.convert(event.locationInWindow, from: nil)) { return event }
                    reader.closeAnnotation()
                }
            }
            if let folder = s.folder {
                let p = folder.convert(event.locationInWindow, from: nil)
                if event.type == .keyDown && event.keyCode == 53 && folder.floating {
                    folder.toggleVisibility()
                    return nil
                }
                if event.type == .leftMouseDown && folder.floating && !folder.bounds.contains(p) {
                    folder.toggleVisibility()
                    return nil
                }
                if event.type != .keyDown && folder.bounds.contains(p) { return event }
            }
            if event.type == .leftMouseDown {
                if event.clickCount == 1 {
                    s.chromeClick = s.isWindowChrome(event.locationInWindow)
                } else if event.clickCount == 2, s.chromeClick, s.isWindowChrome(event.locationInWindow) {
                    s.chromeClick = false
                    s.toggleDesktopFill()
                    return nil
                }
            }
            if event.type == .scrollWheel && !s.showingHome && s.right != nil && s.linkedPDF {
                for d in s.visible
                where d !== s.active
                    && d.body.bounds.contains(d.body.convert(event.locationInWindow, from: nil))
                {
                    s.focus(d)
                }
            }
            if event.type == .scrollWheel { return s.showingHome ? event : s.wheelEvent(event) }
            if event.type == .keyDown, event.keyCode == 53, !s.showingHome, let doc = s.active, doc.cropping {
                if let r = doc.visiblePDF, r.cropMode {
                    r.beginCrop()
                } else {
                    doc.editor?.markdown?.cancel()
                }
                return nil
            }
            if event.type == .keyDown, !s.showingHome,
                event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command],
                event.charactersIgnoringModifiers == "c", let doc = s.active, doc.cropping,
                !(s.window.firstResponder === doc.editor?.web && doc.editor?.previewHasFocus == false)
            {
                doc.clipAction(.copy)
                return nil
            }
            if event.type == .otherMouseDown, !s.showingHome, let r = s.active?.visiblePDF {
                if event.buttonNumber == 3 {
                    r.goBack()
                    return nil
                }
                if event.buttonNumber == 4 {
                    r.goForward()
                    return nil
                }
            }
            if event.type == .keyDown, !s.showingHome, event.keyCode == 48, event.modifierFlags.contains(.control) {
                s.cycle(event.modifierFlags.contains(.shift) ? -1 : 1)
                return nil
            }
            if event.type == .mouseMoved, !s.showingHome {
                for doc in s.visible {
                    guard let r = doc.reader ?? doc.editor?.reader, !r.isHiddenOrHasHiddenAncestor
                    else { continue }
                    let pos = r.pdf.convert(event.locationInWindow, from: nil)
                    if r.cropMode {
                        r.pdf.trackCrop(event)
                    } else if r.editing {
                        r.moveHover(pos, flags: event.modifierFlags)
                    } else {
                        r.hover(pos)
                    }
                }
            }
            if event.type == .leftMouseDown && !s.showingHome && s.right != nil {
                if s.split.hitTest(s.root.convert(event.locationInWindow, from: nil)) is PaneDivider {
                    return event
                }
                for d in s.visible where d !== s.active {
                    if d.body.bounds.contains(d.body.convert(event.locationInWindow, from: nil)) {
                        s.focus(d)
                    } else {
                        guard let bar = s.header.bar(for: d) else { continue }
                        let pt = bar.convert(event.locationInWindow, from: nil)
                        if bar.bounds.contains(pt) {
                            let hit = bar.hitTest(bar.convert(pt, to: bar.superview))
                            let keepsFocus =
                                (hit is CloseButton)
                                || (bar.exitCompareButton.map { hit?.isDescendant(of: $0) == true } ?? false)
                                || (bar.swapButton.map { hit?.isDescendant(of: $0) == true } ?? false)
                            // Leave the control in place until it has tracked the mouse-up.
                            if !keepsFocus, s.active?.reader?.commitInlineIfNeeded() != false {
                                s.active = d
                                s.setWindowTitle()
                                s.header.syncActiveAppearance()
                                if hit === bar { s.focusContent() }
                            }
                        }
                    }
                }
            }
            if event.type == .leftMouseDown, !s.showingHome, s.handlePreviewClick(event) { return nil }
            if event.type == .keyDown, !s.showingHome,
                event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command],
                let digit = Int(event.charactersIgnoringModifiers ?? ""), digit > 0,
                digit <= s.focusedTabs.count
            {
                s.activate(s.focusedTabs[digit - 1])
                return nil
            }
            return event
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.65, repeats: true) { [weak self] _ in
            guard let s = self, NSApp.modalWindow == nil, s.window.isVisible else { return }
            if s.workspace != nil && s.nextCheckpoint < Date() {
                s.nextCheckpoint = Date().addingTimeInterval(2)
                s.checkpointWorkspace()
            }
            if !s.showingHome, s.window.occlusionState.contains(.visible) {
                for d in s.visible {
                    d.pollDisk()
                    if d.kind == "tex" { d.editor?.pollProject() }
                }
            }
        }
        layout()
    }
    // PDFKit can direct a second click straight to its internal text view.
    // Intercept just the gesture on TeX pages before native word selection.
    func handlePreviewClick(_ event: NSEvent) -> Bool {
        // Background mouse events can carry a synthesized Command flag.
        let commandClick = event.modifierFlags.contains(.command) && NSEvent.modifierFlags.contains(.command)
        guard event.clickCount == 2 || commandClick else { return false }
        for doc in visible where doc.kind == "tex" {
            if doc.visiblePDF?.handleSourceClick(event, requireText: !commandClick) == true { return true }
        }
        return false
    }
    func remember(_ file: URL) {
        if file.path.contains("/.build/Checks/")
            || (FileSafety.isBundled(file) && !example(file))
        {
            return
        }
        updateRecents([file] + recent, opened: file)
    }
    func forget(_ file: URL) {
        let key = historyKey(file)
        updateRecents(recent.filter { historyKey($0) != key })
        landing?.removeRecord(file)
    }
    func clearRecentHistory() -> RecentHistory? {
        let history = RecentHistory(files: recent, dates: recentDates)
        guard !history.files.isEmpty else { return nil }
        updateRecents([])
        return history
    }
    func restoreRecentHistory(_ history: RecentHistory) {
        // A document opened in another window since clearing keeps its newer place and date.
        updateRecents(recent + history.files, restoring: history.dates)
    }
    private func updateRecents(
        _ files: [URL], opened: URL? = nil, restoring: [String: Date] = [:], notify: Bool = true
    ) {
        let paths = uniqueRecents(files).map(historyKey)
        var dates = restoring.merging(recentDates) { _, current in current }.filter { paths.contains($0.key) }
        if let opened, !example(opened) { dates[historyKey(opened)] = Date() }
        UserDefaults.standard.set(paths, forKey: "clioRecent")
        UserDefaults.standard.set(dates, forKey: "clioRecentDates")
        UserDefaults.standard.set(true, forKey: "clioSeededExamples")
        if notify { NotificationCenter.default.post(name: Self.recentsChanged, object: self) }
    }
    @discardableResult func choose(single: Bool = false) -> Document? {
        let p = NSOpenPanel()
        p.allowsMultipleSelection = !single
        p.canChooseDirectories = !single
        if single {
            p.prompt = "对照"
            p.message = "选择另一份文档"
        }
        guard p.runModal() == .OK else { return nil }
        var last: Document?
        for url in p.urls { last = open(url) }
        return last
    }
    func nextUntitledName(_ type: String) -> String {
        var i = 1
        var name = "未命名." + type
        while tabs.contains(where: { $0.title == name }) {
            i += 1
            name = "未命名\(i)." + type
        }
        return name
    }
    func add(_ type: String = "md") {
        let name = nextUntitledName(type)
        do {
            let d = try Document(self, nil, kind: type, title: name)
            activate(d)
        } catch { pretty(error) }
    }
    @discardableResult func open(_ file: URL, in target: TabGroup? = nil, preview: Bool = false) -> Document? {
        let url = file.normalized
        if url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            openFolder(url)
            return nil
        }
        guard active?.reader?.commitInlineIfNeeded() != false else { return nil }
        if url.ext == "cliospace" { return openWorkspace(url) }
        if FileSafety.reserved.contains(where: { FileSafety.same($0, url) }) {
            alert("文件正在导出，请稍后打开")
            return nil
        }
        if let (otherDesk, existing) = findOpenDocument?(url), otherDesk !== self {
            otherDesk.window.makeKeyAndOrderFront(nil)
            otherDesk.activate(existing)
            if !preview { existing.folderPreview ? existing.keepTab() : remember(url) }
            return existing
        }
        if let doc = tabs.first(where: { $0.matches(url) }) {
            if !preview { doc.folderPreview ? doc.keepTab() : remember(url) }
            activate(doc)
            return doc
        }
        do {
            let d = try Document(self, url)
            let group = target ?? group(of: active)
            let old = preview ? group?.documents.last(where: { $0.folderPreview }) : nil
            d.folderPreview = preview
            if let note = d.savedNote {
                d.linkedNote = (allTabs?() ?? tabs).first { $0.kind == "md" && $0.matches(note) }
            }
            if d.kind == "md" {
                for open in allTabs?() ?? tabs where open.savedNote?.normalized.path == url.path {
                    open.linkedNote = d
                }
            }
            if !preview { remember(url) }
            // The new file must load successfully before its predecessor can
            // be released. Never reuse a tab containing edits or a floating figure.
            activate(d, in: group)
            if let old, active === d { releasePreview(old) }
            if d.sample && d.kind == "tex" && !preview { d.compile() }
            return d
        } catch {
            pretty(error)
            return nil
        }
    }
    func help() {
        let location = Bundle.main.resourceURL!.appendingPathComponent("Clio使用指南.md")
        if let doc = open(location) { doc.editor?.setMode(2) }
    }
    func sample(_ ext: String) {
        let name = ext == "md" ? "阅读笔记" : "圆柱绕流"
        let doc = open(examples.appendingPathComponent(name + "." + ext))
        if ext == "pdf" { later(0.12) { [weak doc] in doc?.reader?.go(1) } }
    }

    // An excerpt belongs to its source until the user explicitly chooses another note.
    func openNotes(
        _ source: Document, _ text: String, _ page: Int, force: Bool = false, existingOnly: Bool = false,
        inserting: Bool? = nil
    ) {
        guard source.reader?.commitInlineIfNeeded() != false else { return }
        var note = source.linkedNote
        if let n = note, !(allTabs?() ?? tabs).contains(where: { $0 === n }) { note = nil }
        if note == nil, !source.sample, let path = source.file?.path,
            let url = source.savedNote ?? UserDefaults.standard.url(forKey: "note:" + path),
            !source.matches(url), fm.fileExists(atPath: url.path),
            ["md", "markdown", "mdown"].contains(url.ext)
        {
            note = (allTabs?() ?? tabs).first(where: { $0.file == url.normalized })
            if note == nil, let d = try? Document(self, url.normalized) {
                note = d
            }
        }
        if note == nil && existingOnly { return }
        if note == nil {
            let base = (source.file?.stem ?? "阅读") + "笔记"
            var name = base + ".md"
            var index = 1
            while tabs.contains(where: { $0.title == name }) {
                index += 1
                name = base + "-\(index).md"
            }
            if let d = try? Document(self, nil, kind: "md", title: name) {
                note = d
            }
        }
        guard let note, note !== source, let e = note.editor else { return }
        source.linkedNote = note
        if !force && text.isEmpty && groups.count == 2 && left === source && right === note {
            endComparison(keeping: source)
            return
        }
        if let other = note.desk, other !== self {
            other.window.makeKeyAndOrderFront(nil)
            other.activate(note)
        } else {
            if let g = group(of: source), group(of: note) === g || group(of: note) == nil {
                if !divide(g, adding: note, side: .right) { activate(note) }
            } else {
                activate(note)
            }
        }
        let willInsert = inserting ?? !text.isEmpty
        if willInsert && e.mode == 2 {
            let fallback: EditorPresentation =
                WritingFeature.enabled ? .writing(returnTo: .preview) : .layout(.source)
            e.transition(to: e.lastEditablePresentation ?? fallback)
        }
        if !text.isEmpty {
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(
                of: "\n", with: "\n> ")
            let stem = source.file?.stem ?? (source.title as NSString).deletingPathExtension
            let prefix = e.text.isEmpty ? "# " + stem + "\n\n" : "\n\n"
            let fragment = source.kind == "md" ? "#L\(page+1)" : "#page=\(page+1)"
            e.append(
                prefix + "> " + clean + "\n— " + source.noteReference(page, fragment: fragment, note: note)
                    + "\n")
        }
        e.focusWritingPane()
    }
    func rememberNotes() {
        for d in allTabs?() ?? tabs where !d.sample && (d.reader != nil || d.kind == "tex" || d.kind == "md") {
            if let key = d.file?.path, let note = d.linkedNote, let dest = note.file, !note.sample {
                d.savedNote = dest
                UserDefaults.standard.set(dest, forKey: "note:" + key)
            }
        }
    }
    func showHome() {
        if tabs.isEmpty {
            showingHome = false
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard !showingHome, active?.reader?.commitInlineIfNeeded() != false else { return }
        showingHome = true
        layout()
        window.makeKeyAndOrderFront(nil)
    }
    func leaveHome() {
        if showingHome { showReading() }
    }
    // Install the updated pane tree only once, after the tab or workspace is ready.
    func showReading() {
        showingHome = false
        layout()
    }
    func toggleHome() {
        if showingHome { leaveHome() } else { showHome() }
    }
    func focus(_ d: Document) {
        if showingHome {
            active = d
            showReading()
            return
        }
        guard d !== active else { return }
        if active?.reader?.commitInlineIfNeeded() == false { return }
        active = d
        setWindowTitle()
        toolbar()
    }
    func activate(_ doc: Document, in target: TabGroup? = nil) {
        doc.pollDisk()
        guard active?.reader?.commitInlineIfNeeded() != false else { return }
        if let g = group(of: doc) {
            if g.selected === doc && !showingHome {
                focus(doc)
                header.bar(for: doc)?.revealSelection()
                focusContent()
                return
            }
            g.selected = doc
            active = doc
        } else {
            insertTab(doc, in: target ?? group(of: active))
        }
        showReading()
    }
    func focusContent() {
        guard let d = active else { return }
        if let r = d.reader {
            if let organizer = r.organizer {
                window.makeFirstResponder(organizer.grid)
                return
            }
            window.makeFirstResponder(r.editSession.editor ?? r.pdf)
            r.metrics()
        } else if let e = d.editor {
            e.focusWritingPane()
        }
    }
    @discardableResult func openIntoPane(_ file: URL, replacing target: Document) -> Document? {
        guard active?.reader?.commitInlineIfNeeded() != false else { return nil }
        focus(target)
        return open(file)
    }
    func addIntoPane(_ type: String = "md", replacing target: Document) {
        guard active?.reader?.commitInlineIfNeeded() != false else { return }
        focus(target)
        add(type)
    }
    func toggleSplit() {
        if right != nil {
            endComparison()
            return
        }
        let candidates = tabs.filter { $0 !== active }
        if candidates.count == 1 {
            splitWith(candidates[0])
        } else {
            header.showComparisonMenu()
        }
    }
    func detach(_ doc: Document) -> Bool {
        guard active?.reader?.commitInlineIfNeeded() != false,
            doc.reader?.commitInlineIfNeeded() != false,
            let i = tabs.firstIndex(where: { $0 === doc })
        else { return false }
        doc.keepTab()
        if tabs.count == 1 {
            checkpointWorkspace()
            workspace = nil
        }
        tabs.remove(at: i)
        if tabs.isEmpty { showingHome = false }
        removeTab(doc)
        layout()
        return true
    }
    func adopt(_ doc: Document) {
        guard active?.reader?.commitInlineIfNeeded() != false else { return }
        doc.attach(to: self)
        activate(doc)
    }
    func close(_ doc: Document) {
        if active !== doc && active?.reader?.commitInlineIfNeeded() == false { return }
        guard doc.closeIfNeeded() else { return }
        removeClosedDocument(doc)
        layout()
    }
    func removeClosedDocument(_ doc: Document) {
        guard let i = tabs.firstIndex(where: { $0 === doc }) else { return }
        if tabs.count == 1 {
            checkpointWorkspace()
            workspace = nil
        }
        doc.reader?.closeClippings()
        doc.editor?.reader?.closeClippings()
        doc.editor?.markdown?.close()
        doc.editor?.runner.cancel()
        doc.clearDraft()
        doc.editor?.pending?.cancel()
        tabs.remove(at: i)
        if tabs.isEmpty { showingHome = false }
        removeTab(doc)
        if active === doc { active = visible.first }
        for d in allTabs?() ?? tabs where d.linkedNote === doc { d.linkedNote = nil }
    }
    func closeActive() {
        if showingHome { leaveHome() }
        else if let active { close(active) }
        else { window.performClose(nil) }
    }
    func allowClose() -> Bool {
        for d in tabs { if !d.closeIfNeeded() { return false } }
        let saved = checkpointWorkspace()
        #if !CLIO_QA
            if !saved { return false }
        #endif
        return true
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if !allowClose() { return false }
        for tab in tabs {
            (tab.reader ?? tab.editor?.reader)?.closeClippings()
            tab.editor?.markdown?.close()
            tab.clearDraft()
        }
        tabs = []
        workspace = nil
        active = nil
        showingHome = false
        tree = nil
        layout()
        return true
    }
    func windowWillClose(_ notification: Notification) {
        for tab in tabs {
            (tab.reader ?? tab.editor?.reader)?.closeClippings()
            tab.editor?.markdown?.close()
            tab.editor?.runner.cancel()
        }
        cleanup()
        onClosed?(self)
    }
    func windowDidBecomeKey(_ notification: Notification) {
        if NSApp.modalWindow == nil { visible.forEach { $0.pollDisk() } }
        alignWindowButtons()
        updateCommands?()
    }
    func windowDidUpdate(_ notification: Notification) {
        // AppKit can lay out the title bar again when a document is moved
        // between windows or the represented file changes.
        alignWindowButtons()
    }
    private func updateWindowLimits() {
        let area = window.screen?.visibleFrame ?? WindowLayout.visible
        let base = showingHome ? .zero : (tree?.minimum ?? .zero)
        let size = NSSize(
            width: min(max(720, base.width), area.width), height: min(max(470, base.height), area.height))
        if window.minSize != size { window.minSize = size }
        if !window.styleMask.contains(.fullScreen),
            window.frame.width < size.width || window.frame.height < size.height
        {
            var frame = window.frame
            frame.size.width = max(frame.width, size.width)
            frame.size.height = max(frame.height, size.height)
            frame.origin.y = window.frame.maxY - frame.height
            window.setFrame(WindowLayout.fitted(frame, in: area), display: window.isVisible)
        }
    }
    var allPanels: [ClippingPanel] {
        tabs.flatMap { tab in
            (tab.reader?.panels ?? []) + (tab.editor?.reader?.panels ?? []) + (tab.editor?.markdown?.panels ?? [])
        }
    }
    @objc private func screenParametersChanged() { fitWindowOnScreen() }
    func fitWindowOnScreen() {
        guard !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
        updateWindowLimits()
        let area = window.screen?.visibleFrame ?? WindowLayout.visible
        let target = WindowLayout.fitted(window.frame, in: area)
        if target != window.frame { window.setFrame(target, display: window.isVisible) }
        for panel in allPanels {
            let bounds = panel.screen?.visibleFrame ?? area
            panel.setFrame(WindowLayout.fitted(panel.frame, in: bounds), display: true)
        }
    }
    func windowDidChangeScreen(_ notification: Notification) {
        guard !window.inLiveResize else { return }
        fitWindowOnScreen()
    }
    func windowDidResize(_ notification: Notification) { placeViews() }
    func windowDidEnterFullScreen(_ notification: Notification) {
        placeViews()
        toolbar()
    }
    func windowDidExitFullScreen(_ notification: Notification) {
        fitWindowOnScreen()
        placeViews()
        toolbar()
    }
    func alignWindowButtons() {
        guard !window.styleMask.contains(.fullScreen), root.window === window else { return }
        let center = root.bounds.maxY - (WorkspaceHeader.height - 1) / 2
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            guard let button = window.standardWindowButton(kind), let host = button.superview else { continue }
            let y = host.convert(CGPoint(x: 0, y: center), from: root).y
            guard abs(y - button.frame.midY) > 0.25 else { continue }
            button.setFrameOrigin(CGPoint(x: button.frame.minX, y: y - button.frame.height / 2))
        }
    }
    func setWindowTitle() {
        let currentDoc = readingDocument
        folder?.select(currentDoc?.file)
        let name = currentDoc?.title ?? "Clio"
        let title =
            currentDoc == nil
            ? "Clio"
            : (workspace.map { name + " · " + $0.file.stem + ($0.paused ? "（自动保存已暂停）" : "") } ?? name)
        let edited = currentDoc?.dirty ?? false
        if window.title != title { window.title = title }
        if window.isDocumentEdited != edited { window.isDocumentEdited = edited }
        if window.representedURL != currentDoc?.file { window.representedURL = currentDoc?.file }
        alignWindowButtons()
        updateCommands?()
    }
    func tabTitles() { toolbar() }
    func toolbar() {
        guard !arranging else { return }
        updateCommands?()
        header.refresh()
    }
    func placeViews() {
        let showDocs = active != nil && !showingHome
        let h: CGFloat = showDocs ? WorkspaceHeader.height : 0
        let bounds = root.bounds
        let rect = CGRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - h))
        if split.frame != rect { split.frame = rect }
        header.isHidden = !showDocs
        folder?.place(in: bounds)
        let reading = bounds.divided(atDistance: folder?.dockWidth ?? 0, from: .minXEdge).remainder
        if showDocs { tree?.place(reading, desk: self) }
        landing?.frame = reading
        let lowest = groups.map { $0.frame.maxY - h }.min() ?? rect.maxY
        header.frame = CGRect(x: 0, y: lowest, width: bounds.width, height: max(0, bounds.height - lowest))
        header.needsLayout = true
        alignWindowButtons()
    }
    func layout() {
        arranging = true
        let showDocs = !showingHome && !visible.isEmpty
        if !showingHome {
            if !canLink || Set(priorPair) != Set(pair) { linkedPDF = false }
            let next = right == nil ? [] : visible.compactMap { $0.editor }
            for e in comparisonEditors where !next.contains(where: { $0 === e }) { e.setComparison(false) }
            for e in next where !comparisonEditors.contains(where: { $0 === e }) { e.setComparison(true) }
            comparisonEditors = next
            priorPair = pair
        }
        setWindowTitle()
        updateWindowLimits()
        let shownIDs = showDocs ? Set(visible.map(ObjectIdentifier.init)) : Set<ObjectIdentifier>()
        for d in tabs {
            d.reader?.endHover()
            d.editor?.reader?.endHover()
            if !shownIDs.contains(ObjectIdentifier(d)) {
                for r in [d.reader, d.editor?.reader].compactMap({ $0 }) {
                    if r.pagePopup.isShown { r.pagePopup.close() }
                    r.closeAnnotation()
                }
            }
        }
        var views = showDocs ? visible.map { $0.body } : []
        if views.isEmpty {
            let empty = LibraryView(self)
            landing = empty
            views = [empty]
        } else {
            landing = nil
        }
        let attached = showDocs ? visible.compactMap { $0.body.superview !== split ? $0.visiblePDF : nil } : []
        if !split.arrangedSubviews.elementsEqual(views, by: { $0 === $1 }) {
            window.makeFirstResponder(nil)
        }
        split.install(views, handles: showDocs ? (tree?.dividers ?? []) : [])
        placeViews()
        header.refresh()
        root.layoutSubtreeIfNeeded()
        // A reattached PDFView can still have an empty tile layout until
        // the next run loop. Size it once, after its pane has its final frame.
        for reader in attached where reader.current != nil {
            reader.trail.silent { reader.pdf.layoutDocumentView() }
        }
        arranging = false
        updateCommands?()
        if showDocs { focusContent() }
    }
    var canFind: Bool { readingDocument != nil && readingDocument?.kind != "image" }
    func find() {
        guard canFind else { return }
        if readingDocument?.reader?.organizer != nil { readingDocument?.reader?.closeOrganizer() }
        if let r = readingDocument?.reader { r.find() } else { readingDocument?.editor?.findInPlace() }
    }
    func nextHit(_ direction: Int) {
        if let r = readingDocument?.reader {
            r.nextHit(direction)
        } else {
            readingDocument?.editor?.nextMatch(direction)
        }
    }
    func zoom(_ delta: Int) {
        guard let d = readingDocument else { return }
        if d.kind == "tex", let e = d.editor {
            if !e.previewHasFocus || d.visiblePDF == nil {
                if delta == 0 { e.setSourceZoom(1) } else { e.stepSourceZoom(delta) }
            } else if delta == 0 {
                d.visiblePDF?.zoom(1, absolute: true)
            } else {
                d.visiblePDF?.scale.step(delta)
            }
            return
        }
        if delta == 0, let r = d.visiblePDF {
            r.zoom(1, absolute: true)
        } else {
            d.zoomButton?.step(delta)
        }
    }
    func exportPDF() {
        guard let d = readingDocument, let e = d.editor else {
            readingDocument?.exportCopy()
            return
        }
        if d.kind == "tex" {
            guard e.exportReady, let result = e.product else {
                if e.busy {
                    alert("正在编译", "预览更新后即可导出。")
                    return
                }
                if confirm("需要重新编译", "当前源码还没有对应的PDF。请先获得最新的预览。", buttons: ["编译", "取消"]) == 0 { d.compile() }
                return
            }
            let token = e.buildToken
            if let dest = chooseSave(result.root.stem + ".pdf", folder: d.sample ? nil : d.file?.folder, pdfOnly: true) {
                guard e.exportReady, token == e.buildToken else {
                    alert("文稿已更新，请检查预览后重新导出")
                    return
                }
                guard dest.ext == "pdf", !FileSafety.isBundled(dest.normalized)
                else {
                    alert("请选择有效的PDF文件名")
                    return
                }
                do {
                    let output = try ExportDestination(dest, in: self)
                    let data = result.data
                    output.start(in: self) { stage in try data.write(to: stage, options: .withoutOverwriting) }
                } catch { pretty(error) }
            }
        } else if d.kind == "md" {
            let info = NSPrintInfo.shared.copy() as! NSPrintInfo
            info.topMargin = 38
            info.bottomMargin = 38
            info.leftMargin = 42
            info.rightMargin = 42
            info.horizontalPagination = .fit
            e.preparePrint { [weak self, weak e] missing in
                guard let self, let e, self.active?.editor === e else { return }
                guard let missing else {
                    alert("预览正在更新，请稍后导出")
                    return
                }
                if missing > 0, confirm("有\(missing)张图片未载入", "请核对图片路径。", buttons: ["返回查看", "继续导出"]) != 1 {
                    return
                }
                let baseName = d.file?.stem ?? (d.title as NSString).deletingPathExtension
                let jobTitle = baseName.isEmpty ? "未命名" : baseName
                let op = e.web.printOperation(with: info)
                op.jobTitle = jobTitle
                op.runModal(
                    for: self.window, delegate: nil, didRun: nil, contextInfo: nil)
            }
        }
    }
}
