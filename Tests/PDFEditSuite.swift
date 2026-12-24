import AppKit
import CoreText
import PDFKit

private func makeAcademicPaperFixture() -> Data? {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 612, height: 792)
    guard let consumer = CGDataConsumer(data: data),
        let ctx = CGContext(consumer: consumer, mediaBox: &media, nil),
        let cjk = NSFont(name: "STSongti-SC-Regular", size: 11),
        let cjkBold = NSFont(name: "STSongti-SC-Bold", size: 11),
        let latin = NSFont(name: "TimesNewRomanPSMT", size: 11),
        let latinBold = NSFont(name: "TimesNewRomanPS-BoldMT", size: 11),
        let mathItalic = NSFont(name: "TimesNewRomanPS-ItalicMT", size: 11),
        let smallNum = NSFont(name: "Helvetica", size: 8.5),
        let smallSub = NSFont(name: "TimesNewRomanPS-ItalicMT", size: 7.5)
    else { return nil }

    let ink = NSColor(srgbRed: 0.12, green: 0.16, blue: 0.22, alpha: 1)
    let linkColor = NSColor(srgbRed: 0.08, green: 0.42, blue: 0.72, alpha: 1)
    let tintBG = NSColor(srgbRed: 0.96, green: 0.95, blue: 0.91, alpha: 1)

    ctx.beginPDFPage(nil)
    // Tinted paper background to test true transparent masking.
    ctx.setFillColor(tintBG.cgColor)
    ctx.fill(media)
    ctx.textMatrix = .identity

    func draw(_ s: String, font: NSFont, x: CGFloat, y: CGFloat, color: NSColor = ink) {
        ctx.textPosition = CGPoint(x: x, y: y)
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]))
        CTLineDraw(line, ctx)
    }

    // Header & footer
    draw("计算流体力学学报", font: smallNum, x: 56, y: 756, color: .gray)
    draw("第12卷", font: smallNum, x: 520, y: 756, color: .gray)
    ctx.setStrokeColor(NSColor.gray.cgColor)
    ctx.setLineWidth(0.5)
    ctx.strokeLineSegments(between: [CGPoint(x: 56, y: 749), CGPoint(x: 556, y: 749)])
    draw("1", font: smallNum, x: 304, y: 28, color: .gray)

    // Left margin line numbers (426..431)
    for (idx, num) in (426...431).enumerated() {
        draw("\(num)", font: smallNum, x: 24, y: 690 - CGFloat(idx) * 20, color: .gray)
    }

    // Left column: mixed single-line CJK + English + numbers ("到 1/16，长轴倾角由 17° 增至 39.5°。")
    let mixedSingle = NSMutableAttributedString()
    mixedSingle.append(NSAttributedString(string: "到 ", attributes: [.font: cjk, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: "1/16", attributes: [.font: latin, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: "，长轴倾角由 ", attributes: [.font: cjk, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: "17°", attributes: [.font: latin, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: " 增至 ", attributes: [.font: cjk, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: "39.5°", attributes: [.font: latin, .foregroundColor: ink]))
    mixedSingle.append(NSAttributedString(string: "。", attributes: [.font: cjk, .foregroundColor: ink]))
    ctx.textPosition = CGPoint(x: 56, y: 690)
    CTLineDraw(CTLineCreateWithAttributedString(mixedSingle), ctx)

    // Left column paragraph with bold mixed English run (2 lines)
    let p1l1 = NSMutableAttributedString()
    p1l1.append(NSAttributedString(string: "在二维模拟中 ", attributes: [.font: cjk, .foregroundColor: ink]))
    p1l1.append(NSAttributedString(string: "Navier-Stokes", attributes: [.font: latinBold, .foregroundColor: ink]))
    p1l1.append(NSAttributedString(string: " 方程给出了完整速度场", attributes: [.font: cjk, .foregroundColor: ink]))
    ctx.textPosition = CGPoint(x: 56, y: 642)
    CTLineDraw(CTLineCreateWithAttributedString(p1l1), ctx)
    draw("与压力分布的数值近似结果。", font: cjk, x: 56, y: 625)

    // Left column second paragraph (below p1, used for linked reflow test)
    draw("随后的网格收敛性分析表明，在边界", font: cjk, x: 56, y: 582)
    draw("层加密网格可显著降低误差，详见", font: cjk, x: 56, y: 565)
    draw("第2节", font: cjk, x: 222, y: 565, color: linkColor)
    draw("。", font: cjk, x: 252, y: 565)

    // Left column paragraph containing inline math atom (χ_b, |ξ| ≤ 1.5)
    draw("系数", font: cjk, x: 56, y: 512)
    draw("χ", font: mathItalic, x: 82, y: 512)
    draw("b", font: smallSub, x: 89, y: 509)
    draw("在区间", font: cjk, x: 96, y: 512)
    draw("≤ 1.5", font: mathItalic, x: 132, y: 512)
    draw("内保持常数。", font: cjk, x: 162, y: 512)

    // Display equation in left column (barrier for linked reflow)
    draw("α + β = γ", font: mathItalic, x: 108, y: 455)
    draw("(1)", font: latin, x: 245, y: 455)

    // Caption + Figure inside left column
    ctx.setFillColor(NSColor(srgbRed: 0.28, green: 0.48, blue: 0.46, alpha: 0.22).cgColor)
    ctx.fill(CGRect(x: 62, y: 310, width: 196, height: 95))
    ctx.setStrokeColor(NSColor(srgbRed: 0.2, green: 0.35, blue: 0.34, alpha: 1).cgColor)
    ctx.stroke(CGRect(x: 62, y: 310, width: 196, height: 95))
    draw("图 2:", font: cjkBold, x: 78, y: 292)
    draw("复杂边界绕流的速度分布图", font: cjk, x: 106, y: 292)

    // Right column: untouched paragraph + 3-line academic table
    draw("右栏内容应当在编辑左栏时保持完全", font: cjk, x: 332, y: 690)
    draw("不变，任何像素和字形均不得受影响。", font: cjk, x: 332, y: 673)

    // Three-line table in right column
    ctx.setStrokeColor(ink.cgColor)
    ctx.setLineWidth(1.0)
    ctx.strokeLineSegments(between: [
        CGPoint(x: 332, y: 615), CGPoint(x: 545, y: 615),
        CGPoint(x: 332, y: 593), CGPoint(x: 545, y: 593),
        CGPoint(x: 332, y: 545), CGPoint(x: 545, y: 545),
    ])
    draw("网格", font: cjkBold, x: 344, y: 600)
    draw("节点数", font: cjkBold, x: 416, y: 600)
    draw("误差", font: cjkBold, x: 492, y: 600)
    draw("粗网格", font: cjk, x: 344, y: 575)
    draw("1200", font: latin, x: 416, y: 575)
    draw("0.041", font: latin, x: 492, y: 575)
    draw("细网格", font: cjk, x: 344, y: 556)
    draw("4800", font: latin, x: 416, y: 556)
    draw("0.011", font: latin, x: 492, y: 556)

    // Embedded raster image in right column lower area (for 0.7.4 unified object test)
    if let imgCtx = CGContext(
        data: nil, width: 24, height: 24, bitsPerComponent: 8, bytesPerRow: 96,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    {
        imgCtx.setFillColor(NSColor(srgbRed: 0.25, green: 0.45, blue: 0.55, alpha: 1).cgColor)
        imgCtx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        if let cgImg = imgCtx.makeImage() {
            ctx.draw(cgImg, in: CGRect(x: 332, y: 400, width: 48, height: 48))
        }
    }

    ctx.endPDFPage()
    ctx.closePDF()

    guard let doc = PDFDocument(data: data as Data), let page = doc.page(at: 0) else {
        return data as Data
    }
    let link = PDFAnnotation(
        bounds: CGRect(x: 222, y: 562, width: 30, height: 14), forType: .link, withProperties: nil)
    link.destination = PDFDestination(page: page, at: CGPoint(x: 56, y: 690))
    page.addAnnotation(link)
    // PDFKit drops explicit QuadPoints on newly created links.
    guard let bytes = doc.dataRepresentation(), let pdf = PDFObjects(bytes, 0),
        let note = FPDFPage_GetAnnot(pdf.page, 0) else { return nil }
    let quad: [Float] = [222, 576, 252, 576, 222, 562, 252, 562]
    let added = FPDFAnnot_AppendAttachmentPoints(note, quad) != 0
    FPDFPage_CloseAnnot(note)
    return added ? pdf.savedCopy() : nil
}

private func renderPageRGB(_ data: Data, pageIndex: Int = 0, scale: CGFloat = 1) -> (Data, Int, Int)? {
    guard let doc = PDFDocument(data: data), let page = doc.page(at: pageIndex) else { return nil }
    let crop = page.bounds(for: .cropBox)
    let w = max(1, Int(ceil(crop.width * scale)))
    let h = max(1, Int(ceil(crop.height * scale)))
    let stride = w * 4
    var buf = Data(count: stride * h)
    let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ptr = raw.baseAddress,
            let ctx = CGContext(
                data: ptr, width: w, height: h, bitsPerComponent: 8, bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -crop.minX, y: -crop.minY)
        page.draw(with: .cropBox, to: ctx)
        return true
    }
    return ok ? (buf, w, h) : nil
}

private func diffPixels(
    _ a: (Data, Int, Int), _ b: (Data, Int, Int), cropHeight: CGFloat, region: CGRect, scale: CGFloat = 1
) -> Int {
    guard a.1 == b.1 && a.2 == b.2 else { return Int.max }
    let w = a.1
    let h = a.2
    let x0 = max(0, Int(floor(region.minX * scale)))
    let x1 = min(w - 1, Int(ceil(region.maxX * scale)))
    let y0 = max(0, Int(floor((cropHeight - region.maxY) * scale)))
    let y1 = min(h - 1, Int(ceil((cropHeight - region.minY) * scale)))
    guard x1 >= x0, y1 >= y0 else { return 0 }
    var diffs = 0
    a.0.withUnsafeBytes { ra in
        b.0.withUnsafeBytes { rb in
            let pa = ra.bindMemory(to: UInt8.self)
            let pb = rb.bindMemory(to: UInt8.self)
            for y in y0...y1 {
                for x in x0...x1 {
                    let i = (y * w + x) * 4
                    if abs(Int(pa[i]) - Int(pb[i])) > 2
                        || abs(Int(pa[i + 1]) - Int(pb[i + 1])) > 2
                        || abs(Int(pa[i + 2]) - Int(pb[i + 2])) > 2
                    {
                        diffs += 1
                    }
                }
            }
        }
    }
    return diffs
}

private func makeMinimalTaggedPDF() -> Data {
    // Valid PDF 1.4 with /StructTreeRoot containing two distinct /P paragraphs via MCIDs 0 and 1.
    var objects = [String]()
    objects.append("1 0 obj\n<< /Type /Catalog /Pages 2 0 R /StructTreeRoot 5 0 R /MarkInfo << /Marked true >> >>\nendobj\n")
    objects.append("2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n")
    objects.append("3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 300] /Resources << /Font << /F1 4 0 R >> >> /Contents 8 0 R /StructParents 0 >>\nendobj\n")
    objects.append("4 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n")
    objects.append("5 0 obj\n<< /Type /StructTreeRoot /K [6 0 R 7 0 R] /ParentTree << /Nums [0 [6 0 R 7 0 R]] >> >>\nendobj\n")
    objects.append("6 0 obj\n<< /Type /StructElem /S /P /P 5 0 R /Pg 3 0 R /K 0 >>\nendobj\n")
    objects.append("7 0 obj\n<< /Type /StructElem /S /P /P 5 0 R /Pg 3 0 R /K 1 >>\nendobj\n")
    let stream =
        "/P <</MCID 0>> BDC BT /F1 12 Tf 40 240 Td (First tagged paragraph.) Tj ET EMC\n"
        + "/P <</MCID 1>> BDC BT /F1 12 Tf 40 222 Td (Second tagged paragraph.) Tj ET EMC\n"
    objects.append("8 0 obj\n<< /Length \(stream.utf8.count) >>\nstream\n\(stream)endstream\nendobj\n")
    var out = "%PDF-1.4\n"
    var offsets = [0]
    for obj in objects {
        offsets.append(out.utf8.count)
        out += obj
    }
    let xrefPos = out.utf8.count
    out += "xref\n0 \(objects.count + 1)\n"
    out += "0000000000 65535 f \n"
    for off in offsets.dropFirst() {
        out += String(format: "%010d 00000 n \n", off)
    }
    out += "trailer\n<< /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(xrefPos)\n%%EOF\n"
    return Data(out.utf8)
}

private func makeLargeMultiPagePDF(pageCount: Int) -> Data {
    let data = NSMutableData()
    var media = CGRect(x: 0, y: 0, width: 595, height: 842)
    guard let consumer = CGDataConsumer(data: data),
        let ctx = CGContext(consumer: consumer, mediaBox: &media, nil),
        let font = NSFont(name: "Helvetica", size: 11)
    else { return Data() }
    for p in 0..<pageCount {
        ctx.beginPDFPage(nil)
        ctx.textMatrix = .identity
        for row in 0..<24 {
            let y = 780 - CGFloat(row) * 28
            ctx.textPosition = CGPoint(x: 54, y: y)
            CTLineDraw(
                CTLineCreateWithAttributedString(
                    NSAttributedString(
                        string: "Page \(p + 1) line \(row + 1): benchmark paragraph text for layout analysis.",
                        attributes: [.font: font])),
                ctx)
        }
        ctx.endPDFPage()
    }
    ctx.closePDF()
    return data as Data
}

@MainActor func pdfEditOverhaulChecks(_ existing: Reader, qa: URL?) {
    // Test 1: Academic fixture whole-page layout, click-invariance, mixed single line,
    // line numbers, column isolation, table & equation barriers, caption prefix isolation.
    guard let paperBytes = makeAcademicPaperFixture() else {
        test(false, "build dense academic paper fixture")
        return
    }
    let pr = Reader()
    pr.frame = CGRect(x: 0, y: 0, width: 900, height: 650)
    pr.layoutSubtreeIfNeeded()
    guard pr.load(paperBytes), let page = pr.current?.page(at: 0), let eng = pr.pageEngine(0) else {
        test(false, "load dense academic paper fixture")
        return
    }
    pr.toggleEditing()
    guard let layout = pr.editSession.pageLayout(for: page) else {
        test(false, "analyze dense academic paper layout")
        return
    }
    test(layout.columns.count == 2, "layout detects two columns on dense academic fixture")
    test(
        layout.blocks.filter { $0.kind == .lineNumber }.count >= 4,
        "layout isolates left-margin line numbers from body paragraphs")
    test(
        layout.blocks.contains { $0.kind == .table },
        "layout detects three-line academic table as protected barrier")
    test(
        layout.blocks.contains { $0.kind == .formula },
        "layout detects display equation as protected barrier")
    test(
        layout.blocks.contains { $0.kind == .figure },
        "layout detects figure cluster as protected barrier")

    // Single-line mixed CJK + English + numbers stays ONE unified paragraph!
    let mixedRuns = pr.objects.filter {
        $0.kind == 1 && $0.rect.midY > 685 && $0.rect.midY < 710 && $0.rect.midX > 45 && $0.rect.midX < 280
    }
    let mixedBlocks = Set(mixedRuns.compactMap { layout.block(forRun: $0.id)?.id })
    test(
        mixedRuns.count >= 3 && mixedBlocks.count == 1,
        "single-line mixed CJK, English, fractions, and degree numbers unify into one paragraph")

    // Click-invariance: clicking CJK or bold English run in paragraph 1 returns identical block ID.
    let p1Runs = pr.objects.filter {
        $0.kind == 1 && $0.rect.midX > 45 && $0.rect.midX < 280 && $0.rect.midY > 620 && $0.rect.midY < 655
    }
    let p1BlockIDs = Set(p1Runs.compactMap { layout.block(forRun: $0.id)?.id })
    test(
        p1Runs.count >= 3 && p1BlockIDs.count == 1,
        "clicking any character in mixed-style paragraph resolves to identical block")

    // Caption prefix ("图 2:") stays protected outside caption editable runs.
    if let capBlock = layout.blocks.first(where: { $0.kind == .caption }) {
        let prefixTexts = capBlock.captionPrefixIDs.compactMap { id in
            pr.objects.first(where: { $0.id == id }).map { eng.text($0) }
        }.joined()
        test(prefixTexts.contains("2:"), "caption prefix label stays isolated from editable caption body")
    } else {
        test(false, "caption block detected with protected prefix")
    }

    // Inline math atom (χ_b / ≤ 1.5) detected inside paragraph line.
    if let mathLineBlock = layout.blocks.first(where: { b in
        b.isTextEditable && b.lines.contains { !$0.inlineAtoms.isEmpty }
    }) {
        test(true, "inline math cluster recognized as protected atom inside body paragraph")

        // Test 5: Inline math protection — edit text BEFORE atom & commit, atom translates cleanly!
        let beforeText = mathLineBlock.lines[0].inlineAtoms[0].rawText
        let beforeRun = mathLineBlock.lines[0].inlineAtoms[0].runs[0]
        let beforeAtomX = beforeRun.rect.minX
        pr.editSession.select([
            ObjectSelection(
                page: page, item: mathLineBlock.allItems.first, runs: mathLineBlock.allItems,
                blockID: mathLineBlock.id, note: nil, box: mathLineBlock.bounds)
        ])
        pr.editSession.beginText()
        if let d = pr.editSession.draft {
            let replaced = d.view.string.replacingOccurrences(of: "系数", with: "衰减系数")
            d.view.string = replaced
            d.restoredChanges = true
            let ok = pr.commitInlineIfNeeded()
            let afterPage = PDFDocument(data: pr.bytes)?.page(at: 0)
            let afterEng = pr.pageEngine(0)
            if ok, let qa { try? pr.bytes.write(to: qa.appendingPathComponent("Academic-atom.pdf")) }
            let movedAtom = pr.objects.first {
                $0.kind == 1 && afterEng?.text($0).contains(String(beforeText.prefix(1))) == true
                    && $0.rect.midY > 502 && $0.rect.midY < 524
            }
            if !ok { pr.editSession.stopTyping() }
            test(
                ok && afterPage?.string?.contains("衰减系数") == true
                    && (movedAtom?.rect.minX ?? 0) > beforeAtomX + 8,
                "editing before protected inline math atom reflows atom rightward while keeping its PDF glyph")
            if ok { pr.undo() }
        } else {
            test(false, "open inline math paragraph draft")
        }
    } else {
        test(false, "inline math cluster detected in academic fixture")
    }

    // Test 2: Tagged PDF structure tree parsing & paragraph separation.
    let taggedBytes = makeMinimalTaggedPDF()
    if let te = PDFObjects(taggedBytes, 0), let tdoc = PDFDocument(data: taggedBytes),
        let tpage = tdoc.page(at: 0)
    {
        let tags = te.structTags()
        let items = te.items()
        let tlayout = PageLayout.analyze(engine: te, objects: items, page: tpage, revisionID: UUID())
        let pBlocks = tlayout.blocks.filter { $0.kind == .paragraph }
        test(
            tags.count == 2 && pBlocks.count == 2,
            "Tagged PDF structure tree separates consecutive /P elements cleanly")
    } else {
        test(false, "load minimal tagged PDF fixture")
    }

    // Test 3: Pixel-diff untouched-region integrity after single-word edit.
    if let freshPage = pr.current?.page(at: 0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let p1ID = p1BlockIDs.first,
        lay.blocks.indices.contains(p1ID)
    {
        let beforeRender = renderPageRGB(pr.bytes)
        let block = lay.blocks[p1ID]
        pr.editSession.select([
            ObjectSelection(
                page: freshPage, item: block.allItems.first, runs: block.allItems,
                blockID: block.id, note: nil, box: block.bounds)
        ])
        pr.editSession.beginText()
        if let d = pr.editSession.draft {
            let orig = d.view.string
            d.view.string = orig.replacingOccurrences(of: "近似", with: "计算")
            let ok = pr.commitInlineIfNeeded()
            let afterRender = renderPageRGB(pr.bytes)
            if let b = beforeRender, let a = afterRender {
                let rightDiffs = diffPixels(a, b, cropHeight: 792, region: CGRect(x: 320, y: 500, width: 250, height: 220))
                let figDiffs = diffPixels(a, b, cropHeight: 792, region: CGRect(x: 55, y: 300, width: 220, height: 115))
                test(
                    ok && rightDiffs == 0 && figDiffs == 0,
                    "editing one word produces zero pixel changes in untouched column, table, and figure")
            } else {
                test(false, "render page pixel diff")
            }
            if !ok { pr.editSession.stopTyping() }
            if ok { pr.undo() }
        }
    }

    // Test 4: True transparent backdrop masking preserves tinted paper background.
    if let freshPage = pr.current?.page(at: 0),
        let engNow = pr.pageEngine(0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let mixedBlock = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 675 && $0.bounds.minX < 280 })
    {
        let maskRect = mixedBlock.bounds.insetBy(dx: -2, dy: -2)
        if let cg = engNow.renderRegion(
            maskRect, cropBox: freshPage.bounds(for: .cropBox), scale: 2, hiding: mixedBlock.runIDs)
        {
            let rep = NSBitmapImageRep(cgImage: cg)
            let sample = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?
                .usingColorSpace(.sRGB)
            let isTintedPaper =
                (sample?.redComponent ?? 0) > 0.90 && (sample?.blueComponent ?? 1) < 0.95
                && (sample?.redComponent ?? 0) - (sample?.blueComponent ?? 0) > 0.02
            test(
                isTintedPaper,
                "transparent backdrop masking removes original glyphs while preserving tinted paper color")
        } else {
            test(false, "render transparent backdrop image")
        }
    }

    // Test 6 & 7: 10x consecutive edit-save-reopen drift check + multi-font searchability.
    if let freshPage = pr.current?.page(at: 0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let p1 = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 615 && $0.bounds.maxY < 660 && $0.bounds.minX < 200 })
    {
        let origLeft = p1.bounds.minX
        let origTopY = p1.lines[0].baseline
        var allOK = true
        var pr = Reader()
        guard pr.load(paperBytes) else { test(false, "reload paper fixture"); return }
        pr.toggleEditing()
        var lastToken = ""
        for iter in 1...10 {
            guard let curPage = pr.current?.page(at: 0),
                let curLay = pr.editSession.pageLayout(for: curPage),
                let target = curLay.blocks.first(where: {
                    $0.isTextEditable && abs($0.bounds.minX - origLeft) < 6 && $0.bounds.maxY > 625 && $0.bounds.maxY < 660
                })
            else {
                allOK = false
                break
            }
            pr.editSession.select([
                ObjectSelection(
                    page: curPage, item: target.allItems.first, runs: target.allItems,
                    blockID: target.id, note: nil, box: target.bounds)
            ])
            pr.editSession.beginText()
            guard let d = pr.editSession.draft else {
                allOK = false
                break
            }
            let nextToken = "第\(iter)轮"
            let range = (d.view.string as NSString).range(of: lastToken.isEmpty ? "近似" : lastToken)
            guard range.location != NSNotFound else { allOK = false; break }
            d.view.textStorage?.replaceCharacters(in: range, with: nextToken)
            lastToken = nextToken
            d.restoredChanges = true
            guard pr.commitInlineIfNeeded() else { allOK = false; break }
            var data = pr.bytes
            if let file = qa?.appendingPathComponent("Academic-repeat.pdf") {
                do {
                    try data.write(to: file, options: .atomic)
                    data = try Data(contentsOf: file)
                } catch { allOK = false; break }
            }
            pr = Reader()
            guard pr.load(data), let reloaded = pr.current?.page(at: 0),
                let str = reloaded.string,
                str.contains(nextToken) && str.contains("Navier-Stokes")
            else {
                allOK = false
                break
            }
            pr.toggleEditing()
        }
        if !allOK { pr.editSession.stopTyping() }
        if let finalPage = pr.current?.page(at: 0),
            let finalLay = pr.editSession.pageLayout(for: finalPage),
            let finalP1 = finalLay.blocks.first(where: {
                $0.isTextEditable && abs($0.bounds.minX - origLeft) < 6 && $0.bounds.maxY > 625 && $0.bounds.maxY < 660
            })
        {
            let driftX = abs(finalP1.bounds.minX - origLeft)
            let driftY = abs(finalP1.lines[0].baseline - origTopY)
            test(
                allOK && driftX < 1.2 && driftY < 1.2,
                "10x consecutive mixed-style edit-save-reopen cycles keep text searchable and drift < 1.2pt")
        } else {
            test(false, "10x consecutive edit-save-reopen layout check")
        }
    }

    // Test 8: Smart Reflow (Fixed rejects overflow; Linked shifts sibling + Link down and pauses at barrier).
    if let freshPage = pr.current?.page(at: 0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let p1 = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 615 && $0.bounds.maxY < 660 && $0.bounds.minX < 200 }),
        let p2 = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 555 && $0.bounds.maxY < 600 && $0.bounds.minX < 200 })
    {
        let p2OrigY = p2.bounds.maxY
        let origLinkY = freshPage.annotations.first { $0.type == "Link" }?.bounds.minY ?? 0
        pr.editSession.reflowMode = .linked
        pr.editSession.select([
            ObjectSelection(
                page: freshPage, item: p1.allItems.first, runs: p1.allItems,
                blockID: p1.id, note: nil, box: p1.bounds)
        ])
        pr.editSession.beginText()
        if let d = pr.editSession.draft {
            let expanded = d.view.string + "此外补充一行新的说明文字验证同栏段落联动效果。"
            d.view.string = expanded
            d.restoredChanges = true
            let ok = pr.commitInlineIfNeeded()
            if let afterPage = pr.current?.page(at: 0),
                let afterLay = pr.editSession.pageLayout(for: afterPage),
                let afterP2 = afterLay.blocks.first(where: {
                    $0.isTextEditable && $0.bounds.minX < 100 && $0.bounds.midY > 525 && $0.bounds.midY < 580
                })
            {
                let afterLinkY = afterPage.annotations.first { $0.type == "Link" }?.bounds.minY ?? 0
                test(
                    ok && afterP2.bounds.maxY < p2OrigY - 10 && afterLinkY < origLinkY - 10,
                    "linked reflow pushes same-column sibling paragraph and its internal link downward")
            } else {
                test(false, "linked reflow shifted sibling lookup")
            }
            if !ok { pr.editSession.stopTyping() }
            if ok { pr.undo() }
        }
        // Barrier pause test: huge text hits display equation barrier cleanly without modifying document.
        if let p = pr.current?.page(at: 0),
            let l = pr.editSession.pageLayout(for: p),
            let b = l.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 615 && $0.bounds.maxY < 660 && $0.bounds.minX < 200 })
        {
            let bytesBefore = pr.bytes
            pr.editSession.select([
                ObjectSelection(
                    page: p, item: b.allItems.first, runs: b.allItems,
                    blockID: b.id, note: nil, box: b.bounds)
            ])
            pr.editSession.beginText()
            if let d = pr.editSession.draft {
                d.view.string = String(repeating: "超长学术论证文字触发公式边界保护。", count: 14)
                d.restoredChanges = true
                let rejected = !pr.commitInlineIfNeeded()
                test(
                    rejected && pr.bytes == bytesBefore && d.lastReflowPlan?.blockedBy != nil,
                    "linked reflow pauses cleanly at display equation barrier without corrupting page")
                pr.editSession.stopTyping()
            }
        }
        pr.editSession.reflowMode = .fixed
    }

    // Test 9: LocalFormatBar visibility & sub-range bold/color persistence + manual Merge/Split.
    if let freshPage = pr.current?.page(at: 0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let p1 = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 615 && $0.bounds.maxY < 660 && $0.bounds.minX < 200 })
    {
        pr.editSession.select([
            ObjectSelection(
                page: freshPage, item: p1.allItems.first, runs: p1.allItems,
                blockID: p1.id, note: nil, box: p1.bounds)
        ])
        pr.editSession.beginText()
        if let d = pr.editSession.draft {
            d.view.setSelectedRange(NSRange(location: 0, length: 3))
            pr.editSession.textViewDidChangeSelection(
                Notification(name: NSTextView.didChangeSelectionNotification, object: d.view))
            let barVisible = pr.editSession.localFormatBar.map {
                !$0.isHidden && !$0.frame.isEmpty && pr.scrollHost.bounds.contains($0.frame)
            } ?? false
            pr.editSession.applyLocalColor(.systemRed)
            let committed = pr.commitInlineIfNeeded()
            if !committed { pr.editSession.stopTyping() }
            test(
                barVisible && committed,
                "local format bar appears for sub-range selection and applies color cleanly")
            if committed { pr.undo() }
        }
        // Test 9b: Edge-handle drag width reflow on a selected paragraph (narrowing increases line count without stretching glyphs).
        if let p = pr.current?.page(at: 0),
            let l = pr.editSession.pageLayout(for: p),
            let b = l.blocks.first(where: { $0.isTextEditable && $0.lines.count >= 2 && $0.bounds.minX < 100 })
        {
            let beforeLines = b.lines.count
            let beforeW = b.bounds.width
            let origFontSize = pr.pageEngine(0).flatMap { e in b.lines[0].runs.first.flatMap { e.format($0.item)?.size } } ?? 11
            pr.editSession.reflowMode = .linked
            pr.editSession.select([
                ObjectSelection(
                    page: p, item: b.allItems.first, runs: b.allItems,
                    blockID: b.id, note: nil, box: b.bounds)
            ])
            let rightEdge = pr.pdf.convert(CGPoint(x: b.bounds.maxX, y: b.bounds.midY), from: p)
            let narrowedEdge = pr.pdf.convert(CGPoint(x: b.bounds.maxX - b.bounds.width * 0.42, y: b.bounds.midY), from: p)
            pr.start(rightEdge, 1)
            pr.drag(narrowedEdge)
            pr.end()
            let afterReflowPage = pr.current?.page(at: 0)
            let afterReflowLay = afterReflowPage.flatMap { pr.editSession.pageLayout(for: $0) }
            let afterBlock = afterReflowLay?.blocks.first(where: {
                $0.isTextEditable && abs($0.bounds.minX - b.bounds.minX) < 6 && abs($0.bounds.maxY - b.bounds.maxY) < 6
            })
            let afterFontSize = afterBlock.flatMap { blk in
                pr.pageEngine(0).flatMap { e in blk.lines[0].runs.first.flatMap { e.format($0.item)?.size } }
            } ?? 0
            let resizedRuns = afterBlock?.lines.flatMap(\.runs) ?? []
            let regular = resizedRuns.filter { FontScripts.containsCJK($0.text) }
            let bold = resizedRuns.filter { $0.text.contains(where: { $0.isASCII && $0.isLetter }) }
            test(!regular.isEmpty && bold.map(\.text).joined().contains("Navier-Stokes")
                && regular.allSatisfy { !$0.format.isBold && $0.format.baseName.contains("Songti") }
                && bold.allSatisfy { $0.format.isBold && $0.format.baseName.contains("Times") },
                "width-only drag preserves regular Chinese and bold Latin faces after reopen")
            if let qa { try? pr.bytes.write(to: qa.appendingPathComponent("Academic-narrow.pdf")) }
            test(
                (afterBlock?.lines.count ?? 0) > beforeLines
                    && (afterBlock?.bounds.width ?? beforeW) < beforeW - 40
                    && abs(afterFontSize - origFontSize) < 0.2,
                "edge-handle drag narrows paragraph and increases line count without stretching glyphs")
            if pr.dirty { pr.undo() }
            pr.editSession.reflowMode = .fixed
        }
        // Manual Split & Merge
        if let p = pr.current?.page(at: 0),
            let l = pr.editSession.pageLayout(for: p),
            let b = l.blocks.first(where: { $0.isTextEditable && $0.lines.count >= 2 && $0.bounds.minX < 100 })
        {
            let beforeCount = l.blocks.filter(\.isTextEditable).count
            pr.editSession.select([
                ObjectSelection(
                    page: p, item: b.allItems.first, runs: b.allItems,
                    blockID: b.id, note: nil, box: b.bounds)
            ])
            pr.editSession.splitSelectedParagraph(atLine: 1)
            let splitLayout = pr.editSession.pageLayout(for: p)
            let afterSplit = splitLayout?.blocks.filter(\.isTextEditable).count ?? 0
            test(afterSplit == beforeCount + 1, "manual split divides a multi-line paragraph into two blocks")
            if let splitLayout {
                let halves = splitLayout.blocks.filter {
                    $0.isTextEditable && b.bounds.insetBy(dx: -4, dy: -4).contains($0.bounds)
                }
                if halves.count == 2 {
                    pr.editSession.select(
                        halves.map {
                            ObjectSelection(
                                page: p, item: $0.allItems.first, runs: $0.allItems,
                                blockID: $0.id, note: nil, box: $0.bounds)
                        })
                    pr.editSession.mergeSelectedParagraphs()
                    let afterMerge = pr.editSession.pageLayout(for: p)?.blocks.filter(\.isTextEditable).count ?? 0
                    test(afterMerge == beforeCount, "manual merge reunites selected paragraph blocks")
                    pr.editSession.splitSelectedParagraph(atLine: 1)
                    let splitAgain = pr.editSession.pageLayout(for: p, forceRefresh: true)
                    test(splitAgain?.blocks.filter(\.isTextEditable).count == beforeCount + 1
                        && pr.bytes == paperBytes,
                        "split then merge then split applies the last gesture without a PDF rewrite")
                    pr.undo()
                    let undone = pr.editSession.pageLayout(for: p)?.blocks.filter(\.isTextEditable).count
                    pr.undo(true)
                    let redone = pr.editSession.pageLayout(for: p)?.blocks.filter(\.isTextEditable).count
                    test(undone == beforeCount && redone == beforeCount + 1 && !pr.dirty && pr.bytes == paperBytes,
                        "paragraph decisions support undo and redo without dirtying the PDF or reinstalling its page")
                    for _ in 0..<3 { pr.undo() }
                }
            }
        }
    }

    // Test 10: Unified 0.7.4 object editing (Paragraph + Image + Vector Rectangle).
    if let freshPage = pr.current?.page(at: 0),
        let lay = pr.editSession.pageLayout(for: freshPage),
        let p1 = lay.blocks.first(where: { $0.isTextEditable && $0.bounds.minY > 615 && $0.bounds.maxY < 660 && $0.bounds.minX < 200 }),
        let imgItem = pr.objects.first(where: { $0.kind == 3 })
    {
        let startDepth = pr.history.count
        let rectNote = PDFAnnotation(
            bounds: CGRect(x: 340, y: 240, width: 60, height: 40), forType: .square, withProperties: nil)
        rectNote.color = .systemRed
        pr.editSession.commitNewAnnotation(rectNote, on: freshPage)
        let mixedSel = [
            ObjectSelection(
                page: freshPage, item: p1.allItems.first, runs: p1.allItems,
                blockID: p1.id, note: nil, box: p1.bounds),
            ObjectSelection(page: freshPage, item: imgItem, note: nil, box: imgItem.rect),
            ObjectSelection(page: freshPage, item: nil, note: rectNote, box: rectNote.bounds),
        ]
        pr.editSession.select(mixedSel)
        pr.editSession.align(0)  // Left align all 3
        let minXs = pr.editSession.parts.map(\.box.minX)
        let alignedLeft =
            minXs.count == 3 && abs(minXs[0] - minXs[1]) < 2.0 && abs(minXs[1] - minXs[2]) < 2.0
        pr.editSession.align(7)  // Even vertical distribution
        let sortedByY = pr.editSession.parts.sorted { $0.box.minY < $1.box.minY }
        let distOK =
            sortedByY.count == 3
            && abs((sortedByY[1].box.minY - sortedByY[0].box.maxY) - (sortedByY[2].box.minY - sortedByY[1].box.maxY)) < 2.5
        let originalBoxes = pr.editSession.parts.map(\.box)
        if let unionBox = pr.selected?.box {
            let scaledBox = CGRect(
                x: unionBox.minX, y: unionBox.minY,
                width: unionBox.width * 0.85, height: unionBox.height * 0.85)
            let beforeScale = pr.bytes
            pr.editSession.move(to: scaledBox)
            test(pr.bytes == beforeScale && pr.objectTitle.stringValue.contains("覆盖"),
                "group resize cannot absorb the adjacent paragraph into the active selection")
            pr.editSession.move(to: scaledBox.offsetBy(dx: 0, dy: unionBox.height - scaledBox.height))
        }
        let scaledOK = pr.editSession.parts.count == 3 && zip(originalBoxes, pr.editSession.parts).allSatisfy {
            abs($0.width * 0.85 - $1.box.width) < 1 && abs($0.height * 0.85 - $1.box.height) < 1
        }
        pr.editSession.group(true)
        let grouped = !pr.groups.isEmpty
        func contentRank() -> Int {
            let selected = Set(pr.editSession.items.map(\.id))
            return pr.objects.firstIndex(where: { selected.contains($0.id) }) ?? -1
        }
        pr.editSession.duplicateOrLayer(true)
        let top = contentRank()
        pr.editSession.stepLayer(forward: false)
        let lower = contentRank()
        pr.editSession.stepLayer(forward: true)
        let raised = contentRank()
        pr.editSession.duplicateOrLayer(false)
        let zOrderOK = top > 0 && lower >= 0 && lower < top && raised > lower
            && contentRank() == 0 && pr.editSession.parts.count == 3
        test(
            alignedLeft && distOK && scaledOK && grouped && zOrderOK,
            "unified multi-select aligns, distributes, scales, groups, and reorders 4 z-order levels")
        pr.editSession.group(false)
        while pr.history.count > startDepth { pr.undo() }
    }

    checkSavedEdits(paperBytes, qa: qa)

    // Test 11: Large 60-page PDF edit-mode layout analysis & cache performance.
    let largeBytes = makeLargeMultiPagePDF(pageCount: 60)
    let lr = Reader()
    if lr.load(largeBytes), let current = lr.current {
        lr.toggleEditing()
        let t0 = ProcessInfo.processInfo.systemUptime
        var analyzed = 0
        var firstTwoMs: Double = 0
        for i in 0..<60 {
            if let page = current.page(at: i), let layout = lr.editSession.pageLayout(for: page),
                layout.pageIndex == i, !layout.blocks.isEmpty { analyzed += 1 }
            if i == 1 { firstTwoMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000 }
        }
        let coldMs = (ProcessInfo.processInfo.systemUptime - t0) * 1000
        let t1 = ProcessInfo.processInfo.systemUptime
        let hit = current.page(at: 59).flatMap { lr.editSession.pageLayout(for: $0) }
        let cachedMs = (ProcessInfo.processInfo.systemUptime - t1) * 1000
        test(analyzed == 60 && hit?.pageIndex == 59 && firstTwoMs < 350 && cachedMs < 5,
            String(format: "60-page layout after load, %d pages %.1fms, last page cached %.3fms", analyzed, coldMs, cachedMs))
    } else {
        test(false, "load 60-page PDF benchmark fixture")
    }

    _ = existing
    if let qa {
        try? paperBytes.write(to: qa.appendingPathComponent("Academic-fixture.pdf"))
    }
}

// Verify the saved page, not just a successful commit or a nonempty selection.
@MainActor private func checkSavedEdits(_ paper: Data, qa: URL?) {
    func open(_ bytes: Data, at word: String) -> Reader? {
        let r = Reader()
        guard r.load(bytes), let page = r.current?.page(at: 0) else { return nil }
        r.toggleEditing()
        guard let layout = r.editSession.pageLayout(for: page),
            let block = layout.blocks.first(where: {
                $0.isTextEditable && $0.lines.contains { $0.runs.map(\.text).joined().contains(word) }
            })
        else { return nil }
        r.editSession.select([ObjectSelection(
            page: page, item: block.allItems.first, runs: block.allItems, blockID: block.id, note: nil, box: block.bounds)])
        return r
    }
    func save(_ r: Reader, _ name: String) {
        if let qa { try? r.bytes.write(to: qa.appendingPathComponent("Academic-\(name).pdf")) }
    }

    let sample = URL(fileURLWithPath: "/Library/TeX/Root/texmf-dist/doc/latex/revtex/sample/aps/apssamp.pdf")
    if let bytes = try? Data(contentsOf: sample) {
        let name = "REVTeX title and abstract stay full-width, editing a body word preserves the opposite column"
        if let r = open(bytes, at: "sample"), let sheet = r.current?.page(at: 0),
            let layout = r.editSession.pageLayout(for: sheet)
        {
            r.editSession.beginText()
            if let d = r.editSession.draft, let para = d.paragraph {
                let range = (d.view.string as NSString).range(of: "sample")
                d.view.textStorage?.replaceCharacters(in: range, with: "simple")
                let done = r.commitInlineIfNeeded()
                if let before = renderPageRGB(bytes), let after = renderPageRGB(r.bytes) {
                    let intact = diffPixels(before, after, cropHeight: 792,
                        region: CGRect(x: 316, y: 60, width: 258, height: 675)) == 0
                    let fullWidth = layout.blocks.contains { block in
                        block.columnID == nil && block.bounds.width > 300 && block.bounds.maxY > 480
                    }
                    test(layout.columns.count == 2 && fullWidth && done && para.maximumWidth + para.left < 317 && intact
                        && r.current?.page(at: 0)?.string?.contains("simple document") == true, name)
                } else { test(false, name) }
            } else { test(false, name) }
        } else { test(false, name) }
    }

    for count in [64, 84, 180] {
        let name = count == 180 ? "overfull linked edit retains the complete draft and original file"
            : "linked reflow, +\(count) characters, keeps every shifted run above the equation"
        guard let r = open(paper, at: "Navier"), let page = r.current?.page(at: 0),
            let layout = r.editSession.pageLayout(for: page),
            let equation = layout.blocks.first(where: { $0.kind == .formula && $0.bounds.minX < 300 })
        else { test(false, name); continue }
        r.editSession.reflowMode = .linked
        r.editSession.beginText()
        guard let d = r.editSession.draft else { test(false, name); continue }
        let extra = String(String(repeating: "增加网格分辨率后，可以得到更加精确的模拟结果。", count: 10).prefix(count))
        d.view.string += extra
        let committed = r.commitInlineIfNeeded()
        guard committed else {
            test(count == 180 && r.bytes == paper && d.lastReflowPlan?.blockedBy != nil
                && r.editSession.draft === d && d.view.string.hasSuffix(extra), name)
            r.editSession.stopTyping()
            continue
        }
        save(r, "reflow-\(count)")
        guard let saved = PDFObjects(r.bytes, 0),
            let before = renderPageRGB(paper), let after = renderPageRGB(r.bytes)
        else { test(false, name); continue }
        let text = saved.items().filter { $0.kind == 1 && $0.rect.midX < 300 && $0.rect.midX > 52 }
        let runs = zip(text, saved.textPieces(text[...]))
        let siblings = runs.filter { $0.1.contains("系数") || $0.1.contains("常数") || $0.1.contains("收敛") }
        let intact = diffPixels(before, after, cropHeight: 792, region: equation.bounds.insetBy(dx: -2, dy: -2)) == 0
        test(count < 180 && siblings.count >= 3 && siblings.allSatisfy { $0.0.rect.minY >= equation.bounds.maxY + 3.9 }
            && siblings.contains { $0.1.contains("系数") && $0.0.rect.midY < 506 } && intact, name)
    }

    let widthName = "inline width drag and saved text both stop inside the left column"
    if let r = open(paper, at: "1/16"), let page = r.current?.page(at: 0),
        let edge = r.editSession.pageLayout(for: page)?.columns.first?.bounds.maxX
    {
        r.editSession.beginText()
        func mouse(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 10), modifierFlags: [], timestamp: 1,
                windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        }
        if let d = r.editSession.draft, let para = d.paragraph, let grip = d.rightGrip {
            grip.mouseDown(with: mouse(.leftMouseDown, 0))
            grip.mouseDragged(with: mouse(.leftMouseDragged, 300 * r.pdf.scaleFactor))
            grip.mouseUp(with: mouse(.leftMouseUp, 300 * r.pdf.scaleFactor))
            let legal = (d.customWidth ?? 0) + para.left <= edge && edge < 332
            d.view.string += "新的研究结果表明，边界条件显著影响局部流动特征。"
            let applied = r.commitInlineIfNeeded()
            save(r, "widen")
            if let before = renderPageRGB(paper), let after = renderPageRGB(r.bytes),
                let e = PDFObjects(r.bytes, 0) {
                let intact = diffPixels(before, after, cropHeight: 792,
                    region: CGRect(x: edge, y: 600, width: 580 - edge, height: 120)) == 0
                test(legal && applied && intact && !e.items().contains {
                    $0.kind == 1 && $0.rect.minX < edge && $0.rect.maxX > edge
                }, widthName)
            } else { test(false, widthName) }
        } else { test(false, widthName) }
    } else { test(false, widthName) }

    let linkName = "scaling a paragraph with its image keeps the link on its citation and preserves its destination"
    if let r = open(paper, at: "第2节"), let part = r.editSession.parts.first,
        let image = r.objects.first(where: { $0.kind == 3 }) {
        r.editSession.select([part, ObjectSelection(page: part.page, item: image, note: nil, box: image.rect)])
        let box = part.box.union(image.rect)
        r.editSession.move(to: CGRect(origin: box.origin, size: CGSize(width: box.width * 0.8, height: box.height * 0.8)))
        save(r, "scaled")
        if let e = PDFObjects(r.bytes, 0), let p = PDFDocument(data: r.bytes)?.page(at: 0),
            let link = p.annotations.first(where: { $0.type == "Link" }),
            let citation = e.items().first(where: { $0.kind == 1 && e.text($0).contains("第2节") })
        {
            guard let annotation = FPDFPage_GetAnnot(e.page, 0) else { test(false, linkName); return }
            defer { FPDFPage_CloseAnnot(annotation) }
            var quad = [Float](repeating: 0, count: 8)
            test(FPDFAnnot_GetAttachmentPoints(annotation, 0, &quad) != 0
                && abs(CGFloat(quad[0]) - link.bounds.minX) < 0.1 && abs(CGFloat(quad[5]) - link.bounds.minY) < 0.1
                && abs(quad[2] - quad[0] - 24) < 0.1
                && abs(link.bounds.width - 24) < 0.1 && link.bounds.insetBy(dx: -1, dy: -1).contains(citation.rect)
                && abs((link.destination?.point.y ?? 0) - 690) < 1, linkName)
        } else { test(false, linkName) }
    } else { test(false, linkName) }

    for (bytes, word, tagged) in [(makeLargeMultiPagePDF(pageCount: 1), "Page", false),
        (makeMinimalTaggedPDF(), "First", true)] {
        let name = tagged ? "rewritten text keeps each original structure association" :
            "single-run selection saves Courier Bold at 7pt in red and keeps remaining text black"
        guard let r = open(bytes, at: word), let font = NSFont(name: "Courier-Bold", size: 7) else {
            test(false, name); continue
        }
        r.editSession.beginText()
        guard let d = r.editSession.draft else { test(false, name); continue }
        d.view.setSelectedRange(NSRange(location: 0, length: word.utf16.count))
        r.editSession.applyLocalFont(font)
        r.editSession.applyLocalColor(.red)
        guard r.commitInlineIfNeeded(), let e = PDFObjects(r.bytes, 0) else { test(false, name); continue }
        save(r, tagged ? "tagged" : "format")
        let items = e.items().filter { $0.kind == 1 }
        guard let first = items.first(where: { e.text($0).trimmingCharacters(in: .whitespaces) == word }), let format = e.format(first),
            let ink = e.ink(first)?.usingColorSpace(.sRGB),
            let next = items.first(where: { e.text($0).contains(tagged ? "tagged" : "benchmark") }),
            let other = e.ink(next)?.usingColorSpace(.sRGB)
        else { test(false, name); continue }
        var ok = format.isBold && format.isMono && abs(format.size - 7) < 0.1
            && ink.redComponent > 0.9 && ink.greenComponent < 0.1 && other.redComponent < 0.1
            && e.format(next)?.baseName.contains("Helvetica") == true
        if tagged {
            let tags = e.structTags()
            ok = ok && tags.count == items.count && tags[first.id]?.groupID == tags[next.id]?.groupID
                && Set(tags.values.map(\.groupID)).count == 2
        }
        test(ok, name)
    }
}
