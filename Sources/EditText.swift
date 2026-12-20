import AppKit
import PDFKit

final class InlineMathAttachment: NSTextAttachment {
    let atom: PageLayout.InlineAtom
    let preview: NSImage?

    init(atom: PageLayout.InlineAtom, cgImage: CGImage?, scale: CGFloat) {
        self.atom = atom
        if let cgImage {
            self.preview = NSImage(
                cgImage: cgImage,
                size: NSSize(width: atom.bounds.width, height: atom.bounds.height))
        } else {
            self.preview = nil
        }
        super.init(data: nil, ofType: nil)
        self.image = preview
        updateBounds(forScale: scale)
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateBounds(forScale scale: CGFloat) {
        let s = max(0.1, scale)
        bounds = CGRect(
            x: 0, y: -atom.descent * s,
            width: max(2, atom.advance * s),
            height: max(2, (atom.ascent + atom.descent) * s))
    }
}

final class EdgeResizeHandle: NSView {
    weak var session: EditSession?
    let isRight: Bool
    private var startWindowX: CGFloat = 0
    private var startWidth: CGFloat = 0

    init(session: EditSession, isRight: Bool) {
        self.session = session
        self.isRight = isRight
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .resizeLeftRight)
    }

    override func mouseDown(with event: NSEvent) {
        guard let d = session?.draft else { return }
        startWindowX = event.locationInWindow.x
        startWidth = d.customWidth ?? d.paragraph?.width ?? d.box.width
    }

    override func mouseDragged(with event: NSEvent) {
        guard let session, let d = session.draft, let paragraph = d.paragraph else { return }
        let scale = max(0.1, session.reader.pdf.scaleFactor)
        let dx = (event.locationInWindow.x - startWindowX) / scale
        let nextW = paragraph.clampedWidth(startWidth + (isRight ? dx : -dx))
        d.customWidth = nextW
        d.restoredChanges = true
        session.layoutText(d)
        session.reader.overlay.needsDisplay = true
        session.reader.changed?()
    }

    override func mouseUp(with event: NSEvent) {
        guard let session, let d = session.draft else { return }
        session.reader.window?.makeFirstResponder(d.view)
    }
}

final class InlineField: NSTextView {
    weak var session: EditSession?
    private let changes = UndoManager()
    override var undoManager: UndoManager? { changes }

    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), let session {
            switch event.keyCode {
            case 53:
                session.stopTyping()
                return
            case 36, 76:
                if event.modifierFlags.contains(.shift) || event.modifierFlags.contains(.option) {
                    insertNewline(nil)
                } else {
                    _ = session.commitText()
                }
                return
            default: break
            }
        }
        super.keyDown(with: event)
    }
}

private let pdfFreeTextInset: CGFloat = 2

private func defaultTextFont(size: CGFloat = 14) -> NSFont {
    NSFont(name: "PingFangSC-Regular", size: size)
        ?? NSFont(name: "Helvetica", size: size)
        ?? .systemFont(ofSize: size)
}

private func fontDisplayName(_ font: NSFont) -> String {
    let family = font.familyName ?? ""
    switch family {
    case "FandolSong": return "Fandol宋体"
    case "FandolHei": return "Fandol黑体"
    case "FandolKai": return "Fandol楷体"
    case "FandolFang": return "Fandol仿宋"
    case "PingFang SC": return "苹方"
    case "Songti SC": return "宋体"
    case "Heiti SC": return "黑体"
    case "Kaiti SC": return "楷体"
    case "STFangsong": return "仿宋"
    default:
        if family.isEmpty || family.hasPrefix(".") { return "系统字体" }
        return String(family.prefix(16))
    }
}

private func resolvedLineAscent(for font: NSFont, text: String) -> CGFloat {
    let firstLine =
        text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
    let sample = firstLine.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "中H" : firstLine
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: sample, attributes: [.font: font]))
    var asc: CGFloat = 0
    var desc: CGFloat = 0
    var lead: CGFloat = 0
    _ = CTLineGetTypographicBounds(line, &asc, &desc, &lead)
    return max(font.ascender, asc)
}

private func measureTextHeight(_ text: String, font: NSFont, width: CGFloat, alignment: NSTextAlignment)
    -> CGFloat
{
    let lm = NSLayoutManager()
    let minH = lm.defaultLineHeight(for: font)
    if text.isEmpty { return minH }
    let paragraph = NSMutableParagraphStyle()
    paragraph.alignment = alignment
    let attr = NSAttributedString(
        string: text, attributes: [.font: font, .paragraphStyle: paragraph])
    let storage = NSTextStorage(attributedString: attr)
    let container = NSTextContainer(size: NSSize(width: max(1, width), height: 100_000))
    container.lineFragmentPadding = 0
    lm.addTextContainer(container)
    storage.addLayoutManager(lm)
    lm.ensureLayout(for: container)
    let setter = CTFramesetterCreateWithAttributedString(attr)
    let fit = CTFramesetterSuggestFrameSizeWithConstraints(
        setter, CFRange(), nil, CGSize(width: max(1, width), height: 100_000), nil)
    return max(minH, max(lm.usedRect(for: container).height, fit.height))
}

final class InlineDraft {
    let scroll = NSScrollView()
    let view = InlineField(frame: .zero)
    let page: PDFPage
    var asBody = false
    let runs: [PDFObjects.Item]
    let note: PDFAnnotation?
    let box: CGRect
    let initialText: String
    let initialFont: NSFont
    let initialColor: NSColor
    let initialAlignment: NSTextAlignment
    let isNew: Bool
    let wrapsToColumn: Bool
    let paragraph: PDFParagraph?
    var font: NSFont
    var color: NSColor
    var alignment: NSTextAlignment
    let substituted: Bool
    var lastScale: CGFloat = 0
    var stylesEdited = false
    var customWidth: CGFloat?
    var backdropImage: CGImage?
    var backdropRect: CGRect = .null
    var backdropScale: CGFloat = 0
    var lastReflowPlan: ReflowPlan?
    var leftGrip: EdgeResizeHandle?
    var rightGrip: EdgeResizeHandle?
    private var atomImages = [Int: CGImage]()
    var restoredChanges = false
    var isTransparentBody: Bool { !runs.isEmpty }

    func activeAtomIDs() -> [Int] {
        guard let storage = view.textStorage, storage.length > 0 else { return [] }
        var ids = [Int]()
        storage.enumerateAttribute(
            .attachment, in: NSRange(location: 0, length: storage.length)
        ) { value, _, _ in
            if let att = value as? InlineMathAttachment { ids.append(att.atom.id) }
        }
        return ids
    }

    func setAtomImages(_ images: [Int: CGImage]) {
        atomImages = images
    }

    func ensureBackdrop(engine: PDFObjects, scale: CGFloat) {
        guard isTransparentBody else { return }
        let backing = max(2.0, scale * 2.0)
        if backdropImage != nil && abs(backdropScale - backing) < 0.25 { return }
        let crop = page.bounds(for: .cropBox)
        let targetRect: CGRect
        let hideIDs: Set<Int32>
        if let paragraph {
            targetRect = paragraph.originalBounds.insetBy(dx: -1.5, dy: -1.5).intersection(crop)
            hideIDs = paragraph.allRunIDs
        } else {
            let union = runs.dropFirst().reduce(runs[0].rect) { $0.union($1.rect) }
            targetRect = union.insetBy(dx: -1.5, dy: -1.5).intersection(crop)
            hideIDs = Set(runs.map(\.id))
        }
        guard !targetRect.isNull, !targetRect.isEmpty else { return }
        backdropImage = engine.renderRegion(targetRect, cropBox: crop, scale: backing, hiding: hideIDs)
        backdropRect = targetRect
        backdropScale = backing
    }

    func paragraphLayout(pageLayout: PageLayout? = nil, mode: ReflowMode = .fixed) -> PDFParagraph.Layout? {
        guard paragraph != nil else { return nil }
        let plan = reflowPlan(pageLayout: pageLayout, mode: mode)
        return plan?.editedLayout
    }

    func reflowPlan(pageLayout: PageLayout?, mode: ReflowMode) -> ReflowPlan? {
        guard let paragraph else { return nil }
        let content = view.string
        let rich = pdfAttributedString()
        let sameStyle = font == initialFont && alignment == initialAlignment && customWidth == nil
        let plan = PDFReflow.plan(
            paragraph: paragraph,
            text: content,
            font: font,
            color: color,
            alignment: alignment,
            richAttributes: rich,
            useCalibratedKern: sameStyle,
            orderedAtomIDs: activeAtomIDs(),
            pageLayout: pageLayout,
            mode: mode,
            customWidth: customWidth)
        lastReflowPlan = plan
        return plan
    }

    func pdfAttributedString() -> NSAttributedString? {
        guard let paragraph, view.isRichText, lastScale > 0,
            let storage = view.textStorage, storage.length > 0,
            paragraph.hasMixedStyles || stylesEdited
        else { return nil }
        let out = NSMutableAttributedString(string: storage.string)
        let full = NSRange(location: 0, length: storage.length)
        storage.enumerateAttributes(in: full) { attrs, range, _ in
            var pdfAttrs: [NSAttributedString.Key: Any] = [.ligature: 0]
            if let f = attrs[.font] as? NSFont {
                pdfAttrs[.font] = NSFontManager.shared.convert(f, toSize: max(3, f.pointSize / lastScale))
            } else {
                pdfAttrs[.font] = font
            }
            pdfAttrs[.foregroundColor] = attrs[.foregroundColor] ?? color
            if let off = attrs[.baselineOffset] as? CGFloat, abs(off) > 0.1 {
                pdfAttrs[.baselineOffset] = off / lastScale
            }
            out.addAttributes(pdfAttrs, range: range)
        }
        return out
    }

    var changed: Bool {
        if restoredChanges || stylesEdited || customWidth != nil { return true }
        if initialText.isEmpty && view.string.isEmpty { return false }
        return view.string != initialText || font != initialFont || color != initialColor
            || alignment != initialAlignment
    }

    init(
        _ page: PDFPage, _ box: CGRect, _ text: String, _ font: NSFont, _ color: NSColor,
        alignment: NSTextAlignment = .left,
        runs: [PDFObjects.Item] = [], note: PDFAnnotation? = nil, substituted: Bool = false,
        isNew: Bool = false, wrapsToColumn: Bool = false, paragraph: PDFParagraph? = nil
    ) {
        self.page = page
        self.box = box
        self.runs = runs
        asBody = !runs.isEmpty
        self.note = note
        self.substituted = substituted
        self.isNew = isNew
        self.wrapsToColumn = wrapsToColumn
        self.paragraph = paragraph
        self.font = font
        self.color = color
        self.alignment = alignment
        initialText = text
        initialFont = font
        initialColor = color
        initialAlignment = alignment
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.wantsLayer = true
        if !runs.isEmpty {
            // True transparent in-place editing: backdropImage hides original glyphs cleanly.
            scroll.drawsBackground = false
            scroll.backgroundColor = .clear
            scroll.layer?.borderWidth = 0
            scroll.layer?.cornerRadius = 0
            view.drawsBackground = false
            view.backgroundColor = .clear
        } else {
            scroll.drawsBackground = true
            scroll.layer?.cornerRadius = 4
            scroll.layer?.borderWidth = 1.2
            scroll.layer?.borderColor = teal.withAlphaComponent(0.75).cgColor
            let lightInk = color.usingColorSpace(.deviceGray)?.whiteComponent ?? 0
            scroll.backgroundColor = lightInk > 0.72 ? NSColor(white: 0.17, alpha: 0.96) : NSColor.white.withAlphaComponent(0.96)
            view.drawsBackground = true
            view.backgroundColor = scroll.backgroundColor
        }
        view.insertionPointColor = teal
        view.isRichText = paragraph != nil
        view.allowsUndo = true
        view.usesFindBar = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isEditable = true
        view.isSelectable = true
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: 100_000, height: 1_000_000)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.lineFragmentPadding = 0
        view.textContainerInset = !runs.isEmpty ? .zero : NSSize(width: 4, height: 3)
        view.setAccessibilityLabel("编辑PDF文字")
        view.string = text
        view.textColor = color
        view.alignment = alignment
        scroll.documentView = view
    }

    func activeWidth() -> CGFloat {
        if let paragraph { return customWidth ?? paragraph.width }
        return box.width
    }

    func textBounds(pageLayout: PageLayout? = nil, mode: ReflowMode = .fixed) -> CGRect {
        let area = page.bounds(for: .cropBox)
        let size = font.pointSize
        let pad = isTransparentBody ? 0 : pdfFreeTextInset * 2
        if let paragraph, let plan = reflowPlan(pageLayout: pageLayout, mode: mode) {
            let layout = plan.editedLayout
            let w = activeWidth()
            let top = min(
                area.maxY,
                paragraph.baseline + resolvedLineAscent(for: font, text: view.string))
            let minH = max(box.height, paragraph.leading * CGFloat(max(1, paragraph.lineCount)))
            let maxH = max(minH, top - max(area.minY + 4, plan.effectiveBottomLimit))
            let height = min(maxH, max(paragraph.leading, layout.height))
            return CGRect(x: paragraph.left, y: top - height, width: w, height: height)
        }
        let rawLines = view.string.split(separator: "\n", omittingEmptySubsequences: false)
        let maxLineW = rawLines.reduce(CGFloat(0)) { best, line in
            max(best, (String(line) as NSString).size(withAttributes: [.font: font]).width)
        }
        let neededW = ceil(maxLineW + pad + 2)
        let minSingleW = ceil(size * 1.4 + pad)
        let maxAvailW: CGFloat
        switch alignment {
        case .center:
            maxAvailW = max(minSingleW, area.width - 4)
        case .right:
            maxAvailW = max(minSingleW, min(area.maxX - 2, box.maxX) - (area.minX + 2))
        default:
            maxAvailW = max(minSingleW, area.maxX - max(area.minX + 2, box.minX) - 2)
        }
        if note?.type == "Text" {
            let width = min(max(minSingleW, area.width - 4), max(minSingleW, 220))
            let x = max(area.minX + 2, min(box.minX, area.maxX - width - 2))
            let textH = measureTextHeight(view.string, font: font, width: max(1, width - pad), alignment: alignment)
            let height = ceil(textH + pad)
            let top = min(area.maxY - 2, max(area.minY + height + 2, box.maxY))
            return CGRect(x: x, y: top - height, width: width, height: height)
        }
        let width: CGFloat
        if paragraph != nil {
            width = min(maxAvailW, activeWidth())
        } else if !runs.isEmpty {
            width = min(maxAvailW, max(box.width, neededW))
        } else if view.string.isEmpty {
            width = min(maxAvailW, max(72, ceil(size * 4.5)))
        } else if wrapsToColumn || note?.type == "FreeText" {
            if !view.string.contains("\n") && neededW < box.width {
                width = min(maxAvailW, max(minSingleW, neededW))
            } else {
                width = min(area.width - 4, max(minSingleW, box.width))
            }
        } else {
            let column = min(maxAvailW, max(12 * size, area.width * 0.56))
            width = min(column, max(minSingleW, neededW))
        }
        let x: CGFloat
        switch alignment {
        case .center:
            x = max(area.minX + 2, min(box.midX - width / 2, area.maxX - width - 2))
        case .right:
            x = max(area.minX + 2, min(box.maxX - width, area.maxX - width - 2))
        default:
            x = max(area.minX + 2, min(box.minX, area.maxX - width - 2))
        }
        let textH = measureTextHeight(view.string, font: font, width: max(1, width - pad), alignment: alignment)
        let height = ceil(textH + pad)
        let offset =
            runs.isEmpty || font == initialFont
            ? 0
            : resolvedLineAscent(for: font, text: view.string)
                - resolvedLineAscent(for: initialFont, text: initialText)
        let top = min(area.maxY - 2, box.maxY + offset)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }

    func atomImage(for id: Int) -> CGImage? { atomImages[id] }
}

extension EditSession {
    func addText(_ page: PDFPage, _ point: CGPoint) {
        let area = page.bounds(for: .cropBox)
        let font = insertionFont ?? defaultTextFont()
        let height = ceil(
            NSLayoutManager().defaultLineHeight(for: font)
                + pdfFreeTextInset * 2)
        let x = max(area.minX + 2, min(point.x, area.maxX - 2))
        let y = max(area.minY + 2, min(point.y - height / 2, area.maxY - height - 2))
        let d = InlineDraft(
            page, CGRect(x: x, y: y, width: 0, height: height), "", font,
            textColor, alignment: insertionAlignment, isNew: true)
        d.asBody = insertAsBody
        show(d, at: nil)
    }

    private func rememberInsertionStyle(_ d: InlineDraft) {
        guard d.isNew else { return }
        insertionFont = d.font
        insertionAlignment = d.alignment
        textColor = d.color
        insertAsBody = d.asBody
        reader.updateTools()
    }

    func textWarning(_ message: String) {
        reader.objectTitle.stringValue = message
        reader.objectTitle.textColor = amberInk
        reader.objectTitle.toolTip = message
        reader.showEditShortcut(false)
        if let draft { reader.window?.makeFirstResponder(draft.view) }
        NSSound.beep()
    }

    func beginText(click: CGPoint? = nil, asParagraph: Bool = true) {
        guard let s = reader.selected, draft == nil else { return }
        if parts.count == 1, let note = s.note, note.type == "FreeText" || note.type == "Text" {
            let noteFont = note.font ?? defaultTextFont(size: 13)
            let contents = note.contents ?? ""
            let singleLineH = measureTextHeight("A", font: noteFont, width: 1000, alignment: note.alignment)
            let maxLineW = contents.split(separator: "\n", omittingEmptySubsequences: false).reduce(CGFloat(0))
            { best, line in
                max(best, (String(line) as NSString).size(withAttributes: [.font: noteFont]).width)
            }
            let wraps =
                note.bounds.height > singleLineH * 1.6
                && maxLineW > note.bounds.width - pdfFreeTextInset * 2
            show(
                InlineDraft(
                    s.page, note.bounds, contents, noteFont,
                    note.fontColor ?? paperInk, alignment: note.alignment, note: note,
                    wrapsToColumn: wraps), at: click)
            return
        }
        guard let seed = s.primaryItem, seed.kind == 1,
            let engine = reader.pageEngine(reader.index(s.page))
        else { return }
        if asParagraph, let layout = pageLayout(for: s.page),
            let block = (s.blockID.flatMap { layout.blocks.indices.contains($0) ? layout.blocks[$0] : nil })
                ?? layout.block(forRun: seed.id),
            block.isTextEditable,
            let para = PDFParagraph(block: block, layout: layout, engine: engine, objects: reader.objects, page: s.page)
        {
            let (font, exact) = para.face.resolveFont(
                for: para.text, embeddedData: engine.fontData(seed),
                preferredCJK: para.cjkFont, preferredLatin: para.latinFont)
            let top = para.baseline + resolvedLineAscent(for: font, text: para.text)
            let box = CGRect(
                x: para.left, y: para.originalBounds.minY,
                width: para.width, height: max(para.leading, top - para.originalBounds.minY))
            let centered =
                para.lineCount == 1
                && abs(box.midX - s.page.bounds(for: .cropBox).midX) < para.face.size * 0.4
            let align: NSTextAlignment = para.isJustified ? .justified : (centered ? .center : .left)
            let draft = InlineDraft(
                s.page, box, para.text, font, para.ink, alignment: align,
                runs: block.allItems, substituted: !exact, wrapsToColumn: true, paragraph: para)
            // Render crisp Retina transparent previews for protected inline math atoms.
            if !para.inlineAtoms.isEmpty {
                let crop = s.page.bounds(for: .cropBox)
                let atomScale = max(2.0, reader.pdf.scaleFactor * 2.0)
                var images = [Int: CGImage]()
                for atom in para.inlineAtoms {
                    if let cg = engine.renderOnly(
                        Set(atom.runs.map(\.id)), in: atom.bounds.insetBy(dx: -0.5, dy: -0.5),
                        cropBox: crop, scale: atomScale)
                    {
                        images[atom.id] = cg
                    }
                }
                draft.setAtomImages(images)
            }
            draft.ensureBackdrop(engine: engine, scale: reader.pdf.scaleFactor)
            show(draft, at: click)
            return
        }
        guard parts.count == 1 else {
            textWarning("请双击要编辑的段落")
            return
        }
        let content = engine.text(seed).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, let format = engine.format(seed) else {
            textWarning("无法读取这段文字，可以添加文本框")
            return
        }
        guard format.horizontal, s.page.rotation % 360 == 0 else {
            textWarning("请先将文字转为水平再编辑")
            return
        }
        let (font, exact) = format.resolveFont(for: content, embeddedData: engine.fontData(seed))
        let rect = seed.rect
        let crop = s.page.bounds(for: .cropBox)
        let hasNeighbors = reader.objects.contains { part in
            part.kind == 1 && part.id != seed.id && part.rect.minY < rect.midY && part.rect.maxY > rect.midY
        }
        var alignment: NSTextAlignment = .left
        if !hasNeighbors && abs(rect.midX - crop.midX) < max(3, format.size * 0.4)
            && rect.width < crop.width * 0.8
        {
            alignment = .center
        }
        let top = format.matrix.ty + resolvedLineAscent(for: font, text: content)
        let x = format.matrix.tx
        let width = max(8, ceil(rect.maxX - x + 1))
        let height = ceil(
            max(NSLayoutManager().defaultLineHeight(for: font), top - rect.minY))
        let box = CGRect(x: x, y: top - height, width: width, height: height)
        let singleDraft = InlineDraft(
            s.page, box, content, font, engine.ink(seed) ?? paperInk,
            alignment: alignment, runs: [seed], substituted: !exact)
        singleDraft.ensureBackdrop(engine: engine, scale: reader.pdf.scaleFactor)
        show(singleDraft, at: click)
    }

    func show(_ d: InlineDraft, at click: CGPoint?) {
        resetGesture()
        hoveredBlock = nil
        draft = d
        d.view.session = self
        d.view.delegate = self
        reader.scrollHost.addSubview(d.scroll)
        if d.paragraph != nil {
            let lg = EdgeResizeHandle(session: self, isRight: false)
            let rg = EdgeResizeHandle(session: self, isRight: true)
            d.leftGrip = lg
            d.rightGrip = rg
            reader.scrollHost.addSubview(lg)
            reader.scrollHost.addSubview(rg)
        }
        if !d.isTransparentBody {
            reader.effectiveAppearance.performAsCurrentDrawingAppearance {
                d.scroll.layer?.borderColor = teal.withAlphaComponent(0.75).cgColor
            }
        }
        reader.updateTools()
        layoutText(d)
        reader.overlay.needsDisplay = true
        reader.window?.makeFirstResponder(d.view)
        if let click {
            let point = d.view.convert(click, from: reader.pdf)
            let index = d.view.characterIndexForInsertion(at: point)
            d.view.setSelectedRange(
                NSRange(location: min(index, (d.view.string as NSString).length), length: 0))
        } else {
            d.view.selectAll(nil)
        }
        positionLocalFormatBar()
    }

    func layoutText(_ d: InlineDraft) {
        let r = reader
        guard r.current === d.page.document, r.pdf.scaleFactor.isFinite, r.pdf.scaleFactor > 0 else { return }
        let scale = r.pdf.scaleFactor
        if let engine = r.pageEngine(r.index(d.page)), d.isTransparentBody {
            d.ensureBackdrop(engine: engine, scale: scale)
        }
        if d.lastScale != scale {
            let prevScale = d.lastScale
            let initialLoad = prevScale == 0
            d.lastScale = scale
            if let paragraph = d.paragraph, initialLoad, d.view.string == d.initialText {
                let scaled = paragraph.originalAttributes(font: d.font, scale: scale)
                for span in paragraph.atomSpans where NSMaxRange(span.range) <= scaled.length {
                    let att = InlineMathAttachment(
                        atom: span.atom, cgImage: d.atomImage(for: span.atom.id), scale: scale)
                    scaled.addAttribute(.attachment, value: att, range: span.range)
                }
                if abs(paragraph.calibratedKern) > 0.01 {
                    scaled.addAttribute(
                        .kern, value: paragraph.calibratedKern * scale,
                        range: NSRange(location: 0, length: scaled.length))
                }
                d.view.textStorage?.setAttributedString(scaled)
                let style = paragraph.style(d.font, scale: scale, alignment: d.alignment)
                d.view.defaultParagraphStyle = style
                d.view.textStorage?.addAttribute(
                    .paragraphStyle, value: style, range: NSRange(location: 0, length: scaled.length))
                d.view.typingAttributes[.paragraphStyle] = style
                d.view.typingAttributes[.font] = NSFontManager.shared.convert(
                    d.font, toSize: max(5, d.font.pointSize * scale))
                d.view.typingAttributes[.foregroundColor] = d.color
            } else if let paragraph = d.paragraph, !initialLoad, prevScale > 0,
                let storage = d.view.textStorage
            {
                let ratio = scale / prevScale
                let full = NSRange(location: 0, length: storage.length)
                storage.beginEditing()
                storage.enumerateAttributes(in: full) { attrs, range, _ in
                    if let f = attrs[.font] as? NSFont {
                        storage.addAttribute(
                            .font, value: NSFontManager.shared.convert(f, toSize: max(3, f.pointSize * ratio)),
                            range: range)
                    }
                    if let off = attrs[.baselineOffset] as? CGFloat, abs(off) > 0.01 {
                        storage.addAttribute(.baselineOffset, value: off * ratio, range: range)
                    }
                    if let kern = attrs[.kern] as? CGFloat, abs(kern) > 0.005 {
                        storage.addAttribute(.kern, value: kern * ratio, range: range)
                    }
                    if let att = attrs[.attachment] as? InlineMathAttachment {
                        att.updateBounds(forScale: scale)
                    }
                }
                let style = paragraph.style(d.font, scale: scale, alignment: d.alignment)
                storage.addAttribute(.paragraphStyle, value: style, range: full)
                storage.endEditing()
                d.view.defaultParagraphStyle = style
                d.view.typingAttributes[.paragraphStyle] = style
            } else {
                d.view.font = NSFontManager.shared.convert(d.font, toSize: max(5, d.font.pointSize * scale))
                d.view.textColor = d.color
                if let paragraph = d.paragraph {
                    let style = paragraph.style(d.font, scale: scale, alignment: d.alignment)
                    d.view.defaultParagraphStyle = style
                    d.view.textStorage?.addAttribute(
                        .paragraphStyle, value: style,
                        range: NSRange(location: 0, length: d.view.string.utf16.count))
                    d.view.typingAttributes[.paragraphStyle] = style
                }
            }
        }
        let pdfPad = d.isTransparentBody ? 0 : pdfFreeTextInset * scale
        let extraX = d.isTransparentBody ? 0 : max(2, ceil(4 - pdfPad))
        let extraY = d.isTransparentBody ? 0 : max(2, ceil(3 - pdfPad))
        let padX = pdfPad + extraX
        let padY = pdfPad + extraY
        if d.view.textContainerInset != NSSize(width: padX, height: padY) {
            d.view.textContainerInset = NSSize(width: padX, height: padY)
        }
        let layout = pageLayout(for: d.page)
        let box = d.textBounds(pageLayout: layout, mode: reflowMode)
        let visibleBox = box.intersection(d.page.bounds(for: .cropBox))
        let screen = r.pdf.convert(visibleBox.isEmpty ? box : visibleBox, from: d.page)
        let bounds = r.scrollHost.bounds
        let width = max(24, min(bounds.width - 8, screen.width + extraX * 2))
        let height = max(18, min(max(32, bounds.height * 0.78), screen.height + extraY * 2))
        let left = max(4, min(bounds.maxX - 4 - width, screen.minX - extraX))
        var top = min(bounds.maxY - 4, max(height + 4, screen.maxY + extraY))
        // Snap line 0 baseline precisely to the original PDF baseline to minimize entry jump.
        if let paragraph = d.paragraph, let lm = d.view.layoutManager,
            let container = d.view.textContainer, d.view.string.utf16.count > 0
        {
            d.view.setFrameSize(NSSize(width: width, height: max(height, d.view.frame.height)))
            container.containerSize = NSSize(width: max(1, width - padX * 2), height: 100_000)
            lm.ensureLayout(for: container)
            if lm.numberOfGlyphs > 0 {
                let frag = lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                let glyphLoc = lm.location(forGlyphAt: 0)
                let baselineFromTop = padY + frag.minY + glyphLoc.y
                let targetBaselineY = r.pdf.convert(
                    CGPoint(x: paragraph.left, y: paragraph.baseline), from: d.page).y
                top = min(bounds.maxY - 2, max(height + 2, targetBaselineY + baselineFromTop))
            }
        }
        let frame = CGRect(x: left, y: top - height, width: width, height: height).integral
        if d.scroll.frame != frame {
            d.scroll.frame = frame
            d.view.minSize = NSSize(width: 1, height: frame.height)
            d.view.setFrameSize(NSSize(width: frame.width, height: max(d.view.frame.height, frame.height)))
        }
        if let lg = d.leftGrip, let rg = d.rightGrip {
            lg.frame = CGRect(x: frame.minX - 6, y: frame.minY, width: 10, height: frame.height)
            rg.frame = CGRect(x: frame.maxX - 4, y: frame.minY, width: 10, height: frame.height)
        }
        r.overlay.needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard let d = draft else { return }
        if d.paragraph != nil && !d.stylesEdited && d.view.isRichText {
            // Preserve script-matched fonts automatically for newly inserted text.
            if let storage = d.view.textStorage, d.lastScale > 0 {
                let sel = d.view.selectedRange()
                if sel.location > 0 && sel.location <= storage.length {
                    let prev = max(0, sel.location - 1)
                    let r = (storage.string as NSString).rangeOfComposedCharacterSequence(at: prev)
                    if r.length > 0 && NSMaxRange(r) <= storage.length,
                        let para = d.paragraph
                    {
                        let sub = NSMutableAttributedString(attributedString: storage.attributedSubstring(from: r))
                        FontScripts.applyScriptFonts(
                            to: sub,
                            preferredCJK: para.cjkFont.map {
                                NSFontManager.shared.convert($0, toSize: max(5, $0.pointSize * d.lastScale))
                            },
                            preferredLatin: para.latinFont.map {
                                NSFontManager.shared.convert($0, toSize: max(5, $0.pointSize * d.lastScale))
                            },
                            defaultFont: NSFontManager.shared.convert(
                                d.font, toSize: max(5, d.font.pointSize * d.lastScale)))
                        if let newFont = sub.attribute(.font, at: 0, effectiveRange: nil) as? NSFont {
                            storage.addAttribute(.font, value: newFont, range: r)
                        }
                    }
                }
            }
        }
        layoutText(d)
        reader.hint()
        reader.changed?()
    }

    func fitParagraph() {
        guard let d = draft, let paragraph = d.paragraph else { return }
        let manager = NSFontManager.shared
        let value = d.view.string
        let baseSize = max(1, d.font.pointSize)
        let rich = (paragraph.hasMixedStyles || d.stylesEdited) ? d.pdfAttributedString() : nil
        func scaledRich(_ ratio: CGFloat) -> NSAttributedString? {
            guard let rich else { return nil }
            let out = NSMutableAttributedString(attributedString: rich)
            let full = NSRange(location: 0, length: out.length)
            out.enumerateAttributes(in: full) { attrs, range, _ in
                if let f = attrs[.font] as? NSFont {
                    out.addAttribute(
                        .font, value: manager.convert(f, toSize: max(3, f.pointSize * ratio)), range: range)
                }
                if let off = attrs[.baselineOffset] as? CGFloat, abs(off) > 0.01 {
                    out.addAttribute(.baselineOffset, value: off * ratio, range: range)
                }
            }
            return out
        }
        let layout = pageLayout(for: d.page)
        let atomIDs = d.activeAtomIDs()
        var lo = 12
        var hi = Int(d.font.pointSize * 4)
        var result: NSFont?
        while lo <= hi {
            let mid = (lo + hi) / 2
            let font = manager.convert(d.font, toSize: CGFloat(mid) / 4)
            let ratio = font.pointSize / baseSize
            if PDFReflow.plan(
                paragraph: paragraph, text: value, font: font, color: d.color, alignment: d.alignment,
                richAttributes: scaledRich(ratio), useCalibratedKern: false, orderedAtomIDs: atomIDs,
                pageLayout: layout, mode: reflowMode, customWidth: d.customWidth
            ).fits {
                result = font
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard let result else {
            textWarning("段落仍放不下，请减少文字")
            return
        }
        if (paragraph.hasMixedStyles || d.stylesEdited), let storage = d.view.textStorage {
            let ratio = result.pointSize / baseSize
            let full = NSRange(location: 0, length: storage.length)
            storage.beginEditing()
            storage.enumerateAttributes(in: full) { attrs, range, _ in
                if let f = attrs[.font] as? NSFont {
                    storage.addAttribute(
                        .font, value: manager.convert(f, toSize: max(3, f.pointSize * ratio)), range: range)
                }
                if let off = attrs[.baselineOffset] as? CGFloat, abs(off) > 0.01 {
                    storage.addAttribute(.baselineOffset, value: off * ratio, range: range)
                }
            }
            if d.lastScale > 0 {
                let style = paragraph.style(result, scale: d.lastScale, alignment: d.alignment)
                storage.addAttribute(.paragraphStyle, value: style, range: full)
                d.view.defaultParagraphStyle = style
                d.view.typingAttributes[.paragraphStyle] = style
            }
            storage.endEditing()
            d.font = result
            d.stylesEdited = true
            d.restoredChanges = true
            layoutText(d)
            reader.updateTools()
            reader.changed?()
            reader.window?.makeFirstResponder(d.view)
            return
        }
        setFont(result)
    }

    func applyLocalFont(_ font: NSFont) {
        setFont(font)
        positionLocalFormatBar()
    }

    func applyLocalColor(_ color: NSColor) {
        chooseColor(color)
        positionLocalFormatBar()
    }

    func applyLocalAlignment(_ alignment: NSTextAlignment) {
        setAlignment(alignment)
        positionLocalFormatBar()
    }

    private func setFont(_ font: NSFont) {
        guard let d = draft else { return }
        if let paragraph = d.paragraph, d.lastScale > 0, let storage = d.view.textStorage {
            let scaled = NSFontManager.shared.convert(font, toSize: font.pointSize * d.lastScale)
            var range = d.view.selectedRange()
            if range.length == 0 {
                d.font = font
                range = NSRange(location: 0, length: storage.length)
                let style = paragraph.style(font, scale: d.lastScale, alignment: d.alignment)
                storage.addAttribute(.paragraphStyle, value: style, range: range)
                d.view.defaultParagraphStyle = style
                d.view.typingAttributes[.paragraphStyle] = style
                d.view.typingAttributes[.font] = scaled
            }
            storage.addAttribute(.font, value: scaled, range: range)
            d.stylesEdited = true
            d.restoredChanges = true
        } else {
            d.font = font
            d.lastScale = 0
            d.stylesEdited = true
        }
        layoutText(d)
        reader.updateTools()
        reader.changed?()
        reader.window?.makeFirstResponder(d.view)
    }

    private func setAlignment(_ alignment: NSTextAlignment) {
        guard let d = draft else { return }
        d.alignment = alignment
        d.view.alignment = alignment
        let style: NSParagraphStyle
        if let paragraph = d.paragraph, d.lastScale > 0 {
            style = paragraph.style(d.font, scale: d.lastScale, alignment: alignment)
        } else {
            let next = (d.view.defaultParagraphStyle?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            next.alignment = alignment
            style = next
        }
        d.view.defaultParagraphStyle = style
        d.view.typingAttributes[.paragraphStyle] = style
        if let storage = d.view.textStorage, storage.length > 0 {
            storage.addAttribute(
                .paragraphStyle, value: style, range: NSRange(location: 0, length: storage.length))
        }
        layoutText(d)
        reader.updateTools()
        reader.changed?()
        reader.window?.makeFirstResponder(d.view)
    }

    func textControls(_ d: InlineDraft) -> [NSView] {
        let compact = toolbarSize == 0
        let cancel = Tool("xmark", compact ? "" : "取消", "取消  Esc") { [weak self] in self?.stopTyping() }
        let apply = Tool("", "应用", "应用  ↩") { [weak self] in _ = self?.commitText() }
        apply.strong = true
        if d.note?.type == "Text" {
            d.view.toolTip = "回车应用，⇧回车换行，Esc取消"
            return [spacer(), cancel, apply]
        }
        let activeFont: NSFont
        if d.view.isRichText, d.view.selectedRange().length > 0, d.lastScale > 0,
            let storage = d.view.textStorage,
            d.view.selectedRange().location < storage.length,
            let selFont = storage.attribute(.font, at: d.view.selectedRange().location, effectiveRange: nil)
                as? NSFont
        {
            activeFont = NSFontManager.shared.convert(selFont, toSize: max(3, selFont.pointSize / d.lastScale))
        } else {
            activeFont = d.font
        }
        let bold =
            NSFontManager.shared.traits(of: activeFont).contains(.boldFontMask)
            || activeFont.fontName.hasSuffix("-Bold")
        let italic = NSFontManager.shared.traits(of: activeFont).contains(.italicFontMask)
        let face = Tool(
            "chevron.down", compact ? "" : fontDisplayName(activeFont), "选择字体"
        ) {}
        face.image = systemIcon("chevron.down", 10)
        face.imagePosition = compact ? .imageOnly : .imageTrailing
        face.normal = NSColor.labelColor.withAlphaComponent(0.05)
        face.handler = { [weak face, weak self] in
            guard let face else { return }
            let size = activeFont.pointSize
            let options = [
                ("系统字体", ""), ("苹方", "PingFang SC"), ("宋体", "Songti SC"), ("黑体", "Heiti SC"),
                ("楷体", "Kaiti SC"), ("仿宋", "STFangsong"), ("Times New Roman", "Times New Roman"),
                ("Baskerville", "Baskerville"), ("Helvetica", "Helvetica"), ("Menlo", "Menlo"),
            ]
            popup(
                face,
                options.compactMap { (label, name) -> (String, () -> Void)? in
                    guard let base = name.isEmpty ? defaultTextFont(size: size) : NSFont(name: name, size: size)
                    else { return nil }
                    let font = FontScripts.styled(base, bold: bold, italic: italic)
                    return (label, { self?.setFont(font) })
                })
        }
        func sizeButton(_ amount: CGFloat) -> Tool {
            Tool(amount < 0 ? "minus" : "plus", "", amount < 0 ? "减小字号" : "增大字号") { [weak self] in
                let size = max(3, min(512, activeFont.pointSize.rounded() + amount))
                self?.setFont(NSFontManager.shared.convert(activeFont, toSize: size))
            }
        }
        let roundedPt = (activeFont.pointSize * 10).rounded() / 10
        let sizeText =
            abs(roundedPt - roundedPt.rounded()) < 0.05
            ? String(format: "%.0f", roundedPt.rounded()) : String(format: "%.1f", roundedPt)
        let size = label(sizeText, 12, .medium)
        size.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        size.alignment = .center
        size.wide(32)
        let style = Tool("bold", "", "粗体", selected: bold) { [weak self] in
            if let family = activeFont.familyName, ["FandolSong", "FandolHei"].contains(family),
                let face = TeXFace.load(family + (bold ? "-Regular" : "-Bold"), size: activeFont.pointSize)
            {
                self?.setFont(face)
                return
            }
            self?.setFont(
                bold
                    ? NSFontManager.shared.convert(activeFont, toNotHaveTrait: .boldFontMask)
                    : NSFontManager.shared.convert(activeFont, toHaveTrait: .boldFontMask))
        }
        let slant = Tool("italic", "", "斜体", selected: italic) { [weak self] in
            self?.setFont(
                italic
                    ? NSFontManager.shared.convert(activeFont, toNotHaveTrait: .italicFontMask)
                    : NSFontManager.shared.convert(activeFont, toHaveTrait: .italicFontMask))
        }
        let alignSymbol =
            d.alignment == .center
            ? "text.aligncenter"
            : d.alignment == .right
                ? "text.alignright"
                : d.alignment == .justified ? "text.justify" : "text.alignleft"
        let align = Tool(alignSymbol, "", "对齐方式") {}
        align.handler = { [weak align, weak self, weak d] in
            guard let align, let d else { return }
            popup(
                align,
                [
                    ((d.alignment == .left ? "✓  " : "") + "左对齐", { self?.setAlignment(.left) }),
                    ((d.alignment == .center ? "✓  " : "") + "居中", { self?.setAlignment(.center) }),
                    ((d.alignment == .right ? "✓  " : "") + "右对齐", { self?.setAlignment(.right) }),
                    ((d.alignment == .justified ? "✓  " : "") + "两端对齐", { self?.setAlignment(.justified) }),
                ])
        }
        let reflowToggle = Tool(
            reflowMode == .linked ? "arrow.up.and.down.text.horizontal" : "lock.rectangle",
            compact ? "" : reflowMode.title,
            reflowMode.hint,
            selected: reflowMode == .linked
        ) { [weak self] in
            guard let self else { return }
            self.reflowMode = self.reflowMode == .fixed ? .linked : .fixed
            if let cur = self.draft {
                self.layoutText(cur)
                self.reader.overlay.needsDisplay = true
            }
            self.reader.updateTools()
        }
        let formatButton = Tool("", d.asBody ? "正文" : "文本框", d.asBody ? "切换为文本框批注" : "切换为PDF正文") {
            [weak self, weak d] in
            d?.asBody.toggle()
            self?.reader.updateTools()
            self?.reader.changed?()
        }
        d.view.toolTip = "回车应用，⇧回车换行，Esc取消"
        reader.palette.toolTip = "文字颜色"
        reader.palette.color = d.color
        var result: [NSView] = [face, sizeButton(-1), size, sizeButton(1)]
        if reader.bounds.width >= 385 { result += [style, slant] }
        if !compact { result.append(align) }
        result.append(reader.palette)
        if d.paragraph != nil {
            result.append(reflowToggle)
            result.append(
                Tool("textformat.size.smaller", compact ? "" : "适配", "缩小字号以容纳整段文字") { [weak self] in
                    self?.fitParagraph()
                })
        }
        if d.isNew && !compact { result.append(formatButton) }
        result += [spacer(), cancel, apply]
        return result
    }

    private func renderBody(_ d: InlineDraft) -> Data? {
        var media = d.page.bounds(for: .mediaBox)
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output),
            let cg = CGContext(consumer: consumer, mediaBox: &media, nil)
        else { return nil }
        let box = d.textBounds().insetBy(dx: 2, dy: 2)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = d.alignment
        let content = NSAttributedString(
            string: d.view.string,
            attributes: [
                .font: d.font, .foregroundColor: d.color, .paragraphStyle: paragraph,
            ])
        let setter = CTFramesetterCreateWithAttributedString(content)
        let path = CGPath(rect: box.insetBy(dx: 0, dy: -1), transform: nil)
        let frame = CTFramesetterCreateFrame(setter, CFRange(), path, nil)
        guard CTFrameGetVisibleStringRange(frame).length == content.length else { return nil }
        cg.beginPDFPage(nil)
        cg.textMatrix = .identity
        if !d.view.string.contains("\n"), CFArrayGetCount(CTFrameGetLines(frame)) == 1 {
            let line = CTLineCreateWithAttributedString(content)
            let inset = CTLineGetPenOffsetForFlush(
                line, d.alignment == .center ? 0.5 : d.alignment == .right ? 1 : 0, box.width)
            let baseline = box.maxY - resolvedLineAscent(for: d.font, text: d.view.string)
            cg.textPosition = CGPoint(x: box.minX + inset, y: baseline)
            CTLineDraw(line, cg)
        } else {
            CTFrameDraw(frame, cg)
        }
        cg.endPDFPage()
        cg.closePDF()
        return EmbeddedText.prepared(output as Data, text: d.view.string)
    }

    private func teardownDraft(_ d: InlineDraft) {
        d.view.delegate = nil
        d.leftGrip?.removeFromSuperview()
        d.rightGrip?.removeFromSuperview()
        d.leftGrip = nil
        d.rightGrip = nil
        d.scroll.removeFromSuperview()
        hideLocalFormatBar()
    }

    func stopTyping() {
        guard let d = draft else { return }
        draft = nil
        teardownDraft(d)
        reader.overlay.needsDisplay = true
        if reader.tool == "select" { reader.updateTools() } else { reader.clearSelection() }
        reader.window?.makeFirstResponder(reader.pdf)
        reader.changed?()
    }

    private func restoreDraft(_ d: InlineDraft, on page: PDFPage, note: PDFAnnotation?) {
        let recovered = InlineDraft(
            page, d.box, d.initialText, d.initialFont, d.initialColor,
            alignment: d.initialAlignment, runs: d.runs, note: note, substituted: d.substituted,
            isNew: d.isNew, wrapsToColumn: d.wrapsToColumn, paragraph: d.paragraph)
        if d.view.isRichText, let storage = d.view.textStorage {
            recovered.lastScale = d.lastScale
            recovered.view.textStorage?.setAttributedString(storage)
        } else {
            recovered.view.string = d.view.string
        }
        recovered.color = d.color
        recovered.font = d.font
        recovered.alignment = d.alignment
        recovered.view.alignment = d.alignment
        recovered.asBody = d.asBody
        recovered.stylesEdited = d.stylesEdited
        recovered.customWidth = d.customWidth
        recovered.restoredChanges = true
        show(recovered, at: nil)
    }

    @discardableResult
    func commitText() -> Bool {
        guard let d = draft else { return true }
        guard d.changed else {
            stopTyping()
            return true
        }
        let r = reader
        guard d.page.document === r.current else {
            alert("文档已被更新，请先复制编辑框中的文字。")
            return false
        }
        let n = r.index(d.page)
        guard r.canChange(n), let engine = r.pageEngine(n) else { return false }
        func fail() -> Bool {
            r.engine = nil
            alert("未能写入文字，编辑内容已保留。")
            return false
        }
        let text = d.view.string
        if d.isNew && text.isEmpty {
            stopTyping()
            return true
        }
        let layout = pageLayout(for: d.page)
        let box = d.textBounds(pageLayout: layout, mode: reflowMode)
        if d.runs.isEmpty && d.note?.type != "Text" && !text.isEmpty && !d.page.bounds(for: .cropBox).contains(box) {
            textWarning("文字超出页面，请减少文字或减小字号")
            return false
        }
        if d.asBody && d.runs.isEmpty && d.note == nil && d.page.rotation % 360 != 0 {
            textWarning("旋转页面暂不支持正文插入，请使用文本框")
            return false
        }
        if !d.runs.isEmpty || (d.asBody && !text.isEmpty && d.note == nil) {
            let output: Data
            if !d.runs.isEmpty {
                do {
                    if let paragraph = d.paragraph {
                        guard let plan = d.lastReflowPlan else { throw TextReplacement.Problem.layout }
                        if !plan.fits, let msg = plan.blockedMessage {
                            textWarning(msg)
                            return false
                        }
                        output = try paragraph.replace(d, reader: r, engine: engine, plan: plan)
                    } else {
                        output = try TextReplacement(d, reader: r, engine: engine).result()
                    }
                } catch let problem as TextReplacement.Problem {
                    textWarning(
                        problem == .overflow && d.paragraph != nil
                            ? "段落空间不足，点“适配”缩小字号或开启“联动排版”" : problem.message)
                    return false
                } catch {
                    textWarning("未能写入文字，请检查内容")
                    return false
                }
            } else {
                guard let native = renderBody(d), let work = PDFObjects(r.bytes, n),
                    work.importObjects(from: native, sourcePage: 0), let data = work.result(),
                    let check = PDFDocument(data: data)?.page(at: n)?.string,
                    check.filter({ !$0.isWhitespace }).contains(text.filter({ !$0.isWhitespace }))
                else {
                    textWarning("无法完整嵌入正文，请更换字体或使用文本框")
                    return false
                }
                output = data
            }
            draft = nil
            teardownDraft(d)
            guard r.commit(output, page: n) else {
                if let fresh = r.current?.page(at: n) { restoreDraft(d, on: fresh, note: nil) }
                return false
            }
            clearLayoutCache()
            rememberInsertionStyle(d)
            r.window?.makeFirstResponder(r.pdf)
            return true
        }
        let noteIndex = d.note.flatMap { orig in d.page.annotations.firstIndex(where: { $0 === orig }) }
        guard let document = PDFDocument(data: r.bytes), let page = document.page(at: n) else { return fail() }
        let a: PDFAnnotation
        if let original = d.note {
            guard let idx = noteIndex,
                page.annotations.indices.contains(idx), page.annotations[idx].type == original.type
            else { return fail() }
            a = page.annotations[idx]
        } else {
            a = PDFAnnotation(bounds: box, forType: .freeText, withProperties: nil)
            a.color = .clear
            let border = PDFBorder()
            border.lineWidth = 0
            a.border = border
            if !text.isEmpty { page.addAnnotation(a) }
        }
        if text.isEmpty {
            if d.note != nil && !d.initialText.isEmpty { page.removeAnnotation(a) }
        } else {
            if a.type == "FreeText" || d.note == nil {
                a.removeValue(forAnnotationKey: .appearanceDictionary)
                a.bounds = box
                a.font = d.font
                a.fontColor = d.color
                a.alignment = d.alignment
            }
            a.contents = text
        }
        guard let result = document.dataRepresentation() else { return fail() }
        draft = nil
        teardownDraft(d)
        guard r.commit(result, page: n) else {
            if let fresh = r.current?.page(at: n) {
                let freshNote = noteIndex.flatMap {
                    fresh.annotations.indices.contains($0) ? fresh.annotations[$0] : nil
                }
                restoreDraft(d, on: fresh, note: freshNote)
            }
            return false
        }
        clearLayoutCache()
        rememberInsertionStyle(d)
        r.window?.makeFirstResponder(r.pdf)
        if !text.isEmpty, let page = r.current?.page(at: n),
            let note = page.annotations.last(where: {
                $0.contents == text && abs($0.bounds.midX - a.bounds.midX) < 1
            })
        {
            created(note, on: page)
        }
        return true
    }
}
