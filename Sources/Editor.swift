import AppKit
import PDFKit
import WebKit

final class TeXStage: NSView {
    var onLayout: (() -> Void)?
    override func layout() {
        super.layout()
        onLayout?()
    }
}

final class Editor: NSView, NSSplitViewDelegate {
    let bridge = EditorBridge()
    let web: WKWebView
    let scale = ZoomButton()
    private(set) var sourceZoom: CGFloat = 1
    private(set) var previewZoom: CGFloat = 1
    let html = Bundle.main.resourceURL!.appendingPathComponent("Web/editor.html")
    let split = SourceSplit(), right = Surface(canvasTone)
    let note = label("预览尚未生成", 14, .medium, .secondaryLabelColor)
    let banner = Surface(headerTone), message = label("", 12, .regular, .secondaryLabelColor)
    private let errorJump = Tool("arrow.turn.down.right", "定位", "跳到错误位置") {}
    private let empty = NSStackView()
    let kind: String
    var file: URL? {
        didSet {
            if oldValue != file {
                if kind == "md" {
                    js("updateAssets()")
                    js("setTitle(" + json(file?.stem ?? "") + ")")
                }
                if kind == "tex" {
                    trustedMain = nil
                    savePermission = nil
                    refreshTeXIndex()
                    if product == nil {
                        scrollIndex = nil
                        nextViewport = nil
                        if let r = reader {
                            r.closeClippings()
                            r.pins.restore(
                                SavedPinBoard(
                                    collapsed: false, items: [], width: nil, height: nil,
                                    anchorH: nil, anchorV: nil, xOffset: nil, yOffset: nil),
                                in: r)
                            r.pdf.document = nil
                            r.pageKeys.removeAll()
                            r.isHidden = true
                        }
                        empty.isHidden = false
                        note.stringValue = "预览尚未生成"
                        banner.isHidden = true
                        issue = ""
                        queueAgain = false
                        cancelSync()
                    }
                }
            }
        }
    }
    private var sessionID = 0, textRevision = 0
    private(set) var contentVersion: UInt = 0
    var text: String { didSet { contentVersion &+= 1 } }
    var compiler: Compiler {
        didSet { if oldValue != compiler { lastStatus = "" } }
    }
    var root: URL? {
        didSet {
            if oldValue != root, kind == "tex" {
                lastStatus = ""
                refreshTeXIndex()
            }
        }
    }
    var ready = false, linked = true, busy = false
    private(set) var presentation: EditorPresentation
    var mode: Int { presentation.layout.rawValue }
    var isWriting: Bool { kind == "md" && presentation.isWriting }
    var lastEditablePresentation: EditorPresentation?
    var live = false {
        didSet {
            if !live {
                pending?.cancel()
                pending = nil
                queueAgain = false
            }
        }
    }
    var product: TeXProduct?, reader: Reader?
    var markdown: MarkdownReading?
    var position = EditorPosition()
    var resumePosition = false
    var pendingPDF: ReaderMemory?
    var pendingExcerpt: (Int, Clipping?)?
    var pendingLine: Int?
    private(set) var projectTreeVisible = false
    var projectTree: TeXProjectTree?
    var onChange: ((String) -> Void)?, onLink: ((String) -> Void)?
    var refresh: (() -> Void)?, onSource: ((URL, Int, URL) -> Void)?, onCompile: (() -> Void)?
    var onOpenProjectFile: ((URL, URL) -> Void)?
    var projectBuffers: (() -> [URL: String])?
    var pending: DispatchWorkItem?, syncWork: DispatchWorkItem?, requestedLine: Int?
    var queueAgain = false, issue = "", buildToken = 0
    var runner = TeXProcess()
    var pdfSave: TeXPDFSave?
    private var savePermission: (root: URL, allowed: Bool)?

    let texStage = TeXStage()
    private var texTreeFloats = false
    var preferredTreeWidth: CGFloat?
    let mdStage = TeXStage()
    private(set) var outlineVisible = false
    private(set) var outlineFloats = false
    var preferredOutlineWidth: CGFloat?
    var markdownOutline: MarkdownOutline?
    private(set) var cachedOutline = [OutlineItem]()
    private var indexTask: DispatchWorkItem?
    private var indexTicket = 0
    private lazy var completionIndex = TeXCompletions()
    private var lastTreeRoot: (folder: URL, main: URL)?
    var presentationBeforeComparison: EditorPresentation?
    var modeBeforeComparison: Int? { presentationBeforeComparison?.layout.rawValue }
    var panePresentation: EditorPresentation?
    var paneMode: Int? {
        get { panePresentation?.layout.rawValue }
        set { panePresentation = newValue.flatMap(EditorLayout.init).map(EditorPresentation.layout) }
    }
    var splitFraction: CGFloat = 0.5
    private var pendingDividerRestore = false
    private var pendingAdoptSession: Int?
    private var pendingAdoptMessages = [[String: Any]]()
    var preferredPreview = false, focusPending = false, focusQueued = false
    private var lastStatus = ""
    private var checkingInputs = false
    private var trustedMain: URL?
    private var syncID: UInt = 0
    private var waiting: SyncIntent?
    private(set) var composing = false
    private enum SyncIntent {
        case source(Int, Int, Double)
        case page(Int, CGPoint)
    }
    private var scrollIndex: TeXScrollIndex?
    private var scrollGeneration = 0, scrollRevision = 0
    private var lastRatio: CGFloat = 0, lastPDFOffset: CGFloat?
    private var applyingSourceScroll = false, pushingViewport = false
    private var nextViewport: String?

    init(_ url: URL?, _ content: String, kind: String) {
        file = url
        text = content
        self.kind = kind
        compiler = Compiler.guess(content)
        if kind == "tex" {
            presentation = .layout(.split)
        } else if kind == "md" {
            presentation = WritingFeature.enabled ? .writing(returnTo: .source) : .layout(.split)
            lastEditablePresentation = presentation
        } else {
            presentation = .layout(.source)
        }
        let c = WKWebViewConfiguration()
        c.websiteDataStore = .nonPersistent()
        #if CLIO_QA
            // The integration checks run behind the user's foreground app.
            c.preferences.inactiveSchedulingPolicy = .none
        #endif
        // Report positions in the bundled script without leaking document text,
        // local file paths, or rejected promise values to the system log.
        let trap = """
            const reportClioError = (kind, line, column) =>
              window.webkit.messageHandlers.clio.postMessage({type:'error',kind,line,column});
            addEventListener('error', e=>reportClioError('script',e.lineno||0,e.colno||0));
            addEventListener('unhandledrejection', e=>{
              const reason=e.reason;
              reportClioError('promise',Number(reason?.line)||0,Number(reason?.column)||0)
            });
            """
        c.userContentController.addUserScript(
            WKUserScript(source: trap, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        c.userContentController.add(bridge, name: "clio")
        c.setURLSchemeHandler(bridge, forURLScheme: "clio-asset")
        web = DocumentWebView(frame: .zero, configuration: c)
        super.init(frame: NSRect(x: 0, y: 0, width: 900, height: 620))
        bridge.owner = self
        (web as? DocumentWebView)?.editor = self
        scale.editor = self
        web.navigationDelegate = bridge
        web.underPageBackgroundColor = sourceTone
        web.allowsMagnification = false
        if kind == "tex" {
            installTeXLayout()
        } else if kind == "md" {
            mdStage.autoresizesSubviews = false
            mdStage.onLayout = { [weak self] in self?.placeMDStage() }
            mdStage.addSubview(web)
            fill(mdStage)
            markdown = MarkdownReading(self)
            placeMDStage()
        } else {
            fill(web)
        }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }
    deinit {
        indexTask?.cancel()
        markdown?.close()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let board = markdown?.pins, !board.isHidden, !board.collapsed,
            board.rim.zone(at: board.rim.convert(point, from: superview)) != nil
        {
            return board.rim
        }
        return super.hitTest(point)
    }
    override func layout() {
        super.layout()
        placeMDStage()
        markdown?.place()
    }

    private func installTeXLayout() {
        let r = Reader(preview: true)
        r.editor = self
        r.refresh = { [weak self] in self?.refresh?() }
        reader = r
        split.isVertical = true
        split.dividerStyle = .thin
        web.frame = NSRect(x: 0, y: 0, width: 449, height: 600)
        right.frame = NSRect(x: 450, y: 0, width: 450, height: 600)
        split.addArrangedSubview(web)
        split.addArrangedSubview(right)
        split.delegate = self
        split.centered = { [weak self] in
            self?.splitFraction = 0.5
            self?.restoreDivider()
        }
        right.fill(r)
        r.isHidden = true

        let symbol = NSImageView()
        symbol.image = systemIcon("doc.richtext", 32)
        symbol.contentTintColor = .tertiaryLabelColor
        let compile = Tool("play.fill", "编译预览  ⌘B", "编译并预览文档") { [weak self] in
            guard let self, !self.busy else { return }
            self.onCompile?()
        }
        compile.tint = teal
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 11
        for item in [symbol as NSView, note, compile] { empty.addArrangedSubview(item) }
        right.addSubview(empty)
        empty.translatesAutoresizingMaskIntoConstraints = false
        empty.centerXAnchor.constraint(equalTo: right.centerXAnchor).isActive = true
        empty.centerYAnchor.constraint(equalTo: right.centerYAnchor, constant: -15).isActive = true

        let detail = Tool("exclamationmark.triangle", "编译错误", "查看详情并定位") { [weak self] in self?.showIssue() }
        detail.tint = .systemOrange
        errorJump.handler = { [weak self] in self?.goToIssue() }
        errorJump.isHidden = true
        let info = row([
            detail, message, spacer(), errorJump,
            Tool("xmark", "", "收起") { [weak self] in self?.banner.isHidden = true },
        ])
        info.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        banner.fill(info)
        banner.high(34)
        banner.isHidden = true
        let host = texStage
        host.autoresizesSubviews = false
        host.onLayout = { [weak self] in self?.placeTeXStage() }
        host.addSubview(split)
        fill(column([host, banner]))
        host.widthAnchor.constraint(equalTo: widthAnchor).isActive = true

        r.userFocused = { [weak self] in
            if self?.texTreeFloats == true { self?.setProjectTree(false) }
            self?.activatePane(true)
        }
        r.reverse = { [weak self] n, pt in self?.enqueue(.page(n, pt)) }
        r.viewportChanged = { [weak self] in self?.viewportChanged() }
        placeTeXStage()
        DispatchQueue.main.async { [weak self] in self?.restoreDivider() }
    }
    private func placeTeXStage() {
        let bounds = texStage.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let shown = projectTreeVisible
        let defaultWidth = min(260, max(206, (bounds.width * 0.22).rounded()))
        let sideWidth = min(
            bounds.width,
            preferredTreeWidth.map { min(min(400, max(206, (bounds.width * 0.45).rounded())), max(176, $0)) }
                ?? defaultWidth)
        texTreeFloats = shown && bounds.width < 684
        let left = shown && !texTreeFloats ? sideWidth : 0
        if let tree = projectTree {
            tree.isHidden = !shown
            if shown {
                tree.frame = CGRect(x: 0, y: 0, width: sideWidth, height: bounds.height)
                tree.wantsLayer = true
                tree.layer?.masksToBounds = false
                tree.layer?.shadowColor = NSColor.black.cgColor
                tree.layer?.shadowRadius = 12
                tree.layer?.shadowOpacity = texTreeFloats ? 0.18 : 0
                tree.layer?.shadowOffset = CGSize(width: 0, height: -3)
                tree.window?.invalidateCursorRects(for: tree.resizeHandle)
            }
        }
        let target = CGRect(x: left, y: 0, width: max(1, bounds.width - left), height: bounds.height)
        if split.frame != target { split.frame = target }
        if pendingDividerRestore && mode == 1 && split.bounds.width > 0 {
            pendingDividerRestore = false
            restoreDivider()
        }
    }
    func placeMDStage() {
        guard kind == "md" else { return }
        let bounds = mdStage.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        let shown = outlineVisible
        let defaultWidth = min(252, max(202, (bounds.width * 0.22).rounded()))
        let sideWidth = min(
            bounds.width,
            preferredOutlineWidth.map { min(min(400, max(202, (bounds.width * 0.45).rounded())), max(176, $0)) }
                ?? defaultWidth)
        outlineFloats = shown && bounds.width < 684
        let left = shown && !outlineFloats ? sideWidth : 0
        if let outline = markdownOutline {
            outline.isHidden = !shown
            if shown {
                outline.frame = CGRect(x: 0, y: 0, width: sideWidth, height: bounds.height)
                outline.wantsLayer = true
                outline.layer?.masksToBounds = false
                outline.layer?.shadowColor = NSColor.black.cgColor
                outline.layer?.shadowRadius = 12
                outline.layer?.shadowOpacity = outlineFloats ? 0.18 : 0
                outline.layer?.shadowOffset = CGSize(width: 0, height: -3)
                outline.window?.invalidateCursorRects(for: outline.resizeHandle)
            }
        }
        let target = CGRect(x: left, y: 0, width: max(1, bounds.width - left), height: bounds.height)
        if web.frame != target { web.frame = target }
        markdown?.place()
    }
    func resizeOutline(to newWidth: CGFloat) {
        guard kind == "md", mdStage.bounds.width > 0 else { return }
        let maxW = min(400, max(202, (mdStage.bounds.width * 0.45).rounded()))
        preferredOutlineWidth = min(maxW, max(176, newWidth.rounded()))
        placeMDStage()
    }
    func toggleOutline() {
        guard kind == "md" else { return }
        setOutline(!outlineVisible)
    }
    func setOutline(_ shown: Bool) {
        guard kind == "md", outlineVisible != shown else { return }
        outlineVisible = shown
        if shown {
            if markdownOutline == nil {
                let outline = MarkdownOutline()
                outline.onSelect = { [weak self] item in
                    guard let self else { return }
                    self.js("jumpToHeading(\(item.from),\(item.line))")
                    if self.outlineFloats { self.setOutline(false) }
                }
                outline.onClose = { [weak self] in self?.setOutline(false) }
                outline.onResize = { [weak self] width in self?.resizeOutline(to: width) }
                markdownOutline = outline
                mdStage.addSubview(outline)
            }
            markdownOutline?.update(items: cachedOutline)
        } else {
            markdownOutline?.isHidden = true
        }
        placeMDStage()
        refresh?()
    }
    func insertTable(cols: Int, rows: Int) {
        guard kind == "md", mode != 2 else { return }
        js("insertTable(\(cols),\(rows))")
    }
    func showTableDialog() {
        guard kind == "md", mode != 2 else { return }
        let alert = NSAlert()
        alert.messageText = "插入表格"
        alert.informativeText = "指定列数和数据行数（另含表头行）。"
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.spacing = 12
        let colsField = NSTextField(string: "3")
        colsField.frame = NSRect(x: 0, y: 0, width: 52, height: 22)
        colsField.widthAnchor.constraint(equalToConstant: 52).isActive = true
        let rowsField = NSTextField(string: "2")
        rowsField.frame = NSRect(x: 0, y: 0, width: 52, height: 22)
        rowsField.widthAnchor.constraint(equalToConstant: 52).isActive = true
        stack.addArrangedSubview(label("列数", 12, .regular, primaryInk))
        stack.addArrangedSubview(colsField)
        stack.addArrangedSubview(label("行数", 12, .regular, primaryInk))
        stack.addArrangedSubview(rowsField)
        stack.frame = NSRect(x: 0, y: 0, width: 210, height: 28)
        alert.accessoryView = stack
        alert.addButton(withTitle: "插入")
        alert.addButton(withTitle: "取消")
        if alert.runModal() == .alertFirstButtonReturn {
            let cols = max(1, min(20, Int(colsField.stringValue) ?? 3))
            let rows = max(1, min(50, Int(rowsField.stringValue) ?? 2))
            insertTable(cols: cols, rows: rows)
        }
    }
    func revealSourceFromWriting(offset: Int) {
        guard kind == "md" else { return }
        if presentationBeforeComparison != nil { panePresentation = .layout(.source) }
        transition(to: .layout(.source))
        js("revealSource(\(offset))")
        focusWritingPane()
    }
    func insertSnippetAt(offset: Int?, replaceTo: Int?, markdown: String) {
        guard kind == "md", ready else { return }
        let startArg = offset.map(String.init) ?? "null"
        let endArg = replaceTo.map(String.init) ?? "null"
        js("insertSnippetAt(\(startArg),\(endArg),\(json(markdown)))")
    }
    func replaceRangeText(from: Int, to: Int, text: String) {
        guard kind == "md", ready else { return }
        js("replaceRangeText(\(from),\(to),\(json(text)))")
    }
    func beginCropPreview() {
        guard kind == "md", isWriting else { return }
        transition(to: .layout(.preview), clearingCropRestore: false)
    }
    func endCropPreview(restoring saved: EditorPresentation) {
        guard kind == "md" else { return }
        transition(to: saved, clearingCropRestore: false)
    }
    func resizeProjectTree(to newWidth: CGFloat) {
        guard texStage.bounds.width > 0 else { return }
        let maxW = min(400, max(206, (texStage.bounds.width * 0.45).rounded()))
        preferredTreeWidth = min(maxW, max(176, newWidth.rounded()))
        placeTeXStage()
        split.adjustSubviews()
        restoreDivider()
    }
    func toggleProjectTree() {
        guard kind == "tex" else { return }
        setProjectTree(!projectTreeVisible)
    }
    func setProjectTree(_ shown: Bool) {
        guard kind == "tex", projectTreeVisible != shown else { return }
        projectTreeVisible = shown
        if shown {
            if projectTree == nil {
                let tree = TeXProjectTree()
                tree.onSelect = { [weak self] url in
                    guard let self, let file = self.file else { return }
                    let main = (self.root ?? TeXProcess.root(file, self.text)).normalized
                    self.onOpenProjectFile?(url, main)
                    if self.texTreeFloats { self.setProjectTree(false) }
                }
                tree.onClose = { [weak self] in self?.setProjectTree(false) }
                tree.onResize = { [weak self] width in self?.resizeProjectTree(to: width) }
                projectTree = tree
                texStage.addSubview(tree)
            }
            refreshTeXTree()
        } else {
            projectTree?.isHidden = true
        }
        placeTeXStage()
        split.adjustSubviews()
        restoreDivider()
        refresh?()
    }
    private func refreshTeXTree() {
        guard projectTreeVisible, let tree = projectTree, let file else { return }
        let main = (root ?? TeXProcess.root(file, text)).normalized
        lastTreeRoot = (main.folder, main)
        tree.reload(rootFolder: main.folder, mainFile: main, activeFile: file)
    }
    private func scheduleIndexRefresh() {
        guard kind == "tex" else { return }
        indexTask?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.indexTask = nil
            self?.refreshTeXIndex()
        }
        indexTask = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: work)
    }
    func refreshTeXIndex() {
        guard kind == "tex", let file else { return }
        indexTask?.cancel()
        indexTask = nil
        let main = (root ?? TeXProcess.root(file, text)).normalized
        if lastTreeRoot?.folder != main.folder || lastTreeRoot?.main != main { refreshTeXTree() }
        var buffers = projectBuffers?() ?? [:]
        buffers[file.normalized] = text
        indexTicket += 1
        let ticket = indexTicket
        completionIndex.refresh(root: main.folder, buffers: buffers) { [weak self] payload in
            guard let self, self.indexTicket == ticket, self.ready else { return }
            self.js("texIndex(" + payload + ")")
        }
    }
    func restoreDivider() {
        guard mode == 1 else { return }
        guard split.bounds.width > 0 else {
            pendingDividerRestore = true
            return
        }
        pendingDividerRestore = false
        split.setPosition((split.bounds.width - split.dividerThickness) * splitFraction, ofDividerAt: 0)
    }
    func splitView(
        _ splitView: NSSplitView, effectiveRect proposed: NSRect, forDrawnRect drawn: NSRect,
        ofDividerAt dividerIndex: Int
    ) -> NSRect { PaneDivider.hitArea(drawn, across: true) }
    private var minPaneWidth: CGFloat { min(310, max(0, (split.bounds.width - split.dividerThickness) * 0.45)) }
    func splitView(
        _ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        max(minPaneWidth, proposedMinimumPosition)
    }
    func splitView(
        _ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
        ofSubviewAt dividerIndex: Int
    ) -> CGFloat {
        min(split.bounds.width - split.dividerThickness - minPaneWidth, proposedMaximumPosition)
    }
    func reload() {
        if ready {
            resumePosition = true
            markdown?.cancel()
        }
        composing = false
        ready = false
        web.loadFileURL(html, allowingReadAccessTo: html.folder)
    }
    func js(_ script: String) {
        if ready {
            // WebKit can invalidate an outstanding reply when the last owner
            // of a rapidly replaced preview vanishes. Retain just its web view
            // until the callback, never the tab, editor or document.
            web.evaluateJavaScript("window.clio." + script) { [web] _, err in
                withExtendedLifetime(web) {
                    if let err = err as NSError? {
                        let line = err.userInfo["WKJavaScriptExceptionLineNumber"] as? Int ?? 0
                        let column = err.userInfo["WKJavaScriptExceptionColumnNumber"] as? Int ?? 0
                        NSLog("Clio WebKit call failed (%ld) at %ld:%ld", err.code, line, column)
                    }
                }
            }
        }
    }
    static let zoomStops: [CGFloat] = [0.5, 0.67, 0.75, 0.85, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]
    var usesReadingZoom: Bool { kind == "md" && (isWriting || previewHasFocus) }
    var activeZoom: CGFloat { usesReadingZoom ? previewZoom : sourceZoom }

    func setActiveZoom(_ value: CGFloat) {
        if usesReadingZoom { setPreviewZoom(value) } else { setSourceZoom(value) }
    }
    func setSourceZoom(_ value: CGFloat) {
        let clamped = min(3, max(0.5, (value * 1000).rounded() / 1000))
        sourceZoom = clamped
        if ready { js("setZoom('source',\(clamped))") }
        scale.sync()
        reader?.scale.sync()
    }
    func setPreviewZoom(_ value: CGFloat) {
        let clamped = min(3, max(0.5, (value * 1000).rounded() / 1000))
        previewZoom = clamped
        if ready && kind == "md" { js("setZoom('preview',\(clamped))") }
        scale.sync()
        reader?.scale.sync()
    }
    func stepSourceZoom(_ direction: Int) {
        if direction == 0 {
            setSourceZoom(1)
            return
        }
        let tol = max(0.005, sourceZoom * 0.01)
        let next =
            direction > 0
            ? Self.zoomStops.first(where: { $0 > sourceZoom + tol })
            : Self.zoomStops.last(where: { $0 < sourceZoom - tol })
        setSourceZoom(next ?? (direction > 0 ? 3.0 : 0.5))
    }
    func stepPreviewZoom(_ direction: Int) {
        if direction == 0 {
            setPreviewZoom(1)
            return
        }
        let tol = max(0.005, previewZoom * 0.01)
        let next =
            direction > 0
            ? Self.zoomStops.first(where: { $0 > previewZoom + tol })
            : Self.zoomStops.last(where: { $0 < previewZoom - tol })
        setPreviewZoom(next ?? (direction > 0 ? 3.0 : 0.5))
    }

    private var scrollEnabled: Bool { linked && (kind != "tex" || mode == 1) }
    func createEditor() {
        sessionID &+= 1
        textRevision = 0
        composing = false
        let stem = file?.stem ?? ""
        js(
            "create(" + json(text) + "," + json(kind) + ",\(kind=="md" ? mode:0),\(sessionID),"
                + json(file?.ext ?? "") + ",\(isWriting))")
        if !stem.isEmpty { js("setTitle(" + json(stem) + ")") }
        js("setZoom('source',\(sourceZoom))")
        if kind == "md" { js("setZoom('preview',\(previewZoom))") }
        js("link(\(scrollEnabled))")
        installScrollIndex(align: false)
    }
    func flushInput(includeImages: Bool, _ completion: @escaping (Bool, [NSRange]) -> Void) {
        guard ready else {
            completion(false, [])
            return
        }
        let id = sessionID
        web.callAsyncJavaScript(
            "return await clio.flushWhenReady(token,images)", arguments: ["token": id, "images": includeImages],
            in: nil, in: .page
        ) { [weak self] result in
            guard let self, self.sessionID == id, case .success(let value) = result,
                let info = value as? [String: Any],
                info["session"] as? Int == id, let rev = info["revision"] as? Int,
                rev >= self.textRevision, let composing = info["composing"] as? Bool,
                let images = info["images"] as? [[Int]]
            else {
                completion(false, [])
                return
            }
            if rev > self.textRevision {
                self.applyChange(info)
            } else {
                self.composing = composing
            }
            let paths = images.compactMap { pair -> NSRange? in
                guard pair.count == 2 else { return nil }
                return NSRange(location: pair[0], length: pair[1])
            }
            completion(self.textRevision == rev && !self.composing, paths)
        }
    }
    func checkPreviewRevision(_ completion: @escaping (Bool) -> Void) {
        let id = sessionID
        let revision = textRevision
        web.evaluateJavaScript("window.clio.matchesRevision(\(id),\(revision))") { [weak self] value, _ in
            completion(
                value as? Bool == true && self?.sessionID == id && self?.textRevision == revision
                    && self?.composing == false)
        }
    }
    private func applyChange(_ info: [String: Any]) {
        if let id = info["session"] as? Int, id != sessionID { return }
        let revision = info["revision"] as? Int ?? textRevision + 1
        guard revision > textRevision else { return }
        let new: String
        if let value = info["text"] as? String {
            new = value
        } else if let edits = info["edits"] as? [[Any]], let size = info["size"] as? Int,
            revision == textRevision + 1,
            let changed = SourceFile.patch(text, edits: edits, expected: info["base"] as? Int, size: size)
        {
            new = changed
        } else {
            js("resend()")
            return
        }
        textRevision = revision
        let wasComposing = composing
        composing = info["composing"] as? Bool == true
        let changed = !SourceFile.same(text, new)
        if changed {
            text = new
            onChange?(new)
        }
        guard kind == "tex", changed || composing != wasComposing else { return }
        pending?.cancel()
        pending = nil
        if !composing {
            if live { scheduleAutomaticBuild() }
            scheduleIndexRefresh()
            // Typing invalidates the previous result without walking open tabs or
            // querying disk. Undoing to the compiled source needs a fresh check.
            notifyStatus(current: false)
            if !live, product?.inputs.matchesSource(text) == true { pollProject() }
        }
    }
    func adoptDiskText(_ value: String, completion: @escaping (Bool) -> Void) {
        let installed = { [weak self] in
            guard let self else { return }
            self.text = value
            self.composing = false
            self.cancelSync()
            if self.kind == "tex" {
                self.refreshTeXIndex()
                self.installScrollIndex(align: false)
                if self.live { self.scheduleAutomaticBuild() }
                self.notifyStatus()
            } else if self.kind == "md" {
                self.js("updateAssets()")
            }
            completion(true)
        }
        guard ready, !SourceFile.same(value, text) else {
            installed()
            return
        }
        let oldID = sessionID
        let revision = textRevision
        pendingAdoptSession = oldID &+ 1
        pendingAdoptMessages = []
        let script = "window.clio.replaceFromDisk(\(json(value)),\(oldID),\(revision))"
        web.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self else { return }
            let queued = self.pendingAdoptMessages
            self.pendingAdoptSession = nil
            self.pendingAdoptMessages = []
            guard result as? Bool == true, self.sessionID == oldID, self.textRevision == revision else {
                completion(false)
                return
            }
            self.sessionID = oldID &+ 1
            self.textRevision = 0
            installed()
            for msg in queued { self.receive(msg) }
        }
    }

    func receive(_ info: [String: Any]) {
        // replaceFromDisk emits the new outline synchronously, before WebKit
        // acknowledges the session change. Preserve message order until then.
        if let pendingAdoptSession, info["session"] as? Int == pendingAdoptSession,
            let type = info["type"] as? String, ["change", "position", "outline", "activeHeading"].contains(type)
        {
            pendingAdoptMessages.append(info)
            return
        }
        let line = info["line"] as? Int ?? 1
        switch info["type"] as? String {
        case "error":
            let kind = (info["kind"] as? String) == "promise" ? "promise" : "script"
            NSLog("Clio WebKit %@ error at %ld:%ld (session %ld)", kind, line, info["column"] as? Int ?? 0, sessionID)
        case "ready":
            ready = true
            createEditor()
            resumeCursor()
            if let line = pendingLine {
                pendingLine = nil
                revealLine(line)
            }
            if kind == "tex" { refreshTeXIndex() }
            if kind == "md" { refresh?() }
            if let n = requestedLine {
                jump(n)
                requestedLine = nil
            } else if focusPending || window?.firstResponder === web {
                focusWritingPane()
            }
        case "previewBounds": markdown?.boundsChanged(info)
        case "context": markdown?.context(info)
        case "writingContext": markdown?.writingContext(info)
        case "writingTableContext": markdown?.writingTableContext(info)
        case "writingImageContext": markdown?.writingImageContext(info)
        case "writingImageRelocate": markdown?.writingImageRelocate(info)
        case "pasteImage":
            if kind == "md", let doc = markdown?.document {
                let from = info["from"] as? Int ?? 0
                let to = info["to"] as? Int ?? from
                MarkdownAssets.pasteClipboardImage(into: doc, at: from, replaceTo: to)
            }
        case "outline":
            if kind == "md", (info["session"] as? Int) == sessionID,
                let raw = info["items"] as? [[String: Any]]
            {
                cachedOutline = raw.compactMap(OutlineItem.init)
                markdownOutline?.update(items: cachedOutline)
            }
        case "activeHeading":
            if kind == "md", (info["session"] as? Int) == sessionID, let from = info["from"] as? Int {
                markdownOutline?.setActive(from: from)
            }
        case "previewSelection": markdown?.showSelection(info)
        case "formula":
            if kind == "md", let text = info["text"] as? String { MarkdownReading.copyText(text) }
        case "position":
            if let id = info["session"] as? Int, id == sessionID, let next = EditorPosition(info) {
                position = next
            }
        case "change":
            applyChange(info)
        case "focus":
            activatePane(info["preview"] as? Bool == true)
        case "zoom":
            guard let factor = info["factor"] as? Double, factor.isFinite, factor > 0 else { return }
            if (info["pane"] as? String) == "preview" && kind == "md" {
                setPreviewZoom(previewZoom * CGFloat(factor))
            } else {
                setSourceZoom(sourceZoom * CGFloat(factor))
            }
        case "scroll": receiveScroll(info)
        case "definition":
            guard kind == "tex", let file, let path = info["file"] as? String else { return }
            let main = (root ?? TeXProcess.root(file, text)).normalized
            let dest = main.folder.appendingPathComponent(path).normalized
            guard dest.path.hasPrefix(main.folder.path + "/"),
                ["tex", "latex", "bib", "sty", "cls"].contains(dest.ext),
                fm.fileExists(atPath: dest.path)
            else { return }
            if dest == file.normalized { jump(line) } else { onSource?(dest, line, main) }
        case "jump":
            if kind == "md" {
                if isWriting { transition(to: .layout(.preview)) }
                else if mode == 0 { setMode(modeBeforeComparison == nil ? 1 : 2) }
                js("locateLine(\(line))")
            } else if kind == "tex" {
                if product == nil && !busy && pending == nil {
                    onCompile?()
                    guard busy else { return }
                }
                enqueue(.source(line, info["column"] as? Int ?? 1, info["fraction"] as? Double ?? 0))
            }
        case "source":
            if mode == 2 { setMode(modeBeforeComparison == nil ? 1 : 0) }
            jump(line)
        case "link":
            if let link = info["href"] as? String { onLink?(link) }
        default: break
        }
    }
    var previewHasFocus: Bool {
        if mode != 1 { return mode == 2 }
        if kind == "tex", let field = window?.firstResponder as? NSView, field.isDescendant(of: right) {
            return true
        }
        return preferredPreview
    }
    private func activatePane(_ preview: Bool) {
        guard preferredPreview != preview else { return }
        preferredPreview = preview
        if kind == "tex", !preview, let reader {
            if reader.cropMode { reader.beginCrop() }
            if !reader.findBar.isHidden {
                reader.hideSearch()
                window?.makeFirstResponder(web)
            }
        }
        if preview, kind == "tex" { js("command('closeFind')") }
        scale.sync()
        reader?.scale.sync()
        refresh?()
    }
    func focusWritingPane() {
        focusPending = !ready
        guard let window else { return }
        if waiting != nil, !busy { resumeSync() }
        if previewHasFocus, let reader, !reader.isHidden {
            if reader.findBar.isHidden { window.makeFirstResponder(reader.pdf) } else { reader.find() }
        } else if !web.isHidden {
            window.makeFirstResponder(web)
            // Closing or replacing several previews in one run-loop turn can
            // briefly attach an intermediate editor. Only focus the survivor.
            if ready && !focusQueued {
                focusQueued = true
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.focusQueued = false
                    guard self.ready, !self.web.isHiddenOrHasHiddenAncestor,
                        let responder = self.window?.firstResponder as? NSView,
                        responder === self.web || responder.isDescendant(of: self.web)
                    else { return }
                    self.js("command(" + json(self.previewHasFocus ? "focusPreview" : "focus") + ")")
                }
            }
        }
    }
    func findInPlace() {
        if previewHasFocus && kind == "tex" {
            guard let reader, !reader.isHidden else {
                NSSound.beep()
                return
            }
            reader.find()
            return
        }
        window?.makeFirstResponder(web)
        js("command(" + json(previewHasFocus ? "findPreview" : "find") + ")")
    }
    func nextMatch(_ direction: Int) {
        if previewHasFocus, let reader {
            if reader.findBar.isHidden { findInPlace() } else { reader.nextHit(direction) }
        } else {
            js("nextMatch(\(direction))")
        }
    }
    func command(_ cmd: String) {
        if cmd == "find" {
            findInPlace()
            return
        }
        if cmd == "focus" {
            focusWritingPane()
            return
        }
        if cmd == "jump", kind == "md" {
            if isWriting { transition(to: .layout(.preview)) }
            else if mode == 0 { setMode(modeBeforeComparison == nil ? 1 : 2) }
        }
        if ["bold", "italic", "insertLink"].contains(cmd), kind == "md" {
            if mode == 2 { setMode(modeBeforeComparison == nil ? 1 : 0) }
            activatePane(false)
            window?.makeFirstResponder(web)
        }
        js("command(" + json(cmd) + ")")
    }
    func jump(_ n: Int, select: Bool = true, fraction: Double = 0) {
        if !ready {
            requestedLine = n
            return
        }
        if select {
            if mode == 2 { setMode(modeBeforeComparison == nil ? 1 : 0) }
            activatePane(false)
            window?.makeFirstResponder(web)
        }
        js("jump(\(n),\(select),\(fraction))")
    }
    func preparePrint(_ completion: @escaping (Int?) -> Void) {
        guard ready else {
            completion(nil)
            return
        }
        let session = sessionID
        let revision = textRevision
        web.callAsyncJavaScript("return await window.clio.preparePrint()", arguments: [:], in: nil, in: .page) {
            [weak self] result in
            guard let self, session == self.sessionID, revision == self.textRevision,
                case .success(let count) = result
            else {
                completion(nil)
                return
            }
            completion(count as? Int)
        }
    }

    func append(_ str: String) {
        if ready {
            js("append(" + json(str) + ")")
        } else {
            text += str
            onChange?(text)
        }
    }
    func setComparison(_ comparing: Bool) {
        guard kind == "md" || kind == "tex" else { return }
        if comparing && presentationBeforeComparison == nil {
            presentationBeforeComparison = presentation
            if let saved = panePresentation {
                transition(to: saved)
            } else if presentation.isWriting {
                // Keep Writing active when entering a split pane.
            } else if presentation == .layout(.split) {
                transition(to: .layout(previewHasFocus ? .preview : .source))
            }
        } else if !comparing, let old = presentationBeforeComparison {
            presentationBeforeComparison = nil
            transition(to: old)
        }
    }
    func chooseMode(_ n: Int) {
        guard let layout = EditorLayout(rawValue: n) else { return }
        let target = EditorPresentation.layout(layout)
        if presentationBeforeComparison != nil { panePresentation = target }
        transition(to: target)
    }
    func toggleWriting() {
        guard kind == "md", WritingFeature.enabled else { return }
        let target: EditorPresentation
        if case .writing(let back) = presentation {
            target = .layout(back)
        } else {
            target = .writing(returnTo: presentation.layout)
        }
        if presentationBeforeComparison != nil { panePresentation = target }
        transition(to: target)
        if !target.isWriting && target.layout == .source || target.isWriting { focusWritingPane() }
    }
    func toggleWritingOrSource() {
        guard kind == "md", WritingFeature.enabled else { return }
        let target: EditorPresentation =
            presentation.isWriting ? .layout(.source) : .writing(returnTo: presentation.layout)
        if presentationBeforeComparison != nil { panePresentation = target }
        transition(to: target)
        focusWritingPane()
    }
    func setMode(_ n: Int) {
        guard let layout = EditorLayout(rawValue: n) else { return }
        transition(to: .layout(layout))
    }
    func transition(to target: EditorPresentation, clearingCropRestore: Bool = true) {
        guard kind == "md" || kind == "tex" else { return }
        let coerced: EditorPresentation
        if case .writing(let back) = target, kind != "md" || !WritingFeature.enabled {
            coerced = .layout(back)
        } else {
            coerced = target
        }
        guard presentation != coerced else { return }
        if clearingCropRestore {
            markdown?.restorePresentationAfterCrop = nil
            markdown?.cancel()
        }
        scale.popup.close()
        reader?.scale.popup.close()
        if kind == "tex", mode == 1, split.bounds.width > 0 {
            splitFraction = max(
                0.25, min(0.75, web.frame.width / max(1, split.bounds.width - split.dividerThickness)))
        }
        let shouldFocus = (window?.firstResponder as? NSView)?.isDescendant(of: self) == true
        presentation = coerced
        if coerced.isWriting || coerced == .layout(.source) || coerced == .layout(.split) {
            lastEditablePresentation = coerced
        }
        if coerced.isWriting || coerced == .layout(.source) { preferredPreview = false }
        if coerced == .layout(.preview) { preferredPreview = true }
        if kind == "tex" {
            js("link(\(scrollEnabled))")
            if mode == 0, let r = reader {
                if r.cropMode { r.beginCrop() }
                if !r.findBar.isHidden { r.hideSearch() }
            }
            if mode == 2 { js("command('closeFind')") }
            web.isHidden = mode == 2
            right.isHidden = mode == 0
            split.adjustSubviews()
            restoreDivider()
            split.layoutSubtreeIfNeeded()
            viewportChanged()
        } else {
            js("setPresentation(\(mode),\(isWriting))")
            markdown?.place()
        }
        if shouldFocus { focusWritingPane() }
        scale.sync()
        reader?.scale.sync()
        refresh?()
    }
    func toggleLink() {
        linked.toggle()
        js("link(\(scrollEnabled))")
        if !linked { cancelSync() }
        refresh?()
    }

    // MARK: Build lifecycle

    var exportReady: Bool {
        guard !busy, !composing, issue.isEmpty, let product, let file else { return false }
        return product.inputs.matches(
            source: file, text: text, compiler: compiler,
            main: root, others: projectBuffers?() ?? [:])
    }
    var buildStatus: String {
        if busy { return "编译中" }
        if !issue.isEmpty { return "编译失败" }
        if product == nil { return "待编译" }
        // Drawing the toolbar must not walk the project directory.
        return lastStatus == "已更新" ? lastStatus : "待更新"
    }
    private func notifyStatus(current: Bool? = nil) {
        let now: String
        if busy || !issue.isEmpty || product == nil {
            now = buildStatus
        } else {
            now = (current ?? exportReady) ? "已更新" : "待更新"
        }
        guard lastStatus != now else { return }
        lastStatus = now
        refresh?()
    }
    func scheduleAutomaticBuild() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            guard self.live, !self.composing, let file = self.file else { return }
            // A different % !TEX root directive may refer to a separate project.
            if let main = self.trustedMain, main != (self.root ?? TeXProcess.root(file, self.text)).normalized {
                self.live = false
                self.refresh?()
                return
            }
            if self.exportReady {
                self.notifyStatus(current: true)
                self.resumeSync()
                return
            }
            self.build()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.48, execute: work)
    }
    func pollProject() {
        guard kind == "tex", !busy, !composing, pending == nil, !checkingInputs, issue.isEmpty,
            let product, let file
        else { return }
        let source = text
        let target = compiler
        let main = root
        let files = projectBuffers?() ?? [:]
        checkingInputs = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let current = product.inputs.matches(
                source: file, text: source, compiler: target, main: main, others: files)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.checkingInputs = false
                guard self.product?.snapshot === product.snapshot, !self.busy, !self.composing,
                    self.pending == nil, self.file == file, self.compiler == target, self.root == main,
                    SourceFile.same(self.text, source), self.issue.isEmpty,
                    SourceFile.same(files, self.projectBuffers?() ?? [:])
                else { return }
                self.notifyStatus(current: current)
                if self.live && !current { self.scheduleAutomaticBuild() }
            }
        }
    }
    func savePDF(for document: Document, source: URL, version: FileVersion) {
        TeXPDFSave(TeXBuild(self, source: source), in: document, version: version).start()
    }
    // Pausing live updates and allowing compilation on explicit save are
    // separate choices. Never extend trust to a different % !TEX root.
    func allowBuildOnSave(_ root: URL) -> Bool {
        if live && trustedMain == root { return true }
        if savePermission?.root != root {
            let allowed = confirm("保存时编译“\(root.name)”？",
                "源码已保存。Clio会调用本机TeX Live更新同名PDF，关闭shell-escape。请只编译可信项目。\n\n\(root.path)",
                buttons: ["仅保存源码", "编译并更新PDF"]) == 1
            savePermission = (root, allowed)
        }
        return savePermission?.allowed == true
    }

    func build() {
        guard let url = file, kind == "tex" else { return }
        pending?.cancel()
        pending = nil
        if busy {
            queueAgain = true
            return
        }
        let job = pdfSave.flatMap { $0.needsBuild ? $0.job : nil } ?? TeXBuild(self, source: url)
        if live { trustedMain = job.root }
        // Retain the latest request; the just-launched job publishes a new SyncTeX file.
        syncWork?.cancel()
        syncID &+= 1
        busy = true
        buildToken += 1
        banner.isHidden = true
        let token = buildToken
        let engine = runner
        let snapshot = job.text
        let target = job.compiler
        let main = job.main
        let openFiles = job.buffers
        let previous = product
        note.stringValue = "正在排版…"
        notifyStatus()
        engine.queue.async { [weak self] in
            let output = Result {
                let result = try engine.build(
                    source: url, text: snapshot, compiler: target, main: job.root, others: openFiles)
                let samePDF = previous?.data == result.data
                let current = job.matches(result)
                return (result, TeXScrollIndex(result), samePDF, current)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, token == self.buildToken else { return }
                self.busy = false
                let changed = !SourceFile.same(snapshot, self.text) || target != self.compiler || main != self.root
                    || job.root != (self.root ?? TeXProcess.root(url, self.text)).normalized
                // Publication follows the saved revision even when it is
                // already too old to display in the live preview.
                if let save = self.pdfSave, save.needsBuild, save.job.same(as: job) {
                    switch output {
                    case .success(let (result, _, _, _)): save.publish(result)
                    case .failure: save.finish()
                    }
                }
                var displayedCurrent = false
                let repeatBuild = self.queueAgain || (changed && self.live && self.pending == nil)
                self.queueAgain = false
                switch output {
                case .success(let (result, index, samePDF, verified)):
                    var now = self.projectBuffers?() ?? [:]
                    now.removeValue(forKey: url)
                    let current =
                        !changed && self.file == url
                        && (SourceFile.same(openFiles, now)
                            ? verified
                            : result.inputs.matches(
                                source: url, text: snapshot, compiler: target, main: main, others: now))
                    let keep = self.product != nil
                    let reuse =
                        samePDF && self.product?.snapshot === previous?.snapshot
                        && self.reader?.current != nil
                    if current || (!keep && !changed && self.file == url) {
                        if let r = self.reader, reuse || r.load(result.data, keep: keep) {
                            displayedCurrent = current
                            self.product = result
                            self.scrollIndex = index
                            self.empty.isHidden = true
                            r.isHidden = false
                            self.split.layoutSubtreeIfNeeded()
                            // PDFKit first restores the reading position on the next run-loop turn.
                            DispatchQueue.main.async { [weak self, weak r] in
                                guard let self, self.product?.snapshot === result.snapshot else { return }
                                r?.suppression = .distantPast
                                // Reader restored the visible page and point. A new map
                                // should guide the next scroll, not move the paper again.
                                self.installScrollIndex(align: !keep && !self.previewHasFocus)
                            }
                            if !keep {
                                later(0.06) { [weak self, weak r] in
                                    guard let r else { return }
                                    if r.fitting != "manual" { r.fit("reading") }
                                    self?.restoreCompiledView(r)
                                }
                            }
                            self.issue = ""
                            self.banner.isHidden = true
                            self.refreshTeXIndex()
                            if current { self.resumeSync() }
                        } else {
                            self.failed("无法显示生成的PDF")
                        }
                    } else {
                        self.issue = ""
                        if !repeatBuild { self.note.stringValue = self.product == nil ? "预览尚未生成" : "" }
                    }
                case .failure(let e):
                    if !changed || !repeatBuild { self.failed(e.localizedDescription) }
                }
                if self.pdfSave?.needsBuild == true {
                    self.build()
                } else if repeatBuild && !self.composing {
                    if self.live && changed { self.scheduleAutomaticBuild() }
                    else { self.build() }
                } else {
                    self.notifyStatus(current: displayedCurrent)
                }
            }
        }
    }
    private func failed(_ error: String) {
        cancelSync()
        issue = error
        note.stringValue = "等待成功编译"
        message.stringValue =
            (product == nil ? "" : "保留上次预览　") + (error.components(separatedBy: .newlines).first ?? "")
        message.toolTip = error
        let focus = issueLocation
        errorJump.isHidden = focus == nil
        if let (url, line) = focus {
            errorJump.title = "第\(line)行"
            errorJump.toolTip = "\(url.name) · 第\(line)行"
            errorJump.invalidateIntrinsicContentSize()
        }
        banner.isHidden = false
    }
    var issueLocation: (URL, Int)? {
        guard let file, !issue.isEmpty else { return nil }
        let main = (root ?? TeXProcess.root(file, text)).normalized
        let message = issue as NSString
        let full = NSRange(location: 0, length: message.length)
        let filename = try? NSRegularExpression(pattern: #"(?im)^\s*(.+?\.(?:tex|latex|sty|cls|bib)):(\d+):"#)
        if let hit = filename?.firstMatch(in: issue, range: full) {
            let path = message.substring(with: hit.range(at: 1))
            let url = URL(fileURLWithPath: path, relativeTo: main.folder).normalized
            guard let n = Int(message.substring(with: hit.range(at: 2))), n > 0,
                url.path.hasPrefix(main.folder.path + "/"), fm.fileExists(atPath: url.path)
            else { return nil }
            return (url, n)
        }
        let line = try? NSRegularExpression(pattern: #"(?m)^\s*l\.(\d+)\b"#)
        if let hit = line?.firstMatch(in: issue, range: full), main == file.normalized,
            let n = Int(message.substring(with: hit.range(at: 1))), n > 0
        {
            return (main, n)
        }
        return nil
    }
    func goToIssue() {
        guard let (url, n) = issueLocation, let file else { return }
        if url == file.normalized { jump(n) } else { onSource?(url, n, root ?? TeXProcess.root(file, text)) }
    }
    func showIssue() {
        guard !issue.isEmpty else { return }
        guard let (url, n) = issueLocation else {
            alert("编译出错", issue)
            return
        }
        if confirm("编译出错", "\(url.name) · 第\(n)行\n\n" + issue, buttons: ["定位到错误", "关闭"]) == 0 { goToIssue() }
    }

    // MARK: Bidirectional source mapping

    private func cancelSync() {
        syncID &+= 1
        syncWork?.cancel()
        waiting = nil
    }
    private func installScrollIndex(align: Bool) {
        guard ready, let index = scrollIndex, let reader else { return }
        scrollGeneration += 1
        nextViewport = nil
        lastRatio = reader.viewport?.ratio ?? 1
        lastPDFOffset = reader.clip?.bounds.minY
        let follow = align && scrollEnabled && waiting == nil && reader.findBar.isHidden
        js(
            "texMap(\(scrollGeneration),\(json(index.points)),\(json(index.range)),\(lastRatio),\(scrollRevision),\(follow))"
        )
    }
    private func receiveScroll(_ info: [String: Any]) {
        guard scrollIndex != nil, scrollEnabled, window != nil,
            let reader, !reader.isHidden, reader.findBar.isHidden,
            info["generation"] as? Int == scrollGeneration, info["revision"] as? Int == scrollRevision,
            let progress = info["progress"] as? Double, (0...1).contains(progress)
        else { return }
        applyingSourceScroll = true
        reader.scrollPreview(to: progress)
        lastPDFOffset = reader.clip?.bounds.minY
        applyingSourceScroll = false
    }
    private func viewportChanged() {
        guard ready, !applyingSourceScroll, scrollIndex != nil, let reader, !reader.isHidden,
            let viewport = reader.viewport, let offset = reader.clip?.bounds.minY
        else { return }
        let resized = abs(lastRatio - viewport.ratio) > 0.000001
        let moved = lastPDFOffset.map { abs($0 - offset) > 0.25 } ?? false
        lastPDFOffset = offset
        guard
            resized
                || (moved && scrollEnabled && window != nil && Date() > reader.suppression && !reader.trail.busy
                    && reader.findBar.isHidden)
        else { return }
        lastRatio = viewport.ratio
        scrollRevision += 1
        let progress = resized ? "null" : String(Double(viewport.progress))
        nextViewport = "window.clio.texViewport(\(scrollGeneration),\(lastRatio),\(scrollRevision),\(progress))"
        pushViewport()
    }
    // Bound the bridge backlog to one in flight and one latest position,
    // including while WebKit is reflowing a long document.
    private func pushViewport() {
        guard !pushingViewport, let script = nextViewport else { return }
        pushingViewport = true
        nextViewport = nil
        web.evaluateJavaScript(script) { [weak self] _, _ in
            self?.pushingViewport = false
            self?.pushViewport()
        }
    }

    // Exact jumps are the only operations that need the SyncTeX CLI.
    private func enqueue(_ intent: SyncIntent) {
        guard issue.isEmpty || busy || pending != nil else { return }
        waiting = intent
        resumeSync()
    }
    private func resumeSync() {
        guard let intent = waiting, let product, window != nil, !busy, pending == nil, !composing,
            issue.isEmpty,
            let reader, product.source == file?.normalized
        else { return }
        syncID &+= 1
        let id = syncID
        syncWork?.cancel()
        let fromPage: CGFloat
        if case .page(let i, _) = intent, let page = reader.current?.page(at: i) {
            fromPage = page.bounds(for: .mediaBox).maxY
        } else {
            fromPage = 0
        }
        let index = scrollIndex
        let task = DispatchWorkItem { [weak self] in
            switch intent {
            case .source(let line, let column, let fraction):
                let result = index?.forward(line, fraction: fraction) ?? product.forward(line, column: column)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.syncID == id, self.window != nil else { return }
                    self.waiting = nil
                    guard let (idx, rect) = result, let page = reader.current?.page(at: idx) else { return }
                    if self.mode == 0 { self.setMode(self.modeBeforeComparison == nil ? 1 : 2) }
                    let bounds = page.bounds(for: .mediaBox)
                    let box = CGRect(
                        x: bounds.minX + rect.minX, y: bounds.maxY - rect.minY, width: max(rect.width, 18),
                        height: rect.height)
                    let focus = box.height > 36 ? box : ReadingTarget.line(
                        on: page, near: CGPoint(x: box.midX, y: box.midY), fallback: box)
                    reader.scrollTo(page: page, rect: focus, centered: true)
                }
            case .page(let page, let pt):
                let y = fromPage - pt.y
                let result = product.backward(page, pt.x, y)
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.syncID == id, self.window != nil else { return }
                    self.waiting = nil
                    guard let (url, line) = result else { return }
                    if url == product.source {
                        let hit = index?.backward(line, page: page, y: y)
                        self.jump(hit?.line ?? line, fraction: hit?.fraction ?? 0)
                    } else if url.path.hasPrefix(product.directory.path + "/"),
                        ["tex", "latex"].contains(url.ext)
                    {
                        self.onSource?(url, line, product.root)
                    }
                }
            }
        }
        syncWork = task
        runner.queue.async(execute: task)
    }
}
