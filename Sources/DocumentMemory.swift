import AppKit
import PDFKit

struct EditorPosition: Codable {
    var cursor = 0
    var source: CGFloat = 0
    var preview: CGFloat = 0
    var writing: CGFloat?
    var split: CGFloat = 50
    var readingWidth: CGFloat?
    init() {}
    init?(_ info: [String: Any]) {
        guard let cursor = info["cursor"] as? Int, let a = info["source"] as? CGFloat,
            let b = info["preview"] as? CGFloat, let p = info["split"] as? CGFloat,
            a.isFinite, b.isFinite, p.isFinite
        else { return nil }
        self.cursor = max(0, cursor)
        source = max(0, a)
        preview = max(0, b)
        if let w = info["writing"] as? CGFloat, w.isFinite { writing = max(0, w) }
        split = min(95, max(5, p))
        if let width = info["readingWidth"] as? CGFloat, width.isFinite, width > 0 {
            readingWidth = width
        }
    }
}

struct ReaderMemory: Codable {
    var shown: Bool
    var sidebar: Int?
    var width: CGFloat?
    var reading: ReadingState?
    init(_ r: Reader) {
        shown = r.searchOwnsSidebar ? r.restoreNavigation : r.navigatorVisible
        sidebar = r.nav?.normalMode.rawValue
        width = r.stage.preferredSidebarWidth
        reading = ReadingState(r)
    }
    func apply(_ r: Reader) {
        r.stage.preferredSidebarWidth = width
        if shown || r.navigatorVisible {
            r.setNavigator(shown, mode: sidebar.flatMap(ReadingNavigator.Mode.init), animated: false)
        }
        reading?.restore(r)
    }
}

struct DocumentMemory: Codable {
    var kind: String
    var pdf: ReaderMemory?
    var position: EditorPosition?
    var sourceZoom: CGFloat?
    var previewZoom: CGFloat?
    var linked: Bool?
    var mode: Int?
    var paneMode: Int?
    var modeVersion: Int?
    var writing: Bool?
    var writingReturn: Int?
    var paneWriting: Bool?
    var paneWritingReturn: Int?
    var previewFocused: Bool?
    var projectShown: Bool?
    var projectWidth: CGFloat?
    var outlineShown: Bool?
    var outlineWidth: CGFloat?
    var texSplit: CGFloat?
    var note: URL?
    var imageZoom: CGFloat?
    var imageCenter: CGPoint?
    init(_ doc: Document) {
        kind = doc.kind
        note = doc.linkedNote?.file ?? doc.savedNote
        if note == nil, let file = doc.file, !doc.sample {
            if let candidate = UserDefaults.standard.url(forKey: "note:" + file.path) {
                if fm.fileExists(atPath: candidate.path) {
                    note = candidate
                } else {
                    UserDefaults.standard.removeObject(forKey: "note:" + file.path)
                }
            }
        }
        if let stage = doc.body as? ImageStage {
            let view = stage.scroll.documentVisibleRect
            let size = stage.imageView.bounds.size
            imageZoom = stage.scroll.magnification
            if size.width > 0 && size.height > 0 {
                imageCenter = CGPoint(x: view.midX / size.width, y: view.midY / size.height)
            }
        }
        if let r = doc.reader { pdf = ReaderMemory(r) }
        guard let e = doc.editor else { return }
        position = e.position
        sourceZoom = e.sourceZoom
        previewZoom = e.previewZoom
        linked = e.linked
        let single = e.presentationBeforeComparison ?? e.presentation
        mode = single.layout.rawValue
        modeVersion = e.kind == "md" ? 2 : nil
        writing = e.kind == "md" ? single.isWriting : nil
        writingReturn = (e.kind == "md" && single.isWriting) ? single.returnLayout.rawValue : nil
        let splitState = e.presentationBeforeComparison == nil ? e.panePresentation : e.presentation
        paneMode = splitState?.layout.rawValue
        paneWriting = e.kind == "md" ? splitState?.isWriting : nil
        paneWritingReturn = (e.kind == "md" && splitState?.isWriting == true) ? splitState?.returnLayout.rawValue : nil
        previewFocused = e.previewHasFocus
        if e.kind == "md" {
            outlineShown = e.outlineVisible
            outlineWidth = e.preferredOutlineWidth
        }
        if e.kind == "tex" {
            projectShown = e.projectTreeVisible
            projectWidth = e.preferredTreeWidth
            texSplit =
                e.mode == 1 && e.split.bounds.width > 1
                ? e.web.frame.width / max(1, e.split.bounds.width - e.split.dividerThickness) : e.splitFraction
            if let r = e.reader, r.current != nil { pdf = ReaderMemory(r) } else { pdf = e.pendingPDF }
        }
    }
    static func resolvedPresentation(
        writing: Bool?, returnRaw: Int?, mode: Int?, modeVersion: Int? = nil, isMD: Bool
    ) -> EditorPresentation? {
        guard writing != nil || mode != nil else { return nil }
        if isMD && WritingFeature.enabled {
            if writing == true {
                let back = returnRaw.flatMap(EditorLayout.init) ?? .source
                return .writing(returnTo: back)
            }
            if writing == nil || (modeVersion ?? 0) < 2 {
                let back = mode.flatMap(EditorLayout.init) ?? .source
                return .writing(returnTo: back)
            }
        }
        guard let layout = mode.flatMap(EditorLayout.init) else { return nil }
        return .layout(layout)
    }
    var mainPresentation: EditorPresentation? {
        Self.resolvedPresentation(
            writing: writing, returnRaw: writingReturn, mode: mode, modeVersion: modeVersion, isMD: kind == "md")
    }
    var splitPresentation: EditorPresentation? {
        Self.resolvedPresentation(
            writing: paneWriting, returnRaw: paneWritingReturn, mode: paneMode, modeVersion: modeVersion,
            isMD: kind == "md")
    }
    func apply(_ doc: Document, inGroup: Bool = false) {
        guard doc.kind == kind else { return }
        if let note, note.isFileURL, ["md", "mdown", "markdown"].contains(note.ext), !doc.matches(note) {
            doc.savedNote = note
        }
        if let r = doc.reader, let pdf {
            let ticket = r.refreshID
            DispatchQueue.main.async { [weak r] in
                guard let r, r.refreshID == ticket else { return }
                pdf.apply(r)
            }
        }
        if let stage = doc.body as? ImageStage, let imageZoom, let imageCenter {
            DispatchQueue.main.async { [weak stage] in
                guard let stage else { return }
                stage.layoutSubtreeIfNeeded()
                let size = stage.imageView.bounds.size
                stage.scroll.setMagnification(
                    min(12, max(0.1, imageZoom)),
                    centeredAt: CGPoint(
                        x: size.width * min(1, max(0, imageCenter.x)),
                        y: size.height * min(1, max(0, imageCenter.y))))
                stage.scale.sync()
            }
        }
        guard let e = doc.editor else { return }
        e.panePresentation = splitPresentation
        if let linked, e.linked != linked { e.toggleLink() }
        if let z = sourceZoom { e.setSourceZoom(z) }
        if let z = previewZoom { e.setPreviewZoom(z) }
        if let target = mainPresentation { e.transition(to: target) }
        if let previewFocused { e.preferredPreview = previewFocused }
        if e.kind == "md" {
            e.preferredOutlineWidth = outlineWidth
            if outlineShown == true { e.setOutline(true) }
        }
        if e.kind == "tex" {
            e.preferredTreeWidth = projectWidth
            if projectShown == true && doc.desk?.folder == nil && !inGroup { e.setProjectTree(true) }
            if let ratio = texSplit {
                e.splitFraction = min(0.75, max(0.25, ratio))
                e.restoreDivider()
            }
            e.pendingPDF = pdf
        }
        if let position {
            e.position = position
            e.resumePosition = true
            e.resumeCursor()
        }
    }
}

// Only bound disposable view preferences saved from this version onward.
// Older entries have no reliable recency. Never expire user-created data.
enum ReadingCache {
    static func record(_ path: String, in defaults: UserDefaults = .standard, limit: Int = 512) {
        let key = "recentViewPaths-v1"
        var order = defaults.stringArray(forKey: key) ?? []
        if order.last == path { return }
        order.removeAll { $0 == path }
        order.append(path)
        while order.count > max(1, limit) {
            let old = order.removeFirst()
            let viewKey = "document-v1:" + old
            if let data = defaults.data(forKey: viewKey) {
                guard let memory = try? JSONDecoder().decode(DocumentMemory.self, from: data),
                    memory.note == nil else { continue }
            }
            defaults.removeObject(forKey: viewKey)
            defaults.removeObject(forKey: "page:" + old)
            defaults.removeObject(forKey: "reading:" + old)
        }
        defaults.set(order, forKey: key)
    }
}

extension Document {
    var memoryKey: String? {
        guard let file, !sample, !recovered else { return nil }
        return "document-v1:" + file.path
    }
    func recall() {
        guard let key = memoryKey, let data = UserDefaults.standard.data(forKey: key),
            let state = try? JSONDecoder().decode(DocumentMemory.self, from: data)
        else { return }
        state.apply(self)
    }
    func rememberReading() {
        guard let key = memoryKey, let file, let data = try? JSONEncoder().encode(DocumentMemory(self)) else { return }
        UserDefaults.standard.set(data, forKey: key)
        ReadingCache.record(file.path)
    }
}

extension Editor {
    func resumeCursor() {
        guard ready, resumePosition else { return }
        resumePosition = false
        let p = position
        js("resumeView(\(max(0,p.cursor)),\(p.source),\(p.preview),\(p.split),\(p.readingWidth ?? 0),\(p.writing ?? 0))")
    }
    func revealLine(_ line: Int) {
        guard ready else {
            pendingLine = line
            return
        }
        if kind == "md" {
            if isWriting {
                jump(line, select: false)
                return
            }
            if mode == 0 { chooseMode(1) }
            if mode == 1 { jump(line, select: false) }
            js("locateLine(\(line))")
        } else {
            jump(line)
        }
    }
    func restoreCompiledView(_ r: Reader) {
        if r.preview {
            pendingPDF?.apply(r)
            pendingPDF = nil
            if r.pins.cards.isEmpty { r.previewOwner?.restorePins() }
        }
        if let (page, clip) = pendingExcerpt, let target = r.current?.page(at: page) {
            pendingExcerpt = nil
            if let clip {
                let rect = clip.rect.intersection(target.bounds(for: .cropBox))
                if !rect.isEmpty {
                    r.show(target, rect)
                    return
                }
            }
            r.jumpToPage(page, flash: true)
        }
    }
}
