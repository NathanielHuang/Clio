import AppKit
import PDFKit

private func renderedInkBounds(of page: PDFPage, inside region: CGRect, scale: CGFloat = 2) -> CGRect {
    let crop = page.bounds(for: .cropBox)
    let clipped = region.intersection(crop)
    guard !clipped.isNull, !clipped.isEmpty else { return .zero }
    let w = max(1, Int(ceil(clipped.width * scale)))
    let h = max(1, Int(ceil(clipped.height * scale)))
    guard
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return .zero }
    NSGraphicsContext.saveGraphicsState()
    guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else {
        NSGraphicsContext.restoreGraphicsState()
        return .zero
    }
    NSGraphicsContext.current = ctx
    let cg = ctx.cgContext
    cg.setFillColor(NSColor.white.cgColor)
    cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
    cg.scaleBy(x: scale, y: scale)
    cg.translateBy(x: -clipped.minX, y: -clipped.minY)
    page.draw(with: .cropBox, to: cg)
    NSGraphicsContext.restoreGraphicsState()

    var minX = w
    var maxX = -1
    var minY = h
    var maxY = -1
    guard let ptr = rep.bitmapData else { return .zero }
    let bpr = rep.bytesPerRow
    for y in 0..<h {
        let row = ptr + y * bpr
        for x in 0..<w {
            if row[x * 4] < 245 || row[x * 4 + 1] < 245 || row[x * 4 + 2] < 245 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    guard maxX >= minX, maxY >= minY else { return .zero }
    let pdfMinX = clipped.minX + CGFloat(minX) / scale
    let pdfMaxX = clipped.minX + CGFloat(maxX + 1) / scale
    let pdfMaxY = clipped.maxY - CGFloat(minY) / scale
    let pdfMinY = clipped.maxY - CGFloat(maxY + 1) / scale
    return CGRect(x: pdfMinX, y: pdfMinY, width: pdfMaxX - pdfMinX, height: pdfMaxY - pdfMinY)
}

private func captureReader(_ r: Reader, _ name: String, _ qa: URL?) {
    guard let qa else { return }
    r.layoutSubtreeIfNeeded()
    guard let rep = r.bitmapImageRepForCachingDisplay(in: r.bounds) else { return }
    r.cacheDisplay(in: r.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: qa.appendingPathComponent(name + ".png"))
}

private func capturePageWithSelection(
    _ page: PDFPage, box: CGRect, region: CGRect, name: String, _ qa: URL?
) {
    guard let qa else { return }
    let crop = page.bounds(for: .cropBox)
    let clipped = region.intersection(crop)
    guard !clipped.isNull, !clipped.isEmpty else { return }
    let scale: CGFloat = 2
    let w = max(1, Int(ceil(clipped.width * scale)))
    let h = max(1, Int(ceil(clipped.height * scale)))
    guard
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return }
    NSGraphicsContext.saveGraphicsState()
    if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
        NSGraphicsContext.current = ctx
        let cg = ctx.cgContext
        cg.setFillColor(NSColor.white.cgColor)
        cg.fill(CGRect(x: 0, y: 0, width: w, height: h))
        cg.scaleBy(x: scale, y: scale)
        cg.translateBy(x: -clipped.minX, y: -clipped.minY)
        page.draw(with: .cropBox, to: cg)
        if !box.isNull {
            let selectionTint = NSColor(srgbRed: 0.02, green: 0.43, blue: 0.51, alpha: 1)
            cg.setStrokeColor(selectionTint.cgColor)
            cg.setFillColor(selectionTint.withAlphaComponent(0.075).cgColor)
            cg.fill(box)
            cg.setLineWidth(1)
            cg.stroke(box)
            let corners = [
                CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY),
            ]
            for pt in corners {
                let handle = CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)
                cg.setFillColor(NSColor.white.cgColor)
                cg.fillEllipse(in: handle)
                cg.setLineWidth(1.2)
                cg.strokeEllipse(in: handle)
            }
        }
    }
    NSGraphicsContext.restoreGraphicsState()
    try? rep.representation(using: .png, properties: [:])?.write(to: qa.appendingPathComponent(name + ".png"))
}

private func checkTextColumns() {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 540, height: 540)
    guard let consumer = CGDataConsumer(data: data),
        let ctx = CGContext(consumer: consumer, mediaBox: &media, nil),
        let font = NSFont(name: "Helvetica", size: 12)
    else {
        test(false, "build two-column fixture")
        return
    }
    ctx.beginPDFPage(nil)
    ctx.textMatrix = .identity
    let right = "Keep the other column intact."
    let ink = NSColor(srgbRed: 0.153, green: 0.31, blue: 0.43, alpha: 1)
    for (x, y, value) in [
        (45, 450, "Reading with the current scales"), (315, 450, right),
        (45, 433, "uses two lines."), (315, 433, "Unaffected second line."),
        (45, 220, "One line of text."),
    ] {
        ctx.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(
            CTLineCreateWithAttributedString(
                NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: ink])), ctx)
    }
    ctx.endPDFPage()
    ctx.closePDF()
    let r = Reader()
    guard r.load(data as Data), let page = r.current?.page(at: 0), let engine = r.pageEngine(0),
        let seed = r.objects.first(where: { $0.kind == 1 && engine.text($0).contains("uses") })
    else {
        test(false, "read two-column fixture")
        return
    }
    r.toggleEditing()
    r.choose(page, seed, nil, seed.rect)
    r.editSession.beginText()
    guard let draft = r.editSession.draft, let paragraph = draft.paragraph else {
        test(false, "edit left paragraph from its last line")
        return
    }
    test(
        draft.view.string == "Reading with the current scales uses two lines." && paragraph.lineCount == 2,
        "English paragraph restores the word space across an implicit line break and skips adjacent columns")
    let value =
        "Reading a much longer passage in the left column should keep the words apart and never flow into the right column."
    draft.view.string = value
    let ok = r.commitInlineIfNeeded()
    if !ok { trace("column reflow: " + r.objectTitle.stringValue) }
    guard ok, let saved = PDFDocument(data: r.bytes)?.page(at: 0), let after = r.pageEngine(0) else {
        test(false, "save two-column paragraph")
        return
    }
    let left = r.objects.filter { $0.kind == 1 && $0.rect.midX < 300 && $0.rect.midY > 260 }
    let second = r.objects.filter { $0.kind == 1 && $0.rect.midX > 300 }
    let selected = saved.selection(for: CGRect(x: 40, y: 260, width: 230, height: 210))?.string
    test(
        left.count >= 3 && left.allSatisfy { $0.rect.maxX <= paragraph.left + paragraph.width + 1.5 }
            && selected?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") == value
            && second.count == 2 && after.text(second[0]) == right
            && after.text(second[1]) == "Unaffected second line." && abs(second[0].rect.minX - 315) < 2,
        "long Latin text wraps into multiple selectable lines inside its column without changing the other column"
    )
    test(
        !left.isEmpty && !second.isEmpty && (left + second).allSatisfy { after.ink($0) == paragraph.ink },
        "saved sRGB ink matches the original in both columns")
    if let tail = left.last {
        let reopened = PDFParagraph(seed: tail, engine: after, objects: r.objects, page: saved)
        test(reopened?.text == value, "reopen a soft-wrapped Latin paragraph without changing words")
    }
    guard let current = r.current?.page(at: 0),
        let single = r.objects.first(where: { $0.kind == 1 && after.text($0) == "One line of text." })
    else {
        test(false, "find original single line after a prior edit")
        return
    }
    let afterPageBytes = r.bytes
    r.choose(current, single, nil, single.rect)
    r.editSession.beginText()
    guard let field = r.editSession.draft, let block = field.paragraph, block.lineCount == 1 else {
        test(false, "recognize original single line")
        return
    }
    let longer = "One line of text now needs several more lines to fit inside the same width."
    field.view.string = longer
    let fits = field.paragraphLayout()
    let applied = r.commitInlineIfNeeded()
    let read = PDFDocument(data: r.bytes)?.page(at: 0)?.selection(
        for: CGRect(x: 40, y: 10, width: 100, height: 230))?.string
    // Installing a revision clears the reader's page-object cache. Inspect
    // the serialized page independently, before undo reloads the first edit.
    let reflow = PDFObjects(r.bytes, 0)?.items().filter { $0.kind == 1 && $0.rect.midY < 260 } ?? []
    let baselines = Set(reflow.map { Int($0.rect.midY.rounded()) })
    test(
        applied && fits?.fits == true && (fits?.lines.count ?? 0) > 2 && baselines.count > 2
            && reflow.allSatisfy {
                $0.rect.minX >= block.left - 1.5 && $0.rect.maxX <= block.left + block.width + 1.5
            }
            && read?.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") == longer,
        "a single PDF line grows into several lines at its original width without a manual return")
    r.undo()
    test(r.bytes == afterPageBytes, "undo on a second paragraph preserves the first paragraph edit")

    // Check 1.9x line-spaced mixed CJK/English/bold paragraph grouping & reflow
    let mixedData = NSMutableData()
    var mixedMedia = CGRect(x: 0, y: 0, width: 540, height: 540)
    if let consumer = CGDataConsumer(data: mixedData),
        let ctx = CGContext(consumer: consumer, mediaBox: &mixedMedia, nil),
        let regCJK = NSFont(name: "STSongti-SC-Regular", size: 12),
        let boldEn = NSFont(name: "Helvetica-Bold", size: 12)
    {
        ctx.beginPDFPage(nil)
        ctx.textMatrix = .identity
        let l1 = NSMutableAttributedString(
            string: "在流体力学中 ", attributes: [.font: regCJK, .foregroundColor: ink])
        l1.append(
            NSAttributedString(string: "Navier-Stokes", attributes: [.font: boldEn, .foregroundColor: ink]))
        l1.append(NSAttributedString(string: " 方程描述了", attributes: [.font: regCJK, .foregroundColor: ink]))
        let l2 = NSAttributedString(
            string: "不可压缩粘性流体在二维空间中的运动规律。", attributes: [.font: regCJK, .foregroundColor: ink])
        let l3 = NSAttributedString(
            string: "这一模型广泛应用于数值模拟。", attributes: [.font: regCJK, .foregroundColor: ink])
        ctx.textPosition = CGPoint(x: 68, y: 420)
        CTLineDraw(CTLineCreateWithAttributedString(l1), ctx)
        ctx.textPosition = CGPoint(x: 45, y: 397)
        CTLineDraw(CTLineCreateWithAttributedString(l2), ctx)
        ctx.textPosition = CGPoint(x: 45, y: 374)
        CTLineDraw(CTLineCreateWithAttributedString(l3), ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        let mr = Reader()
        if mr.load(mixedData as Data), let mp = mr.current?.page(at: 0), let me = mr.pageEngine(0),
            let seed = mr.objects.first(where: { $0.kind == 1 && me.text($0).contains("不可压缩") })
        {
            mr.toggleEditing()
            mr.choose(mp, seed, nil, seed.rect)
            mr.editSession.beginText()
            if let md = mr.editSession.draft, let block = md.paragraph {
                test(
                    block.lineCount == 3 && block.hasMixedStyles && md.view.string.contains("Navier-Stokes")
                        && md.view.string.contains("广泛"),
                    "1.9x indented mixed CJK/bold-Latin paragraph edits as one unified block")
                md.view.string = md.view.string.replacingOccurrences(of: "二维空间", with: "三维复杂几何空间")
                let savedMixed = mr.commitInlineIfNeeded()
                let readMixed =
                    PDFDocument(data: mr.bytes)?.page(at: 0)?.string?.filter { !$0.isWhitespace } ?? ""
                test(
                    savedMixed && readMixed.contains("三维复杂几何空间") && readMixed.contains("Navier-Stokes"),
                    "editing mixed-style paragraph reflows and round-trips cleanly")
            } else {
                test(false, "1.9x mixed paragraph recognized")
            }
        }
    }
}

// Exercise the same mouse paths as PageCanvas. Never replace the document
// while computing subsequent locations in the old PDFPage's coordinates.
@MainActor func editGestureChecks(_ r: Reader, qa: URL? = nil) {
    checkTextColumns()
    guard r.editing, let p = r.current?.page(at: 1) else {
        test(false, "editable page")
        return
    }
    let bytes = r.bytes
    let depth = r.history.count
    let originalText = p.string
    func reset() {
        if r.editSession.editor != nil { _ = r.editSession.escape() }
        while r.history.count > depth { r.undo() }
        r.editSession.selectTool("select")
        r.clearSelection()
    }
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        r.pdf.convert(CGPoint(x: x, y: y), from: r.current!.page(at: 1)!)
    }
    r.clearSelection()
    r.start(point(75, 429), 1)
    r.drag(point(395, 285))
    r.end()
    let group = r.editSession.items.count
    test(group >= 25 && r.editSession.items.allSatisfy { $0.kind == 2 }, "marquee excludes body and caption")
    guard let box = r.selected?.box, group > 1 else {
        reset()
        return
    }
    r.start(point(box.maxX, box.minY), 1)
    r.drag(point(box.maxX - 30, box.minY + 7))
    r.end()
    if let after = r.selected?.box {
        test(
            r.editSession.items.count == group && after.width < box.width
                && abs(after.width / box.width - after.height / box.height) < 0.01,
            "corner drag scales the entire figure proportionally")
    } else {
        test(false, "group remains selected after resize")
    }
    reset()
    r.start(point(110, 230), 1)
    r.end()
    r.start(point(110, 188), 1, flags: .shift)
    r.end()
    test(
        r.editSession.parts.count == 2 && r.editSession.parts.allSatisfy(\.isParagraph),
        "shift-click selects two distinct whole paragraphs")
    r.editSession.align(0)
    let alignedParas = r.editSession.parts
    test(
        alignedParas.count == 2 && abs(alignedParas[0].box.minX - alignedParas[1].box.minX) < 0.8,
        "align whole paragraphs in one transaction preserving internal lines")
    reset()
    r.start(point(101, 404.3), 1)
    r.end()
    let x = r.selected?.box.midX ?? -1
    for _ in 0..<7 { r.editSession.nudge(1, 0) }
    test(r.dirty && r.history.count == depth, "repeat keys defer PDF regeneration")
    r.editSession.flushNudge()
    test(
        r.history.count == depth + 1 && abs((r.selected?.box.midX ?? -1) - x - 7) < 0.4,
        "one revision per nudge gesture")
    reset()
    r.start(point(110, 230), 2)
    r.end()
    let paragraph = r.editSession.editor?.string
    test(
        paragraph?.contains("圆柱前方") == true && paragraph?.contains("流线逐渐恢复") == true
            && paragraph?.contains("接下来") == false,
        "a body paragraph joins its original lines without a hard return")
    r.editSession.editor?.string = "第一行\n另一行"
    let changed = r.commitInlineIfNeeded()
    if !changed { trace("paragraph write: " + r.objectTitle.stringValue) }
    let reopened = PDFDocument(data: r.bytes)?.page(at: 1)
    let changedText = reopened?.string?.filter { !$0.isWhitespace } ?? ""
    test(
        changed && changedText.contains("第一行另一行") && changedText.contains("接下来")
            && !changedText.contains("逐渐恢复")
            && reopened?.annotations.contains(where: { $0.type == "FreeText" }) == false,
        "multiline edits reopen as selectable native PDF text without stale lines")
    reset()
    r.start(point(110, 214), 2)
    r.end()
    if let draft = r.editSession.draft, let original = paragraph {
        let update = original.replacingOccurrences(of: "流体绕过", with: "由此可以观察到，流体绕过")
        draft.view.string = update
        r.editSession.textDidChange(Notification(name: NSText.didChangeNotification, object: draft.view))
        let bounds = draft.textBounds()
        test(
            draft.initialText == original && bounds.width == draft.box.width
                && draft.paragraphLayout()?.lines.count == 2,
            "editing from the second line reflows text at the original column width")
        captureReader(r, "Edit-paragraph", qa)
        let ok = r.commitInlineIfNeeded()
        if !ok { trace("reflow: " + r.objectTitle.stringValue) }
        let fresh = PDFDocument(data: r.bytes)?.page(at: 1)
        test(
            ok && fresh?.string?.filter({ !$0.isWhitespace }).contains(update) == true
                && fresh?.string?.contains("接下来") == true,
            "reflow round trips Chinese text, punctuation and the next paragraph")
        if ok {
            if let fresh {
                capturePageWithSelection(
                    fresh, box: .null, region: fresh.bounds(for: .cropBox), name: "Edit-reflow", qa)
            }
            if let qa { try? r.bytes.write(to: qa.appendingPathComponent("Edit-reflow.pdf")) }
            r.start(point(110, 214), 2)
            r.end()
            test(r.editSession.editor?.string == update, "new lines remain editable as one paragraph")
            test(
                r.editSession.draft?.initialColor == draft.initialColor,
                "Chinese reflow keeps the original text color")
            if fm.isReadableFile(
                atPath: "/Library/TeX/Root/texmf-dist/fonts/opentype/public/fandol/FandolSong-Regular.otf")
            {
                let reopened = r.editSession.draft
                test(
                    draft.font.fontName == "FandolSong-Regular" && !draft.substituted
                        && reopened?.paragraph?.face.baseName == "FandolSong-Regular"
                        && reopened?.substituted == false,
                    "reflow embeds the original TeX Live face and finds it again on the next edit")
            }
        }
    } else {
        test(false, "paragraph edit fixture")
    }
    reset()
    r.start(point(110, 230), 2)
    r.end()
    if let draft = r.editSession.draft {
        let longText = String(repeating: "增加内容后会自动换行。", count: 8)
        draft.view.string = longText
        test(
            !r.commitInlineIfNeeded() && r.bytes == bytes && r.editSession.editor?.string == longText
                && r.objectTitle.stringValue.contains("适配"),
            "overflow keeps the complete draft and protects text below")
        r.editSession.fitParagraph()
        let ok = r.commitInlineIfNeeded()
        if !ok { trace("fit: " + r.objectTitle.stringValue) }
        test(
            ok && draft.font.pointSize < draft.initialFont.pointSize
                && PDFDocument(data: r.bytes)?.page(at: 1)?.string?.filter({ !$0.isWhitespace }).contains(
                    longText) == true,
            "one-click fit wraps the complete paragraph without moving its neighbors")
    }
    reset()
    r.editSession.selectTool("text")
    r.start(point(110, 230), 1)
    r.end()
    test(
        r.editSession.draft?.runs.count == 2 && r.tool == "text",
        "text tool edits the original paragraph on a single click")
    r.cancel()
    test(
        r.selected == nil && r.editSession.draft == nil && r.tool == "text" && r.bytes == bytes,
        "escape cancels inline text without leaving handles or switching tools")
    r.start(point(110, 230), 1, flags: .option)
    r.end()
    test(r.editSession.draft?.isNew == true, "option-click inserts text even on existing content")
    r.cancel()
    if let sheet = r.current?.page(at: 1) {
        r.editSession.addText(sheet, CGPoint(x: 110, y: 15))
        if let draft = r.editSession.draft {
            draft.view.string = String(repeating: "页底文字折行测试", count: 8)
            let rect = draft.textBounds()
            test(
                abs(rect.maxY - draft.box.maxY) < 0.5 && rect.minY < sheet.bounds(for: .cropBox).minY
                    && !r.commitInlineIfNeeded() && r.editSession.draft === draft && r.bytes == bytes,
                "new text wraps at the page bottom without shifting upward over earlier content")
        } else {
            test(false, "new text at page bottom")
        }
        r.cancel()
    }
    r.start(point(99, 152), 1)
    r.end()
    let previousFont = r.editSession.insertionFont
    let previousColor = r.editSession.textColor
    let previousAlignment = r.editSession.insertionAlignment
    let insertionFont = NSFont(name: "PingFangSC-Regular", size: 16) ?? NSFont.systemFont(ofSize: 16)
    r.editSession.draft?.font = insertionFont
    r.editSession.chooseColor(.systemBlue)
    r.editSession.editor?.string = "第一行\n另一行"
    if let draft = r.editSession.draft {
        draft.alignment = .left
        let left = draft.textBounds().minX
        draft.alignment = .right
        let right = draft.textBounds().maxX
        draft.alignment = .center
        let center = draft.textBounds().midX
        test(
            [left, right, center].allSatisfy { abs($0 - 99) < 0.1 },
            "changing text alignment preserves the clicked insertion point")
    } else {
        test(false, "new text insertion anchor")
    }
    test(
        r.commitInlineIfNeeded() && r.tool == "text"
            && r.current?.page(at: 1)?.annotations.contains {
                $0.type == "FreeText" && $0.contents == "第一行\n另一行"
            } == true, "new text boxes support multiple lines and keep insertion mode")
    r.start(point(99, 152), 1)
    r.end()
    test(r.editSession.draft?.note?.type == "FreeText", "text tool reopens an existing text box")
    r.cancel()
    r.start(point(265, 145), 1)
    r.end()
    test(
        r.editSession.draft?.isNew == true && r.editSession.draft?.font == insertionFont
            && r.editSession.draft?.alignment == .center && r.editSession.draft?.color == .systemBlue,
        "consecutive text boxes keep font size, alignment and ink")
    reset()
    r.editSession.insertionFont = previousFont
    r.editSession.textColor = previousColor
    r.editSession.insertionAlignment = previousAlignment
    r.editSession.selectTool("square")
    r.start(point(83, 145), 1)
    r.drag(point(154, 100))
    r.end()
    r.cancel()
    r.start(point(100, 404.3), 1, flags: .shift)
    r.end()
    let prior = r.editSession.parts.map { $0.box.midX }
    r.editSession.nudge(8, 0)
    r.editSession.flushNudge()
    let moved = r.editSession.parts.map { $0.box.midX }
    test(
        prior.count == 2 && moved.count == 2 && zip(prior, moved).allSatisfy { abs($1 - $0 - 8) < 0.6 },
        "move a vector and annotation as one selection")
    reset()
    if let eng1 = r.pageEngine(1) {
        let items1 = r.objects
        if let bodyRun = items1.first(where: { $0.kind == 1 && eng1.text($0).contains("流体绕过圆柱") }),
            let bodyFmt = eng1.format(bodyRun)
        {
            let resolved = bodyFmt.resolveFont(for: "流体绕过圆柱")
            let traits = NSFontManager.shared.traits(of: resolved.font)
            test(
                (resolved.exact && resolved.font.fontName == bodyFmt.baseName
                    || !resolved.exact && resolved.font.fontName.contains("Songti"))
                    && !traits.contains(.boldFontMask)
                    && !traits.contains(.italicFontMask),
                "body text retains its original regular face or uses a regular Songti fallback")
        } else {
            test(false, "body Chinese font fixture")
        }
        if let line = items1.first(where: { $0.kind == 1 && eng1.text($0).contains("圆柱前方") }),
            let orig = eng1.glyphLayout(line), let base = eng1.format(line)
        {
            let old = eng1.text(line).trimmingCharacters(in: .whitespacesAndNewlines)
            for (tag, value) in [("embedded", "流线在流柱"), ("local", "流线在涡柱")] {
                let changed = old.replacingOccurrences(of: "流线在圆柱", with: value)
                guard let fresh = r.current?.page(at: 1) else { continue }
                r.choose(fresh, line, nil, line.rect)
                r.editSession.beginText()
                r.editSession.editor?.string =
                    r.editSession.draft?.initialText.replacingOccurrences(of: old, with: changed) ?? changed
                let success = r.commitInlineIfNeeded()
                if !success { trace("text failure: " + r.objectTitle.stringValue) }
                let next = r.pageEngine(1)!
                let pieces = r.objects.filter {
                    $0.kind == 1 && abs((next.format($0)?.matrix.ty ?? -1) - base.matrix.ty) < 0.5
                }
                let positions = pieces.flatMap { next.glyphLayout($0)?.origins ?? [] }
                let samePositions =
                    positions.count == orig.origins.count
                    && zip(positions, orig.origins).allSatisfy { abs($0 - $1) < 0.1 }
                let unchanged = [pieces.first, pieces.last].allSatisfy { item in
                    guard let item, let f = next.format(item) else { return false }
                    return f.baseName == base.baseName && abs(f.size - base.size) < 0.01
                        && next.ink(item) == eng1.ink(line)
                }
                let inkRect = CGRect(
                    x: orig.origins[3] + 0.2, y: base.matrix.ty - 2,
                    width: orig.origins[4] - orig.origins[3] - 0.4, height: base.size + 2)
                let ink = renderedInkBounds(of: r.current!.page(at: 1)!, inside: inkRect, scale: 4)
                test(
                    success && !ink.isEmpty
                        && next.joinedText(pieces[...]).trimmingCharacters(in: .whitespacesAndNewlines)
                            == changed,
                    tag + " changed Chinese character has visible ink and a selectable text layer")
                test(
                    success && samePositions && unchanged,
                    tag + " original font, color, baseline and glyph positions survive on both sides")
                if let qa { try? r.bytes.write(to: qa.appendingPathComponent("Edit-" + tag + ".pdf")) }
                reset()
            }
        } else {
            test(false, "glyph positions for Chinese body run")
        }
        if let short = items1.first(where: { $0.kind == 1 && eng1.text($0).hasPrefix("沿用") }),
            let sheet = r.current?.page(at: 1)
        {
            r.choose(sheet, short, nil, short.rect)
            r.editSession.beginText(asParagraph: false)
            r.editSession.editor?.string = "不能挤到相邻的图号上"
            test(
                !r.commitInlineIfNeeded() && r.bytes == bytes && r.editSession.editor != nil
                    && r.objectTitle.stringValue.contains("空间"),
                "overflow preserves the draft, adjacent link and original PDF")
            reset()
            r.start(point(165, 456), 2)
            r.end()
            if let draft = r.editSession.draft, draft.runs.count >= 5 {
                let updated = "仍然" + draft.initialText
                draft.view.string = updated
                let ok = r.commitInlineIfNeeded()
                if !ok { trace("reference edit: " + r.objectTitle.stringValue) }
                let result = PDFDocument(data: r.bytes)
                let page = result?.page(at: 1)
                let link = page?.annotations.first(where: { $0.type == "Link" && $0.bounds.midY > 430 })
                let dest = (link?.action as? PDFActionGoTo)?.destination ?? link?.destination
                test(
                    ok && page?.string?.contains("仍然沿用") == true && (link?.bounds.minX ?? 0) > 115
                        && dest?.page != nil && dest?.page === result?.page(at: 0),
                    "text before an internal link reflows with a clickable reference at its new position")
            } else {
                test(false, "linked paragraph includes subsequent lines")
            }
            reset()
        }
        if let headingRun = items1.first(where: { $0.kind == 1 && eng1.text($0).contains("附近") }),
            let headingFmt = eng1.format(headingRun)
        {
            let resolved = headingFmt.resolveFont(for: "圆柱附近的流线")
            let traits = NSFontManager.shared.traits(of: resolved.font)
            test(
                (resolved.exact && resolved.font.fontName == headingFmt.baseName && headingFmt.isBold)
                    || (!resolved.exact && resolved.font.fontName.contains("Songti")
                        && traits.contains(.boldFontMask)),
                "bold heading uses the original TeX face or a bold Songti fallback")
        } else {
            test(false, "bold Chinese heading fixture")
        }
        if let captionRun = items1.first(where: { $0.kind == 1 && eng1.text($0).contains("示意图") }),
            let page1 = r.current?.page(at: 1)
        {
            r.choose(page1, captionRun, nil, captionRun.rect)
            r.editSession.beginText()
            let runText = r.editSession.draft?.initialText
            r.editSession.editor?.string = "修改后的图注"
            let committed = r.commitInlineIfNeeded()
            test(
                committed && runText?.contains("2:") == false
                    && r.current?.page(at: 1)?.string?.contains("修改后的图注") == true
                    && r.current?.page(at: 1)?.string?.contains("2:") == true,
                "editing caption leaves adjacent figure number in its original font")
            reset()
        } else {
            test(false, "centered caption fixture")
        }
        if let curve = items1.first(where: { $0.kind == 2 && eng1.vector($0)?.fill == nil }) {
            r.objectChange(1) { $0.color(curve, .systemBlue) }
            if let afterEng = r.pageEngine(1),
                let afterCurve = r.objects.first(where: {
                    $0.kind == 2 && abs($0.rect.minX - curve.rect.minX) < 0.5
                        && abs($0.rect.minY - curve.rect.minY) < 0.5
                })
            {
                test(afterEng.vector(afterCurve)?.fill == nil, "recoloring stroked curve stays stroke-only")
            } else {
                test(false, "recolored curve lookup")
            }
            reset()
        } else {
            test(false, "stroked curve fixture")
        }
    }
    if let eng0 = r.pageEngine(0) {
        if let mathRun = r.objects.first(where: {
            $0.kind == 1 && (eng0.format($0)?.baseName.contains("CMMI") == true)
        }),
            let mathFmt = eng0.format(mathRun)
        {
            let resolved = mathFmt.resolveFont(for: "x")
            let traits = NSFontManager.shared.traits(of: resolved.font)
            test(
                traits.contains(.italicFontMask)
                    && resolved.font.familyName != NSFont.systemFont(ofSize: 12).familyName,
                "math italic Latin run resolves to serif italic")
        } else {
            test(false, "math italic Latin fixture")
        }
        _ = r.pageEngine(1)
    }
    // A second mark begins immediately, without an extra click in the toolbar.
    r.editSession.selectTool("square")
    r.editSession.styleObjects(fill: .white, changeFill: true)
    r.editSession.styleObjects(width: 0)
    let canvasDocument = r.current
    let firstEditedPage = r.current?.page(at: 1)
    let scrollOrigin = r.clip?.bounds.origin
    for x: CGFloat in [85, 147] {
        r.start(point(x, 162), 1)
        r.drag(point(x + 42, 115))
        r.end()
    }
    test(
        r.current === canvasDocument && firstEditedPage === r.current?.page(at: 1)
            && r.clip?.bounds.origin == scrollOrigin,
        "drawing does not reinstall the PDF, replace the page or move its scroll origin")
    test(
        r.tool == "square" && r.history.count == depth + 2
            && r.current?.page(at: 1)?.annotations.suffix(2).allSatisfy {
                $0.type == "Square" && $0.interiorColor != nil && $0.border?.lineWidth == 0
            } == true, "two consecutive filled rectangles with no border")
    r.undo()
    test(
        r.tool == "square" && r.history.count == depth + 1 && r.drawing.marks.count == 1,
        "undo keeps drawing mode active and restores one pending shape")
    r.undo(true)
    let roundTrip = (try? r.drawing.encoded()).flatMap { PDFDocument(data: $0) }
    let rectangles = roundTrip?.page(at: 1)?.annotations.suffix(2)
    test(
        rectangles?.count == 2
            && rectangles?.allSatisfy {
                $0.type == "Square" && $0.interiorColor != nil && $0.border?.lineWidth == 0
            } == true, "redo and serialization preserve both strokes and zero-width borders")
    r.undo()
    r.editSession.styleObjects(changeFill: true)
    r.cancel()
    test(
        r.tool == "select" && r.selected == nil, "Escape returns to pointer without stale selection after undo")
    reset()
    // Exercise the actual AppKit palette action and its persisted PDF stroke colors.
    r.editSession.selectTool("line")
    let inks = EditColorWell.inks
    let palette = r.palette.colorMenu()
    let row = palette.items.first?.submenu
    test(r.palette.pulldownTarget as? EditColorWell === r.palette && r.palette.pulldownAction != nil
        && row?.presentationStyle == .palette && row?.items.count == 8
        && row?.selectedItems.first?.title == "朱砂" && palette.items.last?.title == "更多颜色…",
        "drawing well opens the eight Clio inks with the original red selected")
    if let row, row.items.count == inks.count, let sheet = r.current?.page(at: 1) {
        for i in inks.indices {
            if i > 0 { row.performActionForItem(at: i) }
            let x = CGFloat(85 + 39 * i)
            r.start(point(x, 118), 1)
            r.drag(point(x + 26, 151))
            r.end()
        }
        let output = (try? r.drawing.encoded()).flatMap { PDFDocument(data: $0) }
        let notes = output?.page(at: 1)?.annotations.suffix(inks.count) ?? []
        test(notes.count == inks.count && zip(notes, inks).allSatisfy { note, ink in
            guard let c = note.color.usingColorSpace(.sRGB) else { return false }
            return note.type == "Line" && abs(c.redComponent - ink.color.redComponent) < 0.005
                && abs(c.greenComponent - ink.color.greenComponent) < 0.005
                && abs(c.blueComponent - ink.color.blueComponent) < 0.005
        }, "palette selections survive drawing, saving and reopening")
        capturePageWithSelection(sheet, box: .null, region: CGRect(x: 73, y: 105, width: 325, height: 59),
            name: "Edit-inks", qa)
    }
    r.editSession.shapeColor = EditColorWell.vermilion
    reset()
    // Click twice at the same point without a mouse move between the clicks.
    do {
        let source = r.current
        let session = r.editSession
        for (tool, startY, endY) in [("line", 110, 165), ("arrow", 165, 110)] {
            session.selectTool(tool)
            r.start(point(115, CGFloat(startY)), 1)
            r.drag(point(170, CGFloat(endY)))
            r.end()
        }
        session.selectTool("erase")
        let crossing = point(142.5, 137.5)
        r.updateEditHover(at: crossing)
        let top = session.eraserTarget?.note?.endLineStyle == .openArrow
        r.start(crossing, 1)
        r.end()
        let lower = r.liveMarks.count == 1 && r.liveMarks.first?.endLineStyle == PDFLineStyle.none
        r.start(crossing, 2)
        r.end()
        test(top && lower && r.liveMarks.isEmpty && source === r.current && session.eraserTarget == nil,
            "rapid erasures at an intersection take only the topmost stroke each time")
        reset()
    }
    // Original PDF text requires new tiles. Display the edited page at the same
    // anchor while PDFKit repaints, and cancel any old frame immediately on undo.
    if let sheet = r.current?.page(at: 1), let layout = r.editSession.pageLayout(for: sheet),
        let run = layout.blocks.filter({ $0.isTextEditable }).flatMap(\.allItems).first(where: {
            r.pdf.bounds.insetBy(dx: 10, dy: 10).contains(point($0.rect.midX, $0.rect.midY))
        }), let anchor = ReadingPosition(r)
    {
        let pos = point(run.rect.midX, run.rect.midY)
        r.editSession.selectTool("erase")
        r.updateEditHover(at: pos)
        let paragraph = r.editSession.eraserTarget?.isParagraph == true
        r.start(pos, 1)
        r.end()
        let frame = r.eraseFrame
        test(paragraph && r.current !== sheet.document && r.bytes != bytes
            && frame?.sublayers?.contains(where: { $0.contents != nil }) == true
            && ReadingPosition(r).map(anchor.near) == true,
            "native text erase covers replacement tiles without shifting the visible document")
        reset()
        test(r.bytes == bytes && r.eraseFrame == nil && frame?.superlayer == nil,
            "undo and tool change discard the stale erasure frame and restore page contents")
    } else { test(false, "visible native text to erase") }
    // Check repeated Square/Circle resizes keep rendered shape bounds locked to note.bounds
    let cleanRegion = CGRect(x: 80, y: 50, width: 320, height: 126)
    if let pClean = r.current?.page(at: 1) {
        r.pdf.go(to: cleanRegion.insetBy(dx: -40, dy: -40), on: pClean)
        r.layoutSubtreeIfNeeded()
        test(
            renderedInkBounds(of: pClean, inside: cleanRegion) == .zero,
            "clean footer margin available for shape and text checks")
    }
    for (shapeTool, shapeType, labelName) in [
        ("square", "Square", "rectangle"),
        ("circle", "Circle", "ellipse"),
    ] {
        r.editSession.selectTool(shapeTool)
        r.start(point(95, 162), 1)
        r.drag(point(195, 112))
        r.end()
        test(
            r.tool == shapeTool && r.selected == nil && r.editSession.bubble == nil,
            "\(r.tool) remains active after drawing")
        r.cancel()
        if let start = r.selected?.box {
            r.start(point(start.midX, start.midY), 1)
            r.drag(point(start.midX + 15, start.midY - 3), flags: .option)
            r.end()
            let moved = r.selected?.box ?? .zero
            test(
                abs(moved.minX - start.minX - 15) < 0.5 && abs(moved.minY - start.minY + 3) < 0.5,
                "dragging a selected hollow \(labelName) from inside moves the shape")
            r.start(point(moved.maxX, moved.midY), 1)
            r.drag(point(moved.maxX + 13, moved.midY + 7))
            r.end()
            let stretched = r.selected?.box ?? .zero
            test(
                abs(stretched.width - moved.width - 13) < 0.5 && abs(stretched.height - moved.height) < 0.5,
                "side handle changes only the width of the \(labelName)")
            if let page = r.selected?.page {
                let crop = page.bounds(for: .cropBox)
                r.start(point(stretched.maxX, stretched.minY), 1)
                r.drag(point(crop.maxX + 600, crop.minY - 400))
                let limited = r.rubber ?? .zero
                test(
                    crop.insetBy(dx: -0.01, dy: -0.01).contains(limited)
                        && abs(limited.minX - stretched.minX) < 0.01
                        && abs(limited.maxY - stretched.maxY) < 0.01
                        && limited.width > stretched.width
                        && abs(limited.width / limited.height - stretched.width / stretched.height) < 0.001,
                    "corner drag stops the \(labelName) at the page edge and keeps the anchor and proportions")
                r.editSession.resetGesture()
            }
        }
        let deltas: [(CGFloat, CGFloat, NSEvent.ModifierFlags)] = [
            (70, 14, .shift),
            (-95, -44, .shift),
            (32, -16, []),
            (-25, 22, .shift),
        ]
        var allMatched = true
        for (step, (dx, dy, flags)) in deltas.enumerated() {
            if step == 2 { r.editSession.chooseColor(.systemBlue) }
            guard let curBox = r.selected?.box else {
                allMatched = false
                break
            }
            // Corner 1 is bottom-right (maxX, minY)
            r.start(point(curBox.maxX, curBox.minY), 1)
            r.drag(point(curBox.maxX + dx, curBox.minY + dy), flags: flags)
            r.end()
            guard let pageNow = r.current?.page(at: 1),
                let note = pageNow.annotations.last(where: { $0.type == shapeType })
            else {
                allMatched = false
                break
            }
            let ink = renderedInkBounds(of: pageNow, inside: cleanRegion)
            let edgeErr = max(
                max(abs(ink.minX - note.bounds.minX), abs(ink.maxX - note.bounds.maxX)),
                max(abs(ink.minY - note.bounds.minY), abs(ink.maxY - note.bounds.maxY)))
            if edgeErr > 1.5 { allMatched = false }
        }
        test(allMatched, "repeated \(labelName) resizes keep visual bounds aligned with selection frame")
        if shapeTool == "circle", let pageNow = r.current?.page(at: 1),
            let note = pageNow.annotations.last(where: { $0.type == shapeType }),
            let boxNow = r.selected?.box
        {
            r.start(point(boxNow.minX, boxNow.midY), 1)
            r.drag(point(boxNow.minX + 35, boxNow.midY + 8), flags: .option)
            captureReader(r, "Edit-live-diff", qa)
            r.editSession.resetGesture()
            captureReader(r, "Edit-shapes", qa)
            capturePageWithSelection(
                pageNow, box: note.bounds, region: cleanRegion, name: "Edit-shapes-page", qa)
        }
        reset()
    }
    // Check new Line, Arrow, Freehand Ink, and Polygon shapes
    for (lineTool, hasArrow, lineLabel) in [
        ("line", false, "line"),
        ("arrow", true, "arrow"),
    ] {
        r.editSession.selectTool(lineTool)
        r.start(point(100, 120), 1)
        r.drag(point(210, 155))
        r.end()
        test(
            r.tool == lineTool && r.selected == nil && r.editSession.bubble == nil,
            "\(r.tool) remains active after drawing")
        r.cancel()
        if let curNote = r.selected?.note, curNote.type == "Line" {
            let p2 = CGPoint(
                x: curNote.bounds.minX + curNote.endPoint.x, y: curNote.bounds.minY + curNote.endPoint.y)
            r.start(point(p2.x, p2.y), 1)
            r.drag(point(245, 95))
            r.end()
            r.editSession.chooseColor(.systemBlue)
            guard let pageNow = r.current?.page(at: 1),
                let updated = pageNow.annotations.last(where: { $0.type == "Line" })
            else {
                test(false, "\(lineLabel) exists after endpoint drag")
                reset()
                continue
            }
            let ink = renderedInkBounds(of: pageNow, inside: cleanRegion)
            let matchesStyle = (updated.endLineStyle != .none) == hasArrow
            test(
                matchesStyle && updated.bounds.insetBy(dx: -2, dy: -2).contains(ink) && !ink.isEmpty,
                "\(lineLabel) draw, endpoint resize, and recolor render cleanly inside bounds")
        } else {
            test(false, "draw \(lineLabel)")
        }
        reset()
    }
    do {
        r.editSession.selectTool("ink")
        r.start(point(100, 130), 1)
        r.drag(point(130, 160))
        r.drag(point(165, 115))
        r.drag(point(205, 150))
        r.end()
        test(
            r.tool == "ink" && r.selected == nil && r.editSession.bubble == nil,
            "\(r.tool) remains active after drawing")
        r.cancel()
        var inkOk = r.selected?.note?.type == "Ink" && (r.selected?.note?.paths?.first?.elementCount ?? 0) > 4
        for (dx, dy, flags) in [(40, 12, .shift), (-30, -25, .shift), (22, -14, [])]
            as [(CGFloat, CGFloat, NSEvent.ModifierFlags)]
        {
            guard let curBox = r.selected?.box else {
                inkOk = false
                break
            }
            r.start(point(curBox.maxX, curBox.minY), 1)
            r.drag(point(curBox.maxX + dx, curBox.minY + dy), flags: flags)
            r.end()
        }
        if let pageNow = r.current?.page(at: 1),
            let note = pageNow.annotations.last(where: { $0.type == "Ink" })
        {
            let ink = renderedInkBounds(of: pageNow, inside: cleanRegion)
            let err = max(
                max(abs(ink.minX - note.bounds.minX), abs(ink.maxX - note.bounds.maxX)),
                max(abs(ink.minY - note.bounds.minY), abs(ink.maxY - note.bounds.maxY)))
            if err > 2.2 { inkOk = false }
        } else {
            inkOk = false
        }
        test(inkOk, "freehand ink draw and repeated resizes stay aligned")
        reset()
    }
    do {
        r.editSession.selectTool("polygon")
        r.start(point(100, 115), 1)
        r.end()
        r.start(point(185, 110), 1)
        r.end()
        r.start(point(160, 165), 1)
        r.end()
        test(
            r.editSession.popPolygonVertex() && r.editSession.polygonPoints.count == 2,
            "backspace removes last polygon vertex")
        r.start(point(155, 165), 1)
        r.end()
        r.start(point(102, 116), 1)
        r.end()
        test(
            r.tool == "polygon" && r.selected == nil && r.editSession.bubble == nil,
            "\(r.tool) remains active after drawing")
        r.cancel()
        var polyOk = r.selected?.note?.type == "Ink" && r.tool == "select"
        for (dx, dy, flags) in [(30, 10, .shift), (-25, -20, [])]
            as [(CGFloat, CGFloat, NSEvent.ModifierFlags)]
        {
            guard let curBox = r.selected?.box else {
                polyOk = false
                break
            }
            r.start(point(curBox.maxX, curBox.minY), 1)
            r.drag(point(curBox.maxX + dx, curBox.minY + dy), flags: flags)
            r.end()
        }
        if let pageNow = r.current?.page(at: 1),
            let note = pageNow.annotations.last(where: { $0.type == "Ink" })
        {
            let ink = renderedInkBounds(of: pageNow, inside: cleanRegion)
            let err = max(
                max(abs(ink.minX - note.bounds.minX), abs(ink.maxX - note.bounds.maxX)),
                max(abs(ink.minY - note.bounds.minY), abs(ink.maxY - note.bounds.maxY)))
            if err > 2.2 { polyOk = false }
        } else {
            polyOk = false
        }
        test(polyOk, "polygon draw, close near start, and resize align cleanly")
        reset()
    }
    // Capture showcase of all basic shapes together cleanly inside footer margin
    do {
        r.editSession.selectTool("square")
        r.start(point(85, 160), 1)
        r.drag(point(130, 120))
        r.end()
        r.editSession.selectTool("circle")
        r.start(point(142, 160), 1)
        r.drag(point(187, 120))
        r.end()
        r.editSession.selectTool("line")
        r.start(point(198, 122), 1)
        r.drag(point(242, 158))
        r.end()
        r.editSession.selectTool("arrow")
        r.start(point(252, 122), 1)
        r.drag(point(296, 158))
        r.end()
        r.editSession.selectTool("ink")
        r.start(point(305, 125), 1)
        r.drag(point(320, 158))
        r.drag(point(335, 125))
        r.drag(point(348, 155))
        r.end()
        r.editSession.selectTool("polygon")
        r.start(point(358, 122), 1)
        r.end()
        r.start(point(392, 122), 1)
        r.end()
        r.start(point(375, 160), 1)
        r.end()
        r.start(point(358, 122), 1)
        r.end()
        if let pageNow = r.current?.page(at: 1) {
            capturePageWithSelection(
                pageNow, box: r.selected?.box ?? .zero, region: cleanRegion, name: "Edit-all-shapes-page", qa)
            let session = r.editSession
            let before = r.drawing
            let original = r.current
            let view = r.pdf.documentView
            let top = r.clip?.bounds.origin
            let order = pageNow.annotations.map(\.type)
            let snap = (try? before.encoded())
            session.selectTool("erase")
            r.updateEditHover(at: point(106, 140))
            r.start(point(106, 140), 1)
            r.end()
            test(session.eraserTarget == nil && pageNow.annotations.count == order.count,
                "eraser ignores the hollow center of a rectangle")
            let spots = [(85, 138), (187, 140), (220, 140), (274, 140), (305, 125), (374, 122)]
            var correct = true
            for (i, spot) in spots.enumerated() {
                r.updateEditHover(at: point(CGFloat(spot.0), CGFloat(spot.1)))
                if !r.liveMarks.indices.contains(i) || session.eraserTarget?.note !== r.liveMarks[i] {
                    correct = false
                }
            }
            test(correct && session.parts.isEmpty, "eraser previews the exact mark for all six drawing tools")
            let here = point(274, 140)
            r.updateEditHover(at: here)
            test(PageCanvas.eraserCursor.hotSpot == CGPoint(x: 5, y: 19),
                "eraser hotspot is in the clear ring, off the icon")
            r.start(here, 1)
            r.end()
            let after = r.drawing
            let saved = (try? after.encoded()).flatMap { PDFDocument(data: $0) }
            let expected = order.enumerated().filter { $0.offset != order.count - 3 }.map(\.element)
            test(session.eraserTarget == nil && r.tool == "erase" && r.selected == nil
                && pageNow.annotations.map(\.type) == expected && after.baseID == before.baseID
                && after.marks.count == 5 && saved?.page(at: 1)?.annotations.map(\.type) == expected
                && (try? before.encoded()) == snap,
                "erase the hovered arrow in place and invalidate only the current drawing cache")
            r.undo()
            let orderOK = pageNow.annotations.map(\.type) == order && r.liveMarks.count == 6
                && r.liveMarks[3].endLineStyle == .openArrow
            r.undo(true)
            test(orderOK && pageNow.annotations.map(\.type) == expected
                && r.current === original && r.pdf.documentView === view && r.clip?.bounds.origin == top,
                "undo and redo a non-last erase without changing layer order, tiles or scroll")
            r.updateEditHover(at: point(85, 138))
            r.cancel()
            test(session.eraserTarget == nil && r.tool == "select", "Escape removes the eraser preview")
            if let snap {
                let reopened = Reader()
                _ = reopened.load(snap, page: 1)
                reopened.toggleEditing()
                reopened.layoutSubtreeIfNeeded()
                reopened.go(1)
                reopened.fit("page")
                let source = reopened.current
                let tileView = reopened.pdf.documentView
                if let fresh = source?.page(at: 1) {
                    let pos = reopened.pdf.convert(CGPoint(x: 274, y: 140), from: fresh)
                    reopened.editSession.selectTool("erase")
                    reopened.updateEditHover(at: pos)
                    reopened.start(pos, 1)
                    reopened.end()
                    let file = (try? reopened.completePDF()).flatMap { PDFDocument(data: $0) }
                    test(reopened.current === source && reopened.pdf.documentView === tileView
                        && fresh.annotations.map(\.type) == expected
                        && file?.page(at: 1)?.annotations.map(\.type) == expected,
                        "erase an already saved arrow without replacing the PDF or its tiles")
                    reopened.undo()
                    test(reopened.current?.page(at: 1)?.annotations.map(\.type) == order,
                        "undo a saved annotation erasure restores all objects")
                } else { test(false, "open saved drawings for erasing") }
            }
        }
        reset()
    }
    if let pageNow = r.current?.page(at: 1) {
        r.pdf.go(to: cleanRegion.insetBy(dx: -40, dy: -40), on: pageNow)
        r.layoutSubtreeIfNeeded()
        r.editSession.addText(pageNow, CGPoint(x: 110, y: 135))
        if let d = r.editSession.draft, let editor = r.editSession.editor {
            let publicFont = !d.font.fontName.hasPrefix(".")
            editor.string = "对齐测试"
            r.editSession.textDidChange(Notification(name: NSText.didChangeNotification, object: editor))
            let boxScreen = r.pdf.convert(d.textBounds(), from: pageNow)
            let scrollHostFrame = r.scrollHost.convert(d.scroll.frame, to: r)
            let boxInReader = r.pdf.convert(boxScreen, to: r)
            let textStartDelta = abs(
                (scrollHostFrame.minX + editor.textContainerInset.width)
                    - (boxInReader.minX + 2 * r.pdf.scaleFactor))
            captureReader(r, "Edit-inline", qa)
            let committed = r.commitInlineIfNeeded()
            if committed, let curPage = r.current?.page(at: 1),
                let note = curPage.annotations.last(where: {
                    $0.type == "FreeText" && $0.contents == "对齐测试"
                })
            {
                let ink = renderedInkBounds(of: curPage, inside: note.bounds.insetBy(dx: -4, dy: -4))
                let leftGap = ink.minX - note.bounds.minX
                let rightGap = note.bounds.maxX - ink.maxX
                let topGap = note.bounds.maxY - ink.maxY
                let botGap = ink.minY - note.bounds.minY
                captureReader(r, "Edit-freetext", qa)
                capturePageWithSelection(
                    curPage, box: note.bounds, region: note.bounds.insetBy(dx: -36, dy: -24),
                    name: "Edit-freetext-page", qa)
                test(
                    publicFont && textStartDelta <= 2.5 && note.bounds.width < 95
                        && abs(leftGap - rightGap) <= 3.5 && abs(topGap - botGap) <= 4.5,
                    "new FreeText inline box and committed bounds align proportionally with text")
            } else {
                test(false, "commit aligned FreeText box")
            }
            reset()
        } else {
            test(false, "open inline text box")
        }
    }
    if let eng1 = r.pageEngine(1),
        let headingRun = r.objects.first(where: { $0.kind == 1 && eng1.text($0).contains("附近") }),
        let pageNow = r.current?.page(at: 1)
    {
        let headingRegion = CGRect(x: 92, y: 675, width: 170, height: 48)
        let beforeInk = renderedInkBounds(of: pageNow, inside: headingRegion)
        r.replaceText(headingRun, on: pageNow, with: "编辑后的中文")
        if let updatedPage = r.current?.page(at: 1) {
            let afterInk = renderedInkBounds(of: updatedPage, inside: headingRegion)
            test(
                abs(afterInk.midY - beforeInk.midY) <= 2.5 && abs(afterInk.maxY - beforeInk.maxY) <= 3.0,
                "replaced heading text aligns vertically with original line")
        } else {
            test(false, "replaced heading page")
        }
        reset()
    }
    test(
        r.bytes == bytes && r.current?.page(at: 1)?.string == originalText,
        "multi-object undo restores original bytes")
    pdfEditOverhaulChecks(r, qa: qa)
}
