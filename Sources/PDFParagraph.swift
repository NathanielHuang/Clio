import AppKit
import CoreText
import PDFKit

private final class AtomMetricsBox {
    let ascent: CGFloat
    let descent: CGFloat
    let width: CGFloat
    init(ascent: CGFloat, descent: CGFloat, width: CGFloat) {
        self.ascent = ascent
        self.descent = descent
        self.width = width
    }
}

private func makeAtomDelegate(ascent: CGFloat, descent: CGFloat, width: CGFloat) -> CTRunDelegate? {
    let box = AtomMetricsBox(ascent: ascent, descent: descent, width: width)
    var callbacks = CTRunDelegateCallbacks(
        version: kCTRunDelegateCurrentVersion,
        dealloc: { ref in
            Unmanaged<AtomMetricsBox>.fromOpaque(ref).release()
        },
        getAscent: { ref in
            Unmanaged<AtomMetricsBox>.fromOpaque(ref).takeUnretainedValue().ascent
        },
        getDescent: { ref in
            Unmanaged<AtomMetricsBox>.fromOpaque(ref).takeUnretainedValue().descent
        },
        getWidth: { ref in
            Unmanaged<AtomMetricsBox>.fromOpaque(ref).takeUnretainedValue().width
        })
    return CTRunDelegateCreate(&callbacks, Unmanaged.passRetained(box).toOpaque())
}

/// Geometry is in page coordinates. Line endings from the PDF are soft wraps.
/// Only returns typed by the author become explicit breaks in the new text.
struct PDFParagraph {
    struct PieceStyle {
        let font: NSFont
        let color: NSColor
        let baselineOffset: CGFloat
    }
    struct Piece {
        let run: PDFObjects.Item
        let range: NSRange
        let text: String
        let style: PieceStyle
        let lineIndex: Int
        let format: PDFObjects.TextFormat
    }
    struct AtomSpan {
        let atom: PageLayout.InlineAtom
        let range: NSRange
        let lineIndex: Int
    }
    struct LineMeta {
        let baseline: CGFloat
        let startX: CGFloat
        let maxX: CGFloat
        let range: NSRange
        let text: String
        let pieces: [Piece]
        let atoms: [AtomSpan]
        let trailingWhitespace: [PDFObjects.Item]
        let linkIDs: [Int]
    }
    private struct Reference {
        let id: Int
        let range: NSRange
        let title: String
        let color: NSColor
        func locate(in text: String) -> NSRange? {
            let content = text as NSString
            if NSMaxRange(range) <= content.length && content.substring(with: range) == title { return range }
            let match = content.range(of: title)
            guard match.location != NSNotFound, match == content.range(of: title, options: .backwards) else {
                return nil
            }
            return match
        }
    }
    private let references: [Reference]
    let block: PageLayout.Block?
    let pieces: [Piece]
    let atomSpans: [AtomSpan]
    let inlineAtoms: [PageLayout.InlineAtom]
    let atomByID: [Int: PageLayout.InlineAtom]
    let allRunIDs: Set<Int32>
    let linesMeta: [LineMeta]
    let hasMixedStyles: Bool
    let isJustified: Bool
    let calibratedKern: CGFloat
    let text: String
    let face: PDFObjects.TextFormat
    let cjkFont: NSFont?
    let latinFont: NSFont?
    let ink: NSColor
    let left, width, indent, baseline, leading, bottom, top: CGFloat
    let originalBounds: CGRect
    let maximumWidth: CGFloat
    let lineCount: Int

    init?(seed: PDFObjects.Item, engine: PDFObjects, objects: [PDFObjects.Item], page: PDFPage) {
        let layout = PageLayout.analyze(
            engine: engine, objects: objects, page: page, revisionID: UUID())
        guard let block = layout.block(forRun: seed.id), block.isTextEditable else { return nil }
        self.init(block: block, layout: layout, engine: engine, objects: objects, page: page)
    }

    init?(block: PageLayout.Block, layout: PageLayout, engine: PDFObjects, objects: [PDFObjects.Item], page: PDFPage) {
        guard block.isTextEditable, !block.lines.isEmpty, page.rotation % 360 == 0 else { return nil }
        let crop = page.bounds(for: .cropBox)
        let lines = block.lines
        let allNonAtomPieces = lines.flatMap(\.runs)
        let allAtoms = lines.flatMap(\.inlineAtoms)
        guard !allNonAtomPieces.isEmpty || !allAtoms.isEmpty else { return nil }
        // Determine dominant face from longest non-atom prose run (fallback to first line dominant).
        let dominantPiece =
            allNonAtomPieces.filter { !$0.format.isMathFont }.max(by: { $0.text.count < $1.text.count })
            ?? allNonAtomPieces.max(by: { $0.item.rect.width < $1.item.rect.width })
        let face = dominantPiece?.format ?? lines[0].dominantFormat
        guard face.horizontal else { return nil }
        let size = face.size
        let ink = dominantPiece?.ink ?? lines[0].dominantInk

        // Separate CJK & Latin preferred fonts for smart mixed-language typing.
        let cjkPiece = allNonAtomPieces.first { FontScripts.containsCJK($0.text) }
        let latinPiece = allNonAtomPieces.first {
            !FontScripts.containsCJK($0.text) && $0.text.contains(where: { $0.isASCII && $0.isLetter })
        }
        let cjkFont = cjkPiece.map { $0.format.resolveFont(for: $0.text, embeddedData: engine.fontData($0.item)).font }
        let latinFont = latinPiece.map {
            $0.format.resolveFont(for: $0.text, embeddedData: engine.fontData($0.item)).font
        }

        let bounds = block.bounds
        guard crop.insetBy(dx: -1.5, dy: -1.5).contains(bounds) else { return nil }
        let links = page.annotations.enumerated().filter {
            $0.element.type == "Link" && $0.element.bounds.intersects(bounds)
        }

        var pieces = [Piece]()
        var atomSpans = [AtomSpan]()
        var linesMeta = [LineMeta]()
        var body = ""
        var baselines = [CGFloat]()
        var starts = [CGFloat]()
        var maxXs = [CGFloat]()
        var mixedStyles = false
        var prevTokenEndX: CGFloat?

        let isCJK: (Unicode.Scalar) -> Bool = { s in
            (0x3000...0x9fff).contains(s.value) || (0xf900...0xfaff).contains(s.value)
                || (0x20000...0x2fa1f).contains(s.value)
        }
        let languageBreak: (Character) -> Bool = { ch in
            guard let first = ch.unicodeScalars.first else { return false }
            return first.value != 0xFFFC && !isCJK(first) && (ch.isLetter || ch.isNumber)
        }
        let openingDelimiter: (Character) -> Bool = { "([{\"'“‘".contains($0) }

        for (lineIdx, line) in lines.enumerated() {
            var linePieces = [Piece]()
            var lineAtoms = [AtomSpan]()
            var lineLinkIDs = [Int]()
            baselines.append(line.baseline)
            starts.append(line.startX)
            maxXs.append(line.maxX)
            let lineStartUTF16 = body.utf16.count
            prevTokenEndX = nil

            if lineIdx > 0, let a = body.last, let firstTok = line.tokens.first {
                let firstChar: Character?
                switch firstTok {
                case .run(let p): firstChar = p.text.first
                case .atom: firstChar = "\u{FFFC}"
                }
                if let b = firstChar,
                    (languageBreak(b) || openingDelimiter(b))
                        && (languageBreak(a) || ",.;:!?)".contains(a))
                {
                    body.append(" ")
                }
            }

            for token in line.tokens {
                switch token {
                case .run(let rp):
                    if let prevX = prevTokenEndX, let a = body.last, let b = rp.text.first {
                        let gap = rp.item.rect.minX - prevX
                        if gap > size * 0.22
                            && (languageBreak(a) || languageBreak(b) || openingDelimiter(b) || a == "\u{FFFC}")
                        {
                            body.append(" ")
                        }
                    }
                    let isLink = rp.linkIndex != nil
                    if isLink, let lid = rp.linkIndex, !lineLinkIDs.contains(lid) {
                        lineLinkIDs.append(lid)
                    }
                    if !isLink
                        && (rp.ink != ink || rp.format.isBold != face.isBold
                            || rp.format.isItalic != face.isItalic
                            || abs(rp.format.size - face.size) > 0.45
                            || rp.format.baseName != face.baseName)
                    {
                        mixedStyles = true
                    }
                    let (runFont, _) = rp.format.resolveFont(
                        for: rp.text, embeddedData: engine.fontData(rp.item),
                        preferredCJK: FontScripts.containsCJK(rp.text) ? cjkFont : nil,
                        preferredLatin: !FontScripts.containsCJK(rp.text) ? latinFont : nil)
                    let range = NSRange(location: body.utf16.count, length: rp.text.utf16.count)
                    let piece = Piece(
                        run: rp.item, range: range, text: rp.text,
                        style: PieceStyle(
                            font: runFont, color: rp.ink, baselineOffset: rp.baselineOffset),
                        lineIndex: lineIdx, format: rp.format)
                    pieces.append(piece)
                    linePieces.append(piece)
                    body += rp.text
                    prevTokenEndX = rp.item.rect.maxX

                case .atom(let atom):
                    if let prevX = prevTokenEndX, let a = body.last {
                        let gap = atom.bounds.minX - prevX
                        if gap > size * 0.22 && (languageBreak(a) || a == "\u{FFFC}") {
                            body.append(" ")
                        }
                    }
                    mixedStyles = true
                    let range = NSRange(location: body.utf16.count, length: 1)
                    let span = AtomSpan(atom: atom, range: range, lineIndex: lineIdx)
                    atomSpans.append(span)
                    lineAtoms.append(span)
                    body += "\u{FFFC}"
                    prevTokenEndX = atom.bounds.maxX
                }
            }
            let lineEndUTF16 = body.utf16.count
            let lr = NSRange(location: lineStartUTF16, length: max(0, lineEndUTF16 - lineStartUTF16))
            let lt = (body as NSString).substring(with: lr)
            linesMeta.append(
                LineMeta(
                    baseline: line.baseline, startX: line.startX, maxX: line.maxX,
                    range: lr, text: lt, pieces: linePieces, atoms: lineAtoms,
                    trailingWhitespace: line.whitespaceRuns, linkIDs: lineLinkIDs))
        }

        guard !body.isEmpty, body.utf16.count < 32768, let left = starts.min(), let last = baselines.last else {
            return nil
        }

        // Preserve any clickable PDF Link annotations strictly within this block.
        var references = [Reference]()
        for (id, link) in links {
            let linked = pieces.filter {
                link.bounds.insetBy(dx: -1.5, dy: -2).contains(CGPoint(x: $0.run.rect.midX, y: $0.run.rect.midY))
            }
            guard let first = linked.first, let lastP = linked.last,
                linked.allSatisfy({ link.bounds.insetBy(dx: -2, dy: -3).contains($0.run.rect) })
            else { continue }
            let range = NSUnionRange(first.range, lastP.range)
            references.append(
                Reference(
                    id: id, range: range, title: (body as NSString).substring(with: range),
                    color: engine.ink(first.run) ?? ink))
        }

        let pitch =
            baselines.count == 1 ? size * 1.42 : (baselines[0] - last) / CGFloat(baselines.count - 1)
        guard pitch > 0 else { return nil }

        // Width is derived directly from the true line/column extent — NO compounding
        // margin added onto bounds.maxX on every reopen (prevents 10x save drift!).
        let measuredRight = min(crop.maxX - 1, lines.map(\.maxX).max() ?? bounds.maxX)
        let ids = block.runIDs.union(block.captionPrefixIDs)

        var limit = crop.minY + 1
        var ceiling = crop.maxY - 1
        func reserve(_ box: CGRect) {
            guard box.maxX > left, box.minX < measuredRight else { return }
            if box.maxY < bounds.minY + 0.35 { limit = max(limit, box.maxY + 1) }
            if box.minY > bounds.maxY - 0.35 { ceiling = min(ceiling, box.minY - 1) }
        }
        for item in objects where !ids.contains(item.id) { reserve(item.rect) }
        for note in page.annotations { reserve(note.bounds) }
        // Respect protected caption prefixes on the left/right of the same line.
        for pid in block.captionPrefixIDs {
            if let pItem = objects.first(where: { $0.id == pid }) {
                reserve(pItem.rect)
            }
        }

        let justified =
            baselines.count >= 3
            && maxXs.dropLast().allSatisfy { abs($0 - (maxXs.dropLast().max() ?? $0)) <= 2.5 }

        // Calibrate kerning across BOTH uniform AND mixed-style paragraphs by measuring
        // each non-atom line's exact pieces against the actual rendered line width!
        var kernAdjust: CGFloat = 0
        if links.isEmpty && linesMeta.count >= 2 {
            var totalDiff: CGFloat = 0
            var totalChars = 0
            for meta in linesMeta.dropLast() where meta.atoms.isEmpty && meta.text.count > 4 {
                let sample = NSMutableAttributedString(string: meta.text)
                let baseFont = cjkFont ?? latinFont ?? face.resolveFont(for: meta.text).font
                sample.addAttributes(
                    [.font: baseFont, .ligature: 0], range: NSRange(location: 0, length: sample.length))
                for p in meta.pieces {
                    let localLoc = p.range.location - meta.range.location
                    if localLoc >= 0 && localLoc + p.range.length <= sample.length {
                        sample.addAttribute(
                            .font, value: p.style.font,
                            range: NSRange(location: localLoc, length: p.range.length))
                    }
                }
                let measured = CTLineGetTypographicBounds(
                    CTLineCreateWithAttributedString(sample), nil, nil, nil)
                let actual = meta.maxX - meta.startX
                if actual > 20 && measured > 20 {
                    totalDiff += actual - measured
                    totalChars += max(1, meta.text.count - 1)
                }
            }
            if totalChars > 0 {
                kernAdjust = min(0.25, max(-0.45, totalDiff / CGFloat(totalChars)))
            }
        }

        self.block = block
        self.references = references
        self.pieces = pieces
        self.atomSpans = atomSpans
        self.inlineAtoms = allAtoms
        self.atomByID = Dictionary(uniqueKeysWithValues: allAtoms.map { ($0.id, $0) })
        self.allRunIDs = block.runIDs
        self.linesMeta = linesMeta
        self.hasMixedStyles = mixedStyles
        self.isJustified = justified
        self.calibratedKern = kernAdjust
        self.text = body
        self.face = face
        self.cjkFont = cjkFont
        self.latinFont = latinFont
        self.ink = ink
        self.left = left
        self.indent = max(0, starts[0] - left)
        self.width = max(size, measuredRight - left)
        self.maximumWidth = max(width, layout.rightEdge(of: block) - left)
        self.baseline = baselines[0]
        self.leading = pitch
        self.bottom = min(bounds.minY, limit)
        self.top = max(bounds.maxY, ceiling)
        self.originalBounds = bounds
        self.lineCount = baselines.count
    }

    func originalAttributes(font: NSFont, scale: CGFloat = 1) -> NSMutableAttributedString {
        let manager = NSFontManager.shared
        let result = NSMutableAttributedString(
            string: text, attributes: [
                .font: manager.convert(font, toSize: font.pointSize * scale), .foregroundColor: ink, .ligature: 0,
            ])
        for piece in pieces {
            let style = piece.style
            var attrs: [NSAttributedString.Key: Any] = [
                .font: manager.convert(style.font, toSize: style.font.pointSize * scale),
                .foregroundColor: style.color,
            ]
            if abs(style.baselineOffset) > 0.2 { attrs[.baselineOffset] = style.baselineOffset * scale }
            result.addAttributes(attrs, range: piece.range)
        }
        return result
    }

    func clampedWidth(_ proposed: CGFloat) -> CGFloat {
        min(maximumWidth, max(min(width, max(face.size * 3, 48)), proposed))
    }

    func pitch(_ font: NSFont) -> CGFloat { leading * font.pointSize / face.size }
    func style(_ font: NSFont, scale: CGFloat, alignment: NSTextAlignment) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.alignment = alignment
        p.minimumLineHeight = pitch(font) * scale
        p.maximumLineHeight = p.minimumLineHeight
        p.firstLineHeadIndent = alignment == .left ? indent * font.pointSize / face.size * scale : 0
        p.lineBreakMode = .byWordWrapping
        return p
    }

    struct Line {
        let content: CTLine
        let origin: CGPoint
        let range: NSRange
        let text: String
        let atomIDs: [Int]
    }
    struct Layout {
        var lines = [Line]()
        var height: CGFloat = 0
        var fits = true
        var linkBoxes = [Int: CGRect]()
        var atomPlacements = [Int: CGPoint]()
    }

    func layout(
        _ text: String, font: NSFont, color: NSColor, alignment: NSTextAlignment,
        richAttributes: NSAttributedString? = nil, useCalibratedKern: Bool = true,
        customWidth: CGFloat? = nil, bottomLimit: CGFloat? = nil,
        orderedAtomIDs: [Int] = []
    ) -> Layout {
        var result = Layout()
        let activeWidth = customWidth ?? width
        guard activeWidth.isFinite, activeWidth > 0, activeWidth <= maximumWidth + 0.01 else {
            result.fits = false
            return result
        }
        let activeBottom = bottomLimit ?? bottom
        let step = pitch(font)
        let attr: NSMutableAttributedString
        if let richAttributes, richAttributes.string == text {
            attr = NSMutableAttributedString(attributedString: richAttributes)
        } else {
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .ligature: 0]
            if useCalibratedKern && abs(calibratedKern) > 0.01 && abs(font.pointSize - face.size) < 0.2 {
                attrs[.kern] = calibratedKern
            }
            attr = NSMutableAttributedString(string: text, attributes: attrs)
        }
        if useCalibratedKern && abs(calibratedKern) > 0.01 && abs(font.pointSize - face.size) < 0.2 {
            let full = NSRange(location: 0, length: attr.length)
            attr.enumerateAttribute(.kern, in: full) { val, r, _ in
                if val == nil { attr.addAttribute(.kern, value: calibratedKern, range: r) }
            }
        }
        // Attach CTRunDelegates for every protected inline math atom placeholder (\u{FFFC}).
        let nsText = text as NSString
        var atomOrder = [Int: Int]()  // utf16 location -> atomID
        var atomLocations = [Int]()
        var searchLoc = 0
        while searchLoc < nsText.length {
            let found = nsText.range(
                of: "\u{FFFC}", options: [],
                range: NSRange(location: searchLoc, length: nsText.length - searchLoc))
            if found.location == NSNotFound { break }
            atomLocations.append(found.location)
            searchLoc = found.location + 1
        }
        let idsToUse =
            orderedAtomIDs.count == atomLocations.count
            ? orderedAtomIDs
            : atomSpans.map(\.atom.id)
        for (idx, loc) in atomLocations.enumerated() where idx < idsToUse.count {
            let aid = idsToUse[idx]
            guard let atom = atomByID[aid] else { continue }
            atomOrder[loc] = aid
            let ratio = font.pointSize / max(1, face.size)
            if let delegate = makeAtomDelegate(
                ascent: atom.ascent * ratio, descent: atom.descent * ratio, width: atom.advance * ratio)
            {
                attr.addAttribute(
                    NSAttributedString.Key(rawValue: kCTRunDelegateAttributeName as String),
                    value: delegate, range: NSRange(location: loc, length: 1))
            }
        }

        let mapped = references.compactMap { ref in ref.locate(in: text).map { (ref, $0) } }
        for (ref, range) in mapped {
            attr.addAttribute(.foregroundColor, value: ref.color, range: range)
        }
        let setter = CTTypesetterCreateWithAttributedString(attr)
        var start = 0
        let string = text as NSString
        // Tiny non-compounding slack keeps exact-width reopens from spuriously wrapping.
        let breakSlack: CGFloat = 0.65
        repeat {
            let startsParagraph = start == 0 || string.character(at: start - 1) == 10
            let inset = startsParagraph && alignment == .left ? indent * font.pointSize / face.size : 0
            let available = max(1, activeWidth - inset)
            var n = CTTypesetterSuggestLineBreak(setter, start, Double(available + breakSlack))
            for (_, range) in mapped where range.location > start && NSLocationInRange(start + n, range) {
                n = range.location - start
            }
            let y = baseline - result.height
            result.height += step
            if y < activeBottom - 0.8 {
                result.fits = false
                break
            }
            if n == 0 {
                if start < attr.length { result.fits = false }
                break
            }
            let raw = string.substring(with: NSRange(location: start, length: n))
            let hardBreak = raw.hasSuffix("\n")
            let isLastLine = start + n >= attr.length
            var endTrim = raw.utf16.count
            while endTrim > 0 {
                let code = (raw as NSString).character(at: endTrim - 1)
                if code == 10 || code == 13 || code == 0x2028 || code == 0x2029 {
                    endTrim -= 1
                } else {
                    break
                }
            }
            if endTrim > 0 {
                let lineRange = NSRange(location: start, length: endTrim)
                let lineTextStr = string.substring(with: lineRange)
                let rawLine = CTTypesetterCreateLine(setter, CFRange(location: start, length: endTrim))
                var ascent: CGFloat = 0
                var descent: CGFloat = 0
                let advance =
                    CTLineGetTypographicBounds(rawLine, &ascent, &descent, nil)
                    - CTLineGetTrailingWhitespaceWidth(rawLine)
                let line: CTLine
                if (alignment == .justified || (isJustified && alignment == .left))
                    && !hardBreak && !isLastLine
                    && advance >= available * 0.68 && advance < available - 0.5,
                    let justified = CTLineCreateJustifiedLine(rawLine, 1.0, Double(available))
                {
                    line = justified
                } else {
                    line = rawLine
                }
                let offset =
                    alignment == .center
                    ? (available - advance) / 2 : alignment == .right ? available - advance : 0
                if y + ascent > top + 0.8 || y - descent < activeBottom - 0.8
                    || advance > available + 1.0
                {
                    result.fits = false
                }
                let x = left + inset + offset
                var lineAtomIDs = [Int]()
                for (loc, aid) in atomOrder where NSLocationInRange(loc, lineRange) {
                    let atomX = x + CTLineGetOffsetForStringIndex(line, loc, nil)
                    result.atomPlacements[aid] = CGPoint(x: atomX, y: y)
                    lineAtomIDs.append(aid)
                }
                result.lines.append(
                    Line(
                        content: line, origin: CGPoint(x: x, y: y), range: lineRange,
                        text: lineTextStr, atomIDs: lineAtomIDs))
                for (ref, range) in mapped
                where range.location >= start && NSMaxRange(range) <= start + endTrim {
                    let x1 = CTLineGetOffsetForStringIndex(line, range.location, nil)
                    let x2 = CTLineGetOffsetForStringIndex(line, NSMaxRange(range), nil)
                    result.linkBoxes[ref.id] = CGRect(
                        x: x + x1, y: y + font.descender, width: x2 - x1,
                        height: font.ascender - font.descender)
                }
            }
            start += n
        } while start < attr.length
        if text.last?.isNewline == true { result.height += step }
        return result
    }

    // Keep the original embedded font and character offsets for a local
    // correction inside one single non-atom run (even inside mixed-style paragraphs!).
    private func localCorrection(_ updated: String) -> (Piece, String)? {
        guard text.utf16.count == updated.utf16.count, text != updated else { return nil }
        let s = updated as NSString
        var change: (Piece, String)?
        for piece in pieces {
            guard NSMaxRange(piece.range) <= s.length else { return nil }
            let replacement = s.substring(with: piece.range)
            if replacement == piece.text { continue }
            guard change == nil, replacement.count == piece.text.count,
                !replacement.contains("\n"), !replacement.contains("\u{FFFC}"),
                (text as NSString).replacingCharacters(in: piece.range, with: replacement) == updated
            else { return nil }
            change = (piece, replacement)
        }
        return change
    }

    private func renderNonAtomLines(_ drawLines: [Line], on page: PDFPage) -> Data? {
        var media = page.bounds(for: .mediaBox)
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output),
            let context = CGContext(consumer: consumer, mediaBox: &media, nil)
        else { return nil }
        context.beginPDFPage(nil)
        context.textMatrix = .identity
        for line in drawLines {
            context.textPosition = line.origin
            if line.atomIDs.isEmpty {
                CTLineDraw(line.content, context)
                continue
            }
            // Render the already shaped runs. Math placeholders reserve space
            // here, while the original PDF objects supply their glyphs.
            for run in CTLineGetGlyphRuns(line.content) as! [CTRun] {
                let attributes = CTRunGetAttributes(run) as NSDictionary
                guard attributes[kCTRunDelegateAttributeName] == nil else { continue }
                context.textPosition = line.origin
                CTRunDraw(run, context, CFRange(location: 0, length: 0))
            }
        }
        context.endPDFPage()
        context.closePDF()
        let cleaned = drawLines.map(\.text).joined().filter { $0 != "\u{FFFC}" }
        return EmbeddedText.prepared(output as Data, text: cleaned)
    }

    func replace(
        _ draft: InlineDraft, reader: Reader, engine: PDFObjects, plan: ReflowPlan
    ) throws -> Data {
        let value = draft.view.string
        let customWidth = draft.customWidth
        let needsRichText = hasMixedStyles || draft.stylesEdited
        let sameStyle = draft.font == draft.initialFont && draft.alignment == draft.initialAlignment && customWidth == nil
        let activeBottom = plan.effectiveBottomLimit
        let siblingShifts = plan.shifts
        let layout = plan.editedLayout
        if plan.mode == .linked && !plan.fits { throw TextReplacement.Problem.overflow }
        if layout.linkBoxes.count != references.count {
            throw layout.fits ? TextReplacement.Problem.link : TextReplacement.Problem.overflow
        }
        if siblingShifts.isEmpty && sameStyle && draft.color == draft.initialColor && customWidth == nil
            && !needsRichText,
            let (piece, updated) = localCorrection(value),
            let data = try? TextReplacement(
                draft, reader: reader, engine: engine, piece: piece, replacement: updated
            ).result()
        {
            return data
        }
        if !needsRichText && siblingShifts.isEmpty && pieces.count == 1 && atomSpans.isEmpty && references.isEmpty
            && !value.contains("\n") && layout.lines.count <= 1 && layout.fits && customWidth == nil,
            let data = try? TextReplacement(draft, reader: reader, engine: engine).result()
        {
            return data
        }
        if !layout.fits && !(value == text && sameStyle && siblingShifts.isEmpty && !needsRichText) {
            throw TextReplacement.Problem.overflow
        }
        guard let work = PDFObjects(reader.bytes, engine.index) else {
            throw TextReplacement.Problem.invalid
        }
        if value == text && sameStyle && siblingShifts.isEmpty && !needsRichText {
            guard pieces.allSatisfy({ work.color($0.run, draft.color) }), let data = work.result() else {
                throw TextReplacement.Problem.invalid
            }
            return data
        }

        // Line-level incremental preservation: keep untouched leading lines verbatim
        // AND keep untouched trailing lines by translating their original PDF runs vertically!
        var keepHead = 0
        var keepTail = 0
        let canPreserveLines =
            sameStyle && draft.color == draft.initialColor && !draft.stylesEdited
            && linesMeta.count >= 2 && layout.lines.count >= 2
        if canPreserveLines {
            let valueNS = value as NSString
            let textNS = text as NSString
            while keepHead < min(linesMeta.count - 1, layout.lines.count - 1) {
                let meta = linesMeta[keepHead]
                let l = layout.lines[keepHead]
                let trimmedNew = l.text.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedOld = meta.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedNew == trimmedOld && l.range.location == meta.range.location
                    && abs(l.origin.y - meta.baseline) < 0.35
                {
                    keepHead += 1
                } else {
                    break
                }
            }
            if keepHead > 0 {
                let lastLine = layout.lines[keepHead - 1]
                var endLoc = NSMaxRange(lastLine.range)
                while endLoc > 0 && valueNS.character(at: endLoc - 1) == 32 { endLoc -= 1 }
                let origEnd = NSMaxRange(linesMeta[keepHead - 1].range)
                if endLoc != origEnd || valueNS.substring(to: endLoc) != textNS.substring(to: origEnd) {
                    keepHead = 0
                }
            }
            let maxTail = min(linesMeta.count - keepHead - 1, layout.lines.count - keepHead - 1)
            if maxTail > 0 {
                while keepTail < maxTail {
                    let metaIdx = linesMeta.count - 1 - keepTail
                    let newIdx = layout.lines.count - 1 - keepTail
                    let meta = linesMeta[metaIdx]
                    let nl = layout.lines[newIdx]
                    let trimmedNew = nl.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedOld = meta.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmedNew == trimmedOld
                        && abs(nl.origin.x - meta.startX) < 0.5
                    {
                        keepTail += 1
                    } else {
                        break
                    }
                }
            }
        }

        let tailOrigStart = linesMeta.count - keepTail
        let tailNewStart = layout.lines.count - keepTail
        let dirtyOrigLines = Array(linesMeta[keepHead..<tailOrigStart])
        let dirtyNewLines = Array(layout.lines[keepHead..<tailNewStart])

        // Identify inline math atoms in dirty region: surviving atoms are translated verbatim!
        // IMPORTANT: Perform ALL translations (surviving atoms, untouched trailing lines,
        // and linked sibling blocks) BEFORE removing any objects, because removing objects
        // shifts PDFium's page-object indices!
        var survivingAtomIDs = Set<Int>()
        for l in dirtyNewLines {
            survivingAtomIDs.formUnion(l.atomIDs)
        }
        var moved = [Int32: CGRect]()
        for aid in survivingAtomIDs {
            guard let atom = atomByID[aid], let dest = layout.atomPlacements[aid] else { continue }
            let dx = dest.x - atom.bounds.minX
            let dy = dest.y - atom.baseline
            for run in atom.runs {
                guard work.translate(run, dx: dx, dy: dy) else { throw TextReplacement.Problem.invalid }
                moved[run.id] = run.rect.offsetBy(dx: dx, dy: dy)
            }
        }

        // Shift untouched trailing lines rigidly by vertical dy (zero glyph drift!).
        var linkBoxes = layout.linkBoxes
        let originalNotes = draft.page.annotations
        for line in linesMeta.prefix(keepHead) {
            for id in line.linkIDs where originalNotes.indices.contains(id) { linkBoxes[id] = originalNotes[id].bounds }
        }
        for offset in 0..<keepTail {
            let meta = linesMeta[tailOrigStart + offset]
            let nl = layout.lines[tailNewStart + offset]
            let dy = nl.origin.y - meta.baseline
            if abs(dy) > 0.01 {
                for run in meta.pieces.map(\.run) + meta.atoms.flatMap(\.atom.runs) + meta.trailingWhitespace {
                    moved[run.id] = run.rect.offsetBy(dx: 0, dy: dy)
                    guard work.translate(run, dx: 0, dy: dy) else {
                        throw TextReplacement.Problem.invalid
                    }
                }
            }
            for id in meta.linkIDs where originalNotes.indices.contains(id) {
                linkBoxes[id] = originalNotes[id].bounds.offsetBy(dx: 0, dy: dy)
            }
        }

        // Collect runs to remove (non-surviving runs of dirty original lines).
        var runsToRemove = [PDFObjects.Item]()
        for meta in dirtyOrigLines {
            runsToRemove.append(contentsOf: meta.pieces.map(\.run))
            runsToRemove.append(contentsOf: meta.trailingWhitespace)
            for span in meta.atoms where !survivingAtomIDs.contains(span.atom.id) {
                runsToRemove.append(contentsOf: span.atom.runs)
            }
        }
        let removedIDs = Set(runsToRemove.map(\.id))
        guard let slot = removedIDs.min() ?? allRunIDs.min() else {
            throw TextReplacement.Problem.layout
        }

        // Shift sibling paragraphs in linked reflow mode atomically (while indices are valid!).
        var linkMoves = [(from: CGRect, to: CGRect)]()
        for entry in siblingShifts where abs(entry.dy) > 0.01 {
            for item in entry.block.allItems {
                guard !removedIDs.contains(item.id) && !allRunIDs.contains(item.id) else { continue }
                guard work.translate(item, dx: 0, dy: entry.dy) else {
                    throw TextReplacement.Problem.invalid
                }
                moved[item.id] = item.rect.offsetBy(dx: 0, dy: entry.dy)
            }
            let box = entry.block.bounds
            linkMoves.append((box, box.offsetBy(dx: 0, dy: entry.dy)))
        }

        // Keep the first source object alive while importing, so the new runs can
        // share its original PDF tag. A multi-tag replacement has no unique owner.
        let contentIDs = Set(dirtyOrigLines.flatMap(\.pieces).map { engine.contentID($0.run) })
        guard contentIDs.count <= 1 else { throw TextReplacement.Problem.layout }
        let contentID = contentIDs.first ?? -1
        let source = dirtyOrigLines.lazy.flatMap(\.pieces).first?.run
        let originalCount = FPDFPage_CountObjects(work.page)
        // Render & import ONLY dirty new lines' non-atom text runs.
        let dirtyText = dirtyNewLines.map(\.text).joined()
        let expectedDirtyNonAtom = dirtyText.filter { !$0.isWhitespace && $0 != "\u{FFFC}" }
        if !expectedDirtyNonAtom.isEmpty {
            guard let data = renderNonAtomLines(dirtyNewLines, on: draft.page)
            else { throw TextReplacement.Problem.invalid }
            guard work.importObjects(from: data, sourcePage: 0, at: Int(slot), inheriting: source) else {
                throw contentID >= 0 ? TextReplacement.Problem.layout : TextReplacement.Problem.invalid
            }
        }
        // Insertion precedes every replaced object, including non-contiguous runs.
        let added = FPDFPage_CountObjects(work.page) - originalCount
        for var run in runsToRemove.sorted(by: { $0.id > $1.id }) {
            run.id += added
            guard work.remove(run) else { throw TextReplacement.Problem.invalid }
        }
        guard work.updateLinks(on: draft.page, boxes: linkBoxes, moves: linkMoves) else {
            throw TextReplacement.Problem.link
        }
        guard let data = work.result() else { throw TextReplacement.Problem.invalid }

        // Verification: check untouched objects, new text selectability/searchability, and bounds.
        guard let reopened = PDFObjects(data, engine.index) else { throw TextReplacement.Problem.invalid }
        let survivors = reader.objects.filter { !removedIDs.contains($0.id) }
        let allAfter = reopened.items()
        var inserted = [PDFObjects.Item]()
        var cursor = 0
        for item in allAfter {
            if cursor < survivors.count {
                let s = survivors[cursor]
                let expected = moved[s.id] ?? s.rect
                if item.kind == s.kind, abs(item.rect.midX - expected.midX) < 0.8,
                    abs(item.rect.midY - expected.midY) < 0.8,
                    abs(item.rect.width - expected.width) < 0.8,
                    abs(item.rect.height - expected.height) < 0.8
                {
                    cursor += 1
                    continue
                }
            }
            inserted.append(item)
        }
        guard cursor == survivors.count, inserted.count <= 4096,
            contentID < 0 || inserted.allSatisfy({ reopened.contentID($0) == contentID })
        else { throw TextReplacement.Problem.layout }
        guard !expectedDirtyNonAtom.isEmpty else { return data }
        let activeWidth = customWidth ?? width
        guard inserted.allSatisfy({
            $0.rect.minX >= left - 1.5 && $0.rect.maxX <= left + activeWidth + 1.5
                && $0.rect.minY >= activeBottom - 0.8 && $0.rect.maxY <= top + 0.8
        }) else { throw TextReplacement.Problem.overflow }
        let crop = draft.page.bounds(for: .cropBox).insetBy(dx: -0.8, dy: -0.8)
        let editedMinY = (dirtyNewLines.last?.origin.y ?? bottom) - face.size * 0.6
        let editedMaxY = (dirtyNewLines.first?.origin.y ?? baseline) + face.size * 1.4
        let checkBox = CGRect(
            x: left - 2, y: max(crop.minY, editedMinY - 1),
            width: min(crop.maxX - (left - 2), activeWidth + 4),
            height: min(crop.maxY, editedMaxY + 2) - max(crop.minY, editedMinY - 1))
        guard let pageDoc = PDFDocument(data: data)?.page(at: engine.index),
            let selected = pageDoc.selection(for: checkBox)?.string
        else { throw TextReplacement.Problem.invalid }
        let selectedCompact = selected.filter { !$0.isWhitespace && $0 != "\u{FFFC}" }
        // Confirm every dirty non-atom segment is selectable and searchable.
        let nonAtomSegments = dirtyNewLines.flatMap { line in
            line.text.split(separator: "\u{FFFC}").map { $0.filter { !$0.isWhitespace } }
        }.filter { !$0.isEmpty }
        guard nonAtomSegments.allSatisfy({ selectedCompact.contains($0) }) else {
            throw TextReplacement.Problem.invalid
        }
        return data
    }
}
