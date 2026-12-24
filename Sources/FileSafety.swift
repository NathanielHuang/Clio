import AppKit
import PDFKit

// Preserve text that is still in the inline field, including unsaved replacements.
// Gesture state such as an unfinished drag is deliberately not serialized.
struct InlineRecovery: Codable {
    let page: Int, box: CGRect, text: String, old: String
    let font: String, size: CGFloat, rgba: [CGFloat], align: Int
    let runs: [Int32], note: Int?, body: Bool, wraps: Bool
    var isParagraph: Bool? = nil
    var initialFont: String? = nil
    var initialSize: CGFloat? = nil
    var initialRgba: [CGFloat]? = nil
    var initialAlign: Int? = nil
    init?(_ reader: Reader) {
        guard reader.editing, let d = reader.editSession.draft, d.changed else { return nil }
        page = reader.index(d.page)
        box = d.box
        text = d.view.string
        old = d.initialText
        font = d.font.fontName
        size = d.font.pointSize
        let c = d.color.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        rgba = [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
        align = d.alignment.rawValue
        runs = d.runs.map(\.id)
        note = d.note.flatMap { target in d.page.annotations.firstIndex(where: { $0 === target }) }
        body = d.asBody
        wraps = d.wrapsToColumn
        isParagraph = d.paragraph != nil
        initialFont = d.initialFont.fontName
        initialSize = d.initialFont.pointSize
        let ic = d.initialColor.usingColorSpace(.sRGB) ?? NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)
        initialRgba = [ic.redComponent, ic.greenComponent, ic.blueComponent, ic.alphaComponent]
        initialAlign = d.initialAlignment.rawValue
    }
    func resume(_ r: Reader) {
        guard let p = r.current?.page(at: page), rgba.count == 4, r.canChange(page) else { return }
        let found = runs.compactMap { id in r.objects.first { $0.id == id } }
        let original = note.flatMap { p.annotations.indices.contains($0) ? p.annotations[$0] : nil }
        guard found.count == runs.count, note == nil || original != nil else { return }
        r.go(page)
        if !r.editing { r.toggleEditing() }
        let modFont = NSFont(name: font, size: size) ?? .systemFont(ofSize: size)
        let modColor = NSColor(srgbRed: rgba[0], green: rgba[1], blue: rgba[2], alpha: rgba[3])
        let modAlign = NSTextAlignment(rawValue: align) ?? .left
        let initFont = initialFont.flatMap { name in initialSize.flatMap { NSFont(name: name, size: $0) } } ?? modFont
        let initColor =
            initialRgba.flatMap { c in
                c.count == 4 ? NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: c[3]) : nil
            } ?? modColor
        let initAlign = initialAlign.flatMap(NSTextAlignment.init(rawValue:)) ?? modAlign
        let paragraph: PDFParagraph?
        if (isParagraph == true || found.count > 1), let seed = found.first,
            let engine = r.pageEngine(page)
        {
            paragraph = PDFParagraph(seed: seed, engine: engine, objects: r.objects, page: p)
        } else {
            paragraph = nil
        }
        let draft = InlineDraft(
            p, box, old, initFont, initColor,
            alignment: initAlign, runs: found, note: original,
            isNew: runs.isEmpty && note == nil, wrapsToColumn: wraps, paragraph: paragraph)
        draft.asBody = body
        draft.font = modFont
        draft.color = modColor
        draft.alignment = modAlign
        draft.view.alignment = modAlign
        draft.view.textColor = modColor
        draft.view.string = text
        draft.restoredChanges = true
        r.editSession.show(draft, at: nil)
    }
}

enum FileSafety {
    // Foundation can resolve /private/tmp to /tmp. Files and the bundle
    // can arrive with either spelling, including during a test or preview.
    private static let bundlePrefix = Bundle.main.bundleURL.path + "/"
    private static let resolvedPrefix = Bundle.main.bundleURL.normalized.path + "/"
    static func isBundled(_ url: URL) -> Bool {
        let path = url.path
        return path.hasPrefix(bundlePrefix) || path.hasPrefix(resolvedPrefix)
    }

    static func validateExport(_ options: PDFExportOptions, for document: PDFDocument, bytes: Data) throws {
        guard options.format == .pdf || document.allowsCopying else { throw TeXFailure("文档限制复制。") }
        guard !document.isEncrypted || options.format == .pdf && options.quality == .original
        else { throw TeXFailure("加密文档仅可导出原始PDF。") }
        if options.format == .pdf, options.quality != .original, PDFObjects(bytes, 0)?.editable != true {
            throw TeXFailure("这个PDF包含签名或无法安全压缩，请选择原始PDF。")
        }
    }
    static var pendingExports: Int { reserved.count }
    private(set) static var reserved = [URL]()
    static func reserve(_ target: URL) {
        reserved.append(target)
    }
    static func finish(_ target: URL) {
        reserved.removeAll { $0 == target }
    }
    // Encode outside the final destination and verify the file again on publication.
    static func publish(_ staged: URL, to target: URL, version: FileVersion?, opened: [Document]) throws {
        try check(target, opened: opened)
        guard version == FileVersion(target) else {
            throw TeXFailure("导出期间目标文件发生变化，请换一个文件名。")
        }
        if version == nil {
            try fm.moveItem(at: staged, to: target)
        } else {
            _ = try fm.replaceItemAt(target, withItemAt: staged)
        }
    }
    static func same(_ a: URL, _ b: URL) -> Bool {
        if a.normalized.path == b.normalized.path { return true }
        guard let x = try? a.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
            let y = try? b.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
        else { return false }
        return x.isEqual(y)
    }

    static func check(_ url: URL, opened: [Document], owner: Document? = nil) throws {
        let target = url.normalized
        if reserved.contains(where: { same($0, target) }) { throw TeXFailure("已有导出任务使用这个文件名。") }
        if fm.fileExists(atPath: target.path),
            (try target.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile != true
        { throw TeXFailure("请选择文件名，保留已有的文件夹。") }
        guard target.isFileURL, !isBundled(target),
            !target.pathComponents.contains(where: { $0.lowercased().hasSuffix(".app") })
        else { throw TeXFailure("请选择应用外的保存位置。") }
        if opened.contains(where: { d in
            d !== owner && (d.file.map { same($0, target) } ?? false)
        }) {
            throw TeXFailure("目标文件正在打开，请换一个文件名。")
        }
    }
}

// Save the uncommitted text separately. Only the recovery copy is rewritten,
// never the live PDF or its undo stack while the user is typing.
struct AnnotationRecovery: Codable {
    let page: Int, box: CGRect, type: String, text: String, original: String

    init?(_ reader: Reader) {
        guard reader.annotationPopover.isShown,
            let editor = reader.annotationPopover.contentViewController as? AnnotationEditorPopover,
            let contents = editor.pendingText, let mark = reader.editingAnnotation,
            let owner = mark.page, owner.document === reader.current
        else { return nil }
        page = reader.index(owner)
        original = mark.contents ?? ""
        box = mark.bounds
        type = (mark.type ?? "").replacingOccurrences(of: "/", with: "")
        text = contents
    }

    private func locate(in pdf: PDFDocument, contents: String) -> PDFAnnotation? {
        guard (0..<pdf.pageCount).contains(page), let p = pdf.page(at: page) else { return nil }
        let matches = p.annotations.filter { mark in
            guard mark.type?.replacingOccurrences(of: "/", with: "") == type,
                SourceFile.same(mark.contents ?? "", contents) else { return false }
            let rect = mark.bounds
            // PDFKit reopens a 14pt sticky note as 24pt, preserving its top-left
            // anchor. Popups may also change the annotation array order.
            guard abs(rect.minX - box.minX) < 0.1, abs(rect.maxY - box.maxY) < 0.1 else { return false }
            return type == "Text" || (abs(rect.maxX - box.maxX) < 0.1 && abs(rect.minY - box.minY) < 0.1)
        }
        return matches.count == 1 ? matches.first : nil
    }

    func restoring(in data: Data) throws -> Data {
        let failure = TeXFailure("无法唯一定位待恢复的批注，已保留恢复草稿。")
        guard let pdf = PDFDocument(data: data), let mark = locate(in: pdf, contents: original)
        else { throw failure }
        mark.contents = text
        guard let updated = pdf.dataRepresentation(), let check = PDFDocument(data: updated),
            locate(in: check, contents: text) != nil else { throw failure }
        return updated
    }
}

// Recovery packages are local drafts. A recovered document has no write-through
// URL, so a changed original always survives recovery.
struct Draft: Codable {
    let title: String, kind: String
    let path: String?
    let content: Data
    let bom: Bool
    let newline: String
    var inline: InlineRecovery? = nil
    var annotation: AnnotationRecovery? = nil
    func restoredContent() throws -> Data {
        try annotation?.restoring(in: content) ?? content
    }
    static let queue = DispatchQueue(label: "clio.recovery", qos: .utility)
    static var directory: URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "Clio")
            .appendingPathComponent("Recovery", isDirectory: true)
    }

    func write(_ url: URL) throws {
        try fm.createDirectory(
            at: url.folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(self).write(to: url, options: .atomic)
    }
    static func recover(in desk: Desk) {
        guard let list = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        var pendingInline = [(Reader, InlineRecovery)]()
        for url in list where url.ext == "draft" {
            do {
                let item = try PropertyListDecoder().decode(Self.self, from: Data(contentsOf: url))
                switch confirm(
                    "恢复“\(item.title)”的未保存内容？", item.path ?? "未命名文档",
                    buttons: ["打开副本", "稍后", "丢弃草稿"])
                {
                case 0:
                    let name = item.title.hasPrefix("恢复-") ? item.title : "恢复-" + item.title
                    let d = try Document(desk, nil, kind: item.kind, title: name, recovery: item)
                    d.draftURL = url
                    desk.activate(d)
                    if let r = d.reader, let inline = item.inline { pendingInline.append((r, inline)) }
                    d.touch()
                case 2: try fm.removeItem(at: url)
                default: continue
                }
            } catch { pretty(error) }
        }
        for (r, inline) in pendingInline {
            if let doc = r.owner { desk.activate(doc) }
            inline.resume(r)
        }
    }
}

extension Document {
    func queueDraft() {
        guard dirty else {
            clearDraft()
            return
        }
        guard draftTask == nil else { return }
        let task = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.draftTask = nil
            self.checkpoint()
        }
        draftTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: task)
    }
    func checkpoint() {
        guard dirty else { return }
        let url = draftURL
        let name = title
        let type = kind
        let original = file?.path
        let inline = reader.flatMap(InlineRecovery.init)
        let annotation = reader.flatMap(AnnotationRecovery.init)
        let text = editor?.text
        let pdf = reader?.drawing
        let marker = bom
        let ending = newline
        // Coalesce queued recovery writes when a large document is edited
        // faster than it can be serialized. An active write can finish safely.
        draftWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            do {
                try Draft(
                    title: name, kind: type, path: original,
                    content: try pdf?.encoded() ?? Data((text ?? "").utf8), bom: marker, newline: ending,
                    inline: inline, annotation: annotation
                ).write(url)
            } catch {
                DispatchQueue.main.async {
                    guard let self, !self.draftFailed else { return }
                    self.draftFailed = true
                    alert("无法自动保存恢复草稿", error.localizedDescription)
                }
            }
        }
        draftWrite = work
        Draft.queue.async(execute: work)
    }
    func clearDraft() {
        draftWrite?.cancel()
        draftWrite = nil
        draftTask?.cancel()
        draftTask = nil
        let url = draftURL
        Draft.queue.async { if fm.fileExists(atPath: url.path) { try? fm.removeItem(at: url) } }
    }
}
