import AppKit
import PDFKit

struct EditorPosition: Codable {
    var cursor = 0
    var source: CGFloat = 0
    var preview: CGFloat = 0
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
    var previewFocused: Bool?
    var projectShown: Bool?
    var projectWidth: CGFloat?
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
        mode = e.modeBeforeComparison ?? e.mode
        paneMode = e.modeBeforeComparison == nil ? e.paneMode : e.mode
        previewFocused = e.previewHasFocus
        if e.kind == "tex" {
            projectShown = e.projectTreeVisible
            projectWidth = e.preferredTreeWidth
            texSplit =
                e.mode == 1 && e.split.bounds.width > 1
                ? e.web.frame.width / max(1, e.split.bounds.width - e.split.dividerThickness) : e.splitFraction
            if let r = e.reader, r.current != nil { pdf = ReaderMemory(r) } else { pdf = e.pendingPDF }
        }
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
        e.paneMode = paneMode
        if let linked, e.linked != linked { e.toggleLink() }
        if let z = sourceZoom { e.setSourceZoom(z) }
        if let z = previewZoom { e.setPreviewZoom(z) }
        if let mode { e.setMode(mode) }
        if let previewFocused { e.preferredPreview = previewFocused }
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
        guard let key = memoryKey, let data = try? JSONEncoder().encode(DocumentMemory(self)) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

extension Editor {
    func resumeCursor() {
        guard ready, resumePosition else { return }
        resumePosition = false
        let p = position
        js("resumeView(\(max(0,p.cursor)),\(p.source),\(p.preview),\(p.split),\(p.readingWidth ?? 0))")
    }
    func revealLine(_ line: Int) {
        guard ready else {
            pendingLine = line
            return
        }
        if kind == "md" {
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
