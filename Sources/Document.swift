import AppKit
import PDFKit
import UniformTypeIdentifiers
import WebKit

final class Document {
    var draftURL = Draft.directory.appendingPathComponent(UUID().uuidString + ".draft")
    var draftTask: DispatchWorkItem?, draftWrite: DispatchWorkItem?, draftFailed = false
    var folderPreview = false
    var recovered = false
    var refreshing = false
    var waitingForVersion: FileVersion?
    var unreadableVersion: FileVersion?
    var waitingSince = 0.0
    var file: URL?, title: String
    var editor: Editor?, reader: Reader?
    var kind: String, body: NSView
    var diskVersion: FileVersion?, baselinePath: String?
    func matches(_ url: URL) -> Bool {
        file.map { FileSafety.same($0, url) } ?? false
    }
    var changedOnDisk: Bool {
        guard let file else { return false }
        return baselinePath == file.path ? FileVersion(file) != diskVersion : file.modified != stamp
    }
    func recordVersion(_ url: URL) {
        baselinePath = url.path
        diskVersion = FileVersion(url)
        unreadableVersion = nil
        waitingForVersion = nil
        stamp = diskVersion?.modified
    }
    var stamp: Date?, external = false
    var savedText = "" { didSet { dirtyCheck = nil } }
    private var dirtyCheck: (version: UInt, dirty: Bool)?
    var bom = false, newline = "\n"
    var sample: Bool { file.map(FileSafety.isBundled) ?? false }
    var visiblePDF: Reader? {
        if let reader { return reader }
        guard let editor, editor.kind == "tex", editor.mode != 0, let preview = editor.reader, !preview.isHidden
        else { return nil }
        return preview
    }
    var zoomButton: ZoomButton? {
        visiblePDF?.scale ?? editor?.scale ?? (body as? ImageStage)?.scale
    }
    var dirty: Bool {
        if recovered { return true }
        if let editor {
            if let dirtyCheck, dirtyCheck.version == editor.contentVersion { return dirtyCheck.dirty }
            let changed = !SourceFile.same(savedText, editor.text)
            dirtyCheck = (editor.contentVersion, changed)
            return changed
        }
        return reader?.dirty ?? false
    }
    var icon: String {
        [
            "pdf": "doc.richtext", "tex": "chevron.left.forwardslash.chevron.right", "md": "note.text",
            "image": "photo", "txt": "doc.plaintext",
        ][kind] ?? "doc"
    }
    // Assign the pale paper and its matching icon together. A tab keeps
    // both colors as it moves between groups or windows.
    private static let tints: [(ink: NSColor, paper: NSColor)] = [
        (teal, adaptiveInk(0xdfefe8, 0x2c403a)),
        (irisInk, adaptiveInk(0xeae6f8, 0x3c354e)),
        (adaptiveInk(0x50667c, 0xacc6e0), adaptiveInk(0xe1edf9, 0x2b3c50)),
        (adaptiveInk(0x795e45, 0xd2bda7), adaptiveInk(0xf9eddd, 0x493b2e)),
        (adaptiveInk(0x7c5866, 0xd7b8c4), adaptiveInk(0xf7e6ec, 0x49303d)),
        (adaptiveInk(0x606646, 0xc0c7a7), adaptiveInk(0xedf1df, 0x38412d)),
        (adaptiveInk(0x41696f, 0xabcdd0), adaptiveInk(0xdff0f3, 0x284146)),
        (adaptiveInk(0x815b4b, 0xd8b9a9), adaptiveInk(0xf9e8de, 0x48352e)),
    ]
    private(set) var tintIndex: Int
    var tabTone: NSColor { Self.tints[tintIndex].ink }
    var bandTone: NSColor { Self.tints[tintIndex].paper }
    var accent: NSColor {
        ["pdf": teal, "tex": irisInk, "md": irisInk][kind] ?? quietInk
    }
    weak var desk: Desk?
    weak var linkedNote: Document?
    var savedNote: URL?
    var active: Bool { desk?.active === self }
    var lastDirty = false
    init(
        _ desk: Desk, _ url: URL?, kind defaultKind: String = "md", title defaultName: String = "未命名.md",
        recovery: Draft? = nil, savedTint: Int? = nil, restoringWorkspace: Bool = false
    )
        throws
    {
        let others = desk.allTabs?() ?? desk.tabs
        let counts = Dictionary(grouping: others, by: { $0.tintIndex })
        if let savedTint, Self.tints.indices.contains(savedTint) {
            tintIndex = savedTint
        } else {
            tintIndex = Self.tints.indices.min { (counts[$0]?.count ?? 0) < (counts[$1]?.count ?? 0) } ?? 0
        }
        file = url
        title = url?.name ?? defaultName
        self.desk = desk
        stamp = url?.modified
        diskVersion = url.flatMap(FileVersion.init)
        baselinePath = url?.path
        let ext = url?.ext ?? defaultKind
        let data =
            try recovery?.restoredContent() ?? url.map {
                try Data(contentsOf: $0)
            } ?? Data()
        recovered = recovery != nil
        if ext == "pdf"
            || (!["tex", "latex", "md", "markdown", "mdown", "txt"].contains(ext)
                && data.starts(with: Data("%PDF".utf8)))
        {
            let r = Reader()
            kind = "pdf"
            reader = r
            body = r
            let page = url.map { UserDefaults.standard.integer(forKey: "page:" + $0.path) } ?? 0
            guard r.load(data, page: page) else {
                throw TeXFailure("无法打开PDF，请检查文件和密码。")
            }
            r.changed = { [weak self] in self?.touch() }
            r.pinsChanged = { [weak self] in self?.rememberPins() }
            if let url, !sample { r.restoreState(url, skipReading: restoringWorkspace) }
        } else if url != nil, UTType(filenameExtension: ext)?.conforms(to: .image) == true,
            let image = NSImage(data: data)
        {
            let stage = ImageStage(image)
            kind = "image"
            body = stage
        } else {
            let source = try SourceFile(data)
            let str = source.text
            bom = source.bom
            newline = source.newline
            kind =
                ["tex", "latex"].contains(ext)
                ? "tex" : (["md", "markdown", "mdown"].contains(ext) ? "md" : "txt")
            if let recovery {
                bom = recovery.bom
                newline = recovery.newline
            }
            savedText = str
            let ed = Editor(url, str, kind: kind)
            body = ed
            editor = ed
            ed.onChange = { [weak self] _ in self?.touch() }
            ed.onCompile = { [weak self] in self?.compile() }
            ed.refresh = { [weak self] in
                if let s = self, s.desk?.visible.contains(where: { $0 === s }) == true { s.desk?.toolbar() }
            }
            ed.onLink = { [weak self] link in self?.follow(link) }
        }
        attach(to: desk)
        if !sample, recovery == nil, !restoringWorkspace { recall() }
        if kind == "pdf" || kind == "md" { restorePins() }
    }
    func attach(to desk: Desk) {
        self.desk = desk
        editor?.markdown?.document = self
        editor?.reader?.previewOwner = self
        editor?.reader?.pinsChanged = { [weak self] in self?.rememberPins() }
        editor?.reader?.excerpt = { [weak self] text, page in
            if let self { self.desk?.openNotes(self, text, page) }
        }
        if let r = reader {
            r.owner = self
            r.viewportChanged = { [weak desk, weak r] in if let r { desk?.syncView(from: r) } }
            r.refresh = { [weak desk] in desk?.toolbar() }
            r.excerpt = { [weak self] text, page in
                if let s = self { s.desk?.openNotes(s, text, page) }
            }
        }
        if let ed = editor {
            ed.projectBuffers = { [weak desk] in
                var files = [URL: String]()
                for d in desk?.allTabs?() ?? desk?.tabs ?? [] {
                    if let url = d.file, let e = d.editor, d.dirty,
                        ["tex", "latex", "bib", "sty", "cls", "bst", "bbx", "cbx"].contains(url.ext)
                    {
                        files[url] = e.text
                    }
                }
                return files
            }
            ed.onSource = { [weak desk] url, n, root in
                if let next = desk?.open(url)?.editor {
                    if next.kind == "tex" { next.root = root }
                    next.jump(n)
                }
            }
            ed.onOpenProjectFile = { [weak desk] url, root in
                if let opened = desk?.open(url), let next = opened.editor, opened.kind == "tex",
                    opened.file?.normalized != root, next.root == nil, next.product == nil,
                    !next.text.contains("\\documentclass")
                {
                    next.root = root
                }
            }
        }
    }
    func follow(_ link: String) {
        let rawParts = link.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
        let rawPath = String(rawParts[0]).removingPercentEncoding ?? String(rawParts[0])
        let rawFrag = rawParts.count > 1 ? String(rawParts[1]) : nil
        if let u = URL(string: link), let scheme = u.scheme?.lowercased(), !scheme.isEmpty {
            if ["https", "http", "mailto"].contains(scheme) {
                NSWorkspace.shared.open(u)
                return
            }
            guard u.isFileURL else { return }
        }
        var targetURL: URL?
        var fragment: String? = rawFrag
        if let u = URL(string: link, relativeTo: file?.folder), u.isFileURL {
            if let host = u.host, !host.isEmpty, host.lowercased() != "localhost" { return }
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                targetURL = URL(fileURLWithPath: u.path)
            }
            if fragment == nil { fragment = u.fragment }
        }
        if targetURL == nil
            && ["pdf", "tex", "latex", "md", "mdown", "markdown"].contains(
                (rawPath as NSString).pathExtension.lowercased())
        {
            let candidateName = URL(fileURLWithPath: rawPath).lastPathComponent
            let pool = desk?.allTabs?() ?? desk?.tabs ?? []
            if let linked = pool.first(where: { $0.linkedNote === self && $0.file?.name == candidateName })?
                .file
            {
                targetURL = linked
            } else {
                var candidates = [URL]()
                var seenPaths = Set<String>()
                for item in pool.compactMap(\.file) + (desk?.recent ?? []) {
                    let norm = item.normalized
                    guard norm.name == candidateName, fm.fileExists(atPath: norm.path),
                        seenPaths.insert(norm.path).inserted
                    else { continue }
                    candidates.append(norm)
                }
                if candidates.count == 1 {
                    targetURL = candidates[0]
                } else if candidates.count > 1 {
                    let listed = candidates.prefix(3).map { $0.folder.name + "/" + $0.name }
                    let buttons = Array(listed) + ["取消"]
                    let choice = confirm(
                        "找到多个同名文件“\(candidateName)”", "请选择要打开的原文：", buttons: buttons)
                    if choice < listed.count { targetURL = candidates[choice] }
                }
            }
        }
        guard let resolved = targetURL else { return }
        if resolved.ext == "pdf", let dest = desk?.open(resolved)?.reader {
            if dest.organizer != nil { dest.closeOrganizer() }
            if let frag = fragment, let clip = Clipping.parse(frag),
                clip.page < (dest.current?.pageCount ?? 0),
                let page = dest.current?.page(at: clip.page)
            {
                let rect = clip.rect.intersection(page.bounds(for: .cropBox))
                if !rect.isEmpty {
                    dest.show(page, rect)
                } else {
                    dest.jumpToPage(clip.page, flash: true)
                }
            } else if let frag = fragment, frag.hasPrefix("page="),
                let n = Int(frag.dropFirst(5).prefix(while: \.isNumber)), n > 0
            {
                dest.jumpToPage(n - 1, flash: true)
            }
        } else if ["md", "markdown", "mdown", "tex", "latex", "txt", "png", "jpg", "jpeg"].contains(
            resolved.ext),
            let e = desk?.open(resolved)?.editor, let frag = fragment
        {
            if frag.hasPrefix("L"), let line = Int(frag.dropFirst()), line > 0 {
                e.revealLine(line)
            } else if e.kind == "tex", frag.hasPrefix("page="),
                let n = Int(frag.dropFirst(5).prefix(while: \.isNumber)), n > 0
            {
                e.pendingExcerpt = (n - 1, Clipping.parse(frag))
                if e.mode == 0 { e.chooseMode(1) }
                if let r = e.reader, r.current != nil { e.restoreCompiledView(r) }
            }
        }
    }
    func touch() {
        if folderPreview && dirty { keepTab() }
        queueDraft()
        if lastDirty != dirty {
            lastDirty = dirty
            desk?.tabTitles()
        }
        if active && desk?.window.isDocumentEdited != dirty { desk?.setWindowTitle() }
    }
    func remember() {
        rememberReading()
        if let url = file, let r = reader, !sample {
            if let state = ReadingState(r), let data = try? JSONEncoder().encode(state) {
                UserDefaults.standard.set(data, forKey: "reading:" + url.path)
            }
            UserDefaults.standard.set(r.number, forKey: "page:" + url.path)
        }
    }
    private var pinKey: String? {
        guard !sample, let url = file else { return nil }
        #if !CLIO_QA
            if url.path.contains("/.build/Checks/") { return nil }
        #endif
        return "pins:" + url.path
    }
    func rememberPins() {
        guard let key = pinKey else { return }
        let state: SavedPinBoard
        if let md = editor?.markdown {
            state = md.pins.exportState()
            do { try md.persist(state) } catch {
                pretty(error)
                return
            }
        } else if let r = reader ?? editor?.reader, r.current != nil, !r.dirty {
            state = r.pins.exportState()
        } else {
            return
        }
        if state.items.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }
    func restorePins() {
        guard let key = pinKey,
            let data = UserDefaults.standard.data(forKey: key),
            let saved = try? JSONDecoder().decode(SavedPinBoard.self, from: data)
        else { return }
        if let md = editor?.markdown {
            md.restore(saved)
        } else if let r = reader ?? editor?.reader {
            r.pins.restore(saved, in: r)
        }
    }
    func compile() {
        keepTab()
        guard let e = editor, e.kind == "tex" else { return }
        if file == nil && !save() { return }
        if !e.live && !sample {
            let permission = confirm(
                "编译这个TeX项目？", "Clio将调用本机TeX Live，关闭shell-escape。请只编译可信项目。可在编译菜单中暂停自动编译。",
                buttons: ["编译并实时更新", "仅编译一次", "取消"])
            guard permission < 2 else { return }
            e.live = permission == 0
        }
        if sample { e.live = true }
        if e.mode == 0 && desk?.right == nil { e.setMode(1) }
        e.build()
    }
    private var saveRequest = 0
    private func saveFromEditor(as copy: Bool, paths: [NSRange]) {
        guard save(as: copy, imagePaths: paths), !copy, kind == "tex", !sample, !external,
            let file, let diskVersion, !changedOnDisk, !dirty, let editor
        else { return }
        editor.savePDF(for: self, source: file, version: diskVersion)
    }
    func saveInteractive(as copy: Bool = false) {
        if let ed = editor, ed.ready {
            saveRequest &+= 1
            let request = saveRequest
            let images = kind == "md" && (copy || sample || external || changedOnDisk)
            ed.flushInput(includeImages: images) { [weak self] ok, paths in
                guard let self, self.saveRequest == request else { return }
                guard ok else { NSSound.beep(); return }
                self.saveFromEditor(as: copy, paths: paths)
            }
        } else {
            saveFromEditor(as: copy, paths: [])
        }
    }
    @discardableResult func save(as copy: Bool = false, imagePaths: [NSRange] = []) -> Bool {
        keepTab()
        guard !refreshing, reader?.commitInlineIfNeeded() != false else { return false }
        guard reader != nil || editor != nil else { return true }
        if !copy && !dirty && !external && file != nil && !sample { return true }
        var destination = file
        if copy || file == nil || sample {
            let name =
                kind == "pdf" ? (file?.stem ?? (title as NSString).deletingPathExtension) + "-编辑.pdf" : title
            destination = chooseSave(name, folder: sample ? nil : file?.folder, pdfOnly: kind == "pdf")
        }
        guard let target = destination else { return false }
        if editor != nil && target.ext == "pdf" {
            alert("请用导出功能生成PDF")
            return false
        }
        let normalizedTarget = target.normalized
        do {
            try FileSafety.check(normalizedTarget, opened: desk?.allTabs?() ?? desk?.tabs ?? [], owner: self)
        } catch {
            pretty(error)
            return false
        }
        let expected = FileVersion(normalizedTarget)
        if let file,
            FileSafety.same(file, normalizedTarget)
                && (external || changedOnDisk || (baselinePath == file.path && expected != diskVersion))
        {
            if !dirty {
                refreshDocument()
                return false
            }
            switch confirm("磁盘上的文件已变化", "可另存当前修改，避免覆盖外部版本。", buttons: ["另存为", "取消", "覆盖磁盘版本"]) {
            case 0: return save(as: true, imagePaths: imagePaths)
            case 2: break
            default: return false
            }
        }
        do {
            if kind == "md", !imagePaths.isEmpty, let oldFile = file, let ed = editor,
                oldFile.folder.normalized != normalizedTarget.folder.normalized
            {
                let original = ed.text
                let result = try MarkdownAssets.saveCopy(
                    from: oldFile, to: normalizedTarget, markdown: original, paths: imagePaths
                ) { updated in
                    guard SourceFile.same(original, ed.text) else { throw TeXFailure("文稿已变化，请重新保存。") }
                    try publishCurrent(to: normalizedTarget, expected: expected, textOverride: updated)
                }
                guard let updated = result else { return false }
                if !SourceFile.same(original, updated) {
                    ed.replaceRangeText(from: 0, to: original.utf16.count, text: updated)
                    ed.text = updated
                }
            } else {
                try publishCurrent(to: normalizedTarget, expected: expected)
            }
            if let r = reader {
                r.savedID = r.identity
            } else if let ed = editor {
                if normalizedTarget != file {
                    if file != nil { ed.markdown?.detachSavedImages() }
                    ed.pdfSave = nil
                    ed.runner.cancel()
                    ed.root = nil
                    ed.live = false
                    ed.product = nil
                    ed.buildToken += 1
                    ed.busy = false
                    ed.pending?.cancel()
                    ed.runner = TeXProcess()
                    if let r = ed.reader {
                        r.closeClippings()
                        r.pins.updateDocument(keep: false, count: 0)
                        r.pdf.document = nil
                        r.pageKeys = []
                        r.isHidden = true
                    }
                }
                savedText = ed.text
                ed.file = normalizedTarget
            }
            recovered = false
            external = false
            file = normalizedTarget
            recordVersion(normalizedTarget)
            title = normalizedTarget.name
            desk?.remember(normalizedTarget)
            desk?.rememberNotes()
            rememberPins()
            reader?.persistBookmarks()
            reader?.persistGroups()
            touch()
            desk?.tabTitles()
            if active {
                desk?.setWindowTitle()
                desk?.toolbar()
            }
            return true
        } catch {
            pretty(error)
            return false
        }
    }
    func closeIfNeeded() -> Bool {
        guard !refreshing else { return false }
        if let save = editor?.pdfSave {
            guard confirm("正在更新“\(save.target.name)”", "源码已保存。现在关闭将取消这次PDF更新。",
                buttons: ["继续等待", "取消更新并关闭"]) == 1 else { return false }
            if editor?.pdfSave === save { editor?.pdfSave = nil }
        }
        if editor?.composing == true {
            desk?.window.makeFirstResponder(nil)
            NSSound.beep()
            return false
        }
        saveRequest &+= 1
        let inlineBlocked = reader?.commitInlineIfNeeded() == false
        remember()
        guard dirty || inlineBlocked else { return true }
        if let desk {
            desk.window.makeKeyAndOrderFront(nil)
            desk.activate(self)
        }
        switch PromptDialog.saveChanges(title, in: desk?.window).runModal() {
        case 0:
            if inlineBlocked && reader?.commitInlineIfNeeded() == false { return false }
            return save() && !dirty
        case 2:
            if let r = reader, r.editing { r.editSession.stopTyping() }
            return true
        default: return false
        }
    }
}
