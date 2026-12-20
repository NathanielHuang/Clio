import AppKit
import PDFKit

// Retain the embedded glyph metrics for small corrections within one run.
struct TextReplacement {
    enum Problem: Error {
        case layout, overflow, invalid, link
        var message: String {
            switch self {
            case .layout: return "这段文字的排版较复杂，无法保持原格式"
            case .overflow: return "文字超出可用空间，请缩短内容或减小字号"
            case .invalid: return "无法完整显示这些字符，请换用其他字体"
            case .link: return "请保留段内的链接文字，确保引用仍能跳转"
            }
        }
    }

    private let draft: InlineDraft
    private let original: PDFObjects.Item
    private let format: PDFObjects.TextFormat
    private let text: String
    private let initialText: String
    private let activeFont: NSFont
    private let bytes: Data
    private let page: Int
    private let runs: [PDFObjects.Item]
    private let contentID: Int32
    private let glyphs: PDFObjects.GlyphLayout?
    private let slot: Int
    private var unchangedStyle: Bool {
        draft.font == draft.initialFont && draft.color == draft.initialColor
            && draft.alignment == draft.initialAlignment
    }

    init(
        _ draft: InlineDraft, reader: Reader, engine: PDFObjects,
        piece: PDFParagraph.Piece? = nil, replacement: String? = nil
    ) throws {
        guard draft.runs.count == 1 || piece != nil, let run = piece?.run ?? draft.runs.first,
            let format = engine.format(run), format.horizontal,
            format.matrix.a.isFinite, format.matrix.d.isFinite,
            (0.1...10).contains(format.matrix.a / format.matrix.d)
        else { throw Problem.layout }
        self.draft = draft
        original = run
        contentID = engine.contentID(run)
        self.format = format
        text = replacement ?? draft.view.string
        initialText = piece?.text ?? draft.initialText
        activeFont = piece?.style.font ?? draft.font
        bytes = reader.bytes
        page = engine.index
        runs = reader.objects.filter { $0.kind == 1 }
        guard let idx = runs.firstIndex(where: { $0.id == run.id }) else { throw Problem.layout }
        slot = idx
        glyphs = engine.glyphLayout(run)
    }

    func result() throws -> Data {
        if text.isEmpty {
            guard let work = PDFObjects(bytes, page), work.remove(original), let data = work.result()
            else { throw Problem.invalid }
            return try verify(data)
        }
        guard text.rangeOfCharacter(from: .controlCharacters) == nil,
            text.rangeOfCharacter(from: .newlines) == nil,
            !text.trimmingCharacters(in: .whitespaces).isEmpty, text.utf16.count < 16_384
        else { throw Problem.layout }
        if text == initialText && draft.font == draft.initialFont
            && draft.alignment == draft.initialAlignment,
            let work = PDFObjects(bytes, page), work.color(original, draft.color), let output = work.result()
        {
            return try verify(output)
        }
        if unchangedStyle, let g = glyphs, let replacement = mappedCharacters(g),
            zip(g.origins, g.origins.dropFirst()).allSatisfy({ $1 > $0 }),
            abs(g.origins[0] - format.matrix.tx) < 0.35
        {
            let sameCells =
                g.characters.count == replacement.count
                && zip(g.characters, replacement).allSatisfy { old, new in
                    if old == new || (Self.fullWidth(old) && Self.fullWidth(new)) { return true }
                    let oldWidth = g.advances[old] ?? advance(String(old))
                    let newWidth = g.advances[new] ?? advance(String(new))
                    return abs(oldWidth - newWidth) <= format.size * 0.035
                }
            if sameCells, g.alphabet.isSuperset(of: replacement),
                let work = PDFObjects(bytes, page),
                work.updateText(original, String(String.UnicodeScalarView(replacement)), offsets: g.origins),
                let data = work.result(), let verified = try? verify(data)
            {
                return verified
            }
            if let data = replacingSpan(g, replacement, sameCells: sameCells) {
                do {
                    return try verify(data)
                } catch Problem.overflow {
                    throw Problem.overflow
                } catch {
                    // A subset can lack a reverse mapping for an original glyph.
                }
            }
            if !sameCells && draft.alignment == .left && replacement == Array(text.unicodeScalars)
                && g.alphabet.isSuperset(of: replacement), let work = PDFObjects(bytes, page),
                work.updateText(original, text, offsets: nil), let data = work.result(),
                let verified = try? verify(data)
            {
                return verified
            }
        }
        return try retypesetRun()
    }

    // TeX often represents spaces solely by a positioning adjustment in TJ.
    // Do not encode PDFium's inferred separators as additional glyphs.
    private func mappedCharacters(_ g: PDFObjects.GlyphLayout) -> [Unicode.Scalar]? {
        let old = Array(initialText.unicodeScalars)
        let new = Array(text.unicodeScalars)
        if g.characters == old { return new }
        guard !g.characters.contains(where: { $0.properties.isWhitespace }),
            old.filter({ !$0.properties.isWhitespace }) == g.characters
        else { return nil }
        let common = min(old.count, new.count)
        var start = 0
        var tail = 0
        while start < common && old[start] == new[start] { start += 1 }
        while tail < common - start && old[old.count - 1 - tail] == new[new.count - 1 - tail] { tail += 1 }
        let removed = old[start..<(old.count - tail)]
        let inserted = new[start..<(new.count - tail)]
        guard !removed.contains(where: { $0.properties.isWhitespace }),
            !inserted.contains(where: { $0.properties.isWhitespace })
        else { return nil }
        if removed.count != inserted.count {
            if start > 0 && old[start - 1].properties.isWhitespace { return nil }
            let endIdx = old.count - tail
            if endIdx < old.count && old[endIdx].properties.isWhitespace { return nil }
        }
        return new.filter { !$0.properties.isWhitespace }
    }

    private static func fullWidth(_ c: Unicode.Scalar) -> Bool {
        (0x3400...0x9fff).contains(c.value) || (0x20000...0x2fa1f).contains(c.value)
    }

    private var stretch: CGFloat { format.matrix.a / format.matrix.d }
    private func advance(_ string: String) -> CGFloat {
        let line = CTLineCreateWithAttributedString(
            NSAttributedString(string: string, attributes: [.font: activeFont]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) * stretch
    }

    private func replacingSpan(_ g: PDFObjects.GlyphLayout, _ updated: [Unicode.Scalar], sameCells: Bool)
        -> Data?
    {
        let previous = g.characters
        let common = min(previous.count, updated.count)
        var prefix = 0
        var suffix = 0
        while prefix < common && previous[prefix] == updated[prefix] { prefix += 1 }
        while suffix < common - prefix
            && previous[previous.count - suffix - 1] == updated[updated.count - suffix - 1]
        { suffix += 1 }
        guard prefix + suffix > 0, draft.alignment == .left || sameCells else { return nil }
        let middle = String(String.UnicodeScalarView(updated[prefix..<(updated.count - suffix)]))
        let end = previous.count - suffix
        let x =
            prefix < previous.count
            ? g.origins[prefix]
            : max(
                original.rect.maxX,
                g.origins[prefix - 1]
                    + (g.advances[previous[prefix - 1]] ?? advance(String(previous[prefix - 1]))))
        let width = advance(middle)
        let delta = sameCells || suffix == 0 ? 0 : x + width - g.origins[end]
        guard !middle.isEmpty || suffix > 0 || prefix > 0, let work = PDFObjects(bytes, page) else {
            return nil
        }
        let after = Int(original.id) + 1
        // Insert from right to left so every insert occurs just after the
        // source object. Removing that object leaves the original paint order.
        if suffix > 0 && !work.insertOriginal(original, g, range: end..<previous.count, at: after, shift: delta)
        {
            return nil
        }
        if !middle.isEmpty {
            guard let data = fragment(middle, x: x),
                work.importObjects(from: data, sourcePage: 0, at: after, inheriting: original)
            else { return nil }
        }
        if prefix > 0 && !work.insertOriginal(original, g, range: 0..<prefix, at: after) { return nil }
        guard work.remove(original) else { return nil }
        return work.result()
    }

    private func retypesetRun() throws -> Data {
        let old = original.rect
        let width = advance(text)
        let x: CGFloat
        switch draft.alignment {
        case .center: x = old.midX - width / 2
        case .right: x = old.maxX - width
        default: x = format.matrix.tx
        }
        guard width <= draft.page.bounds(for: .cropBox).width + 1 else { throw Problem.overflow }
        guard let data = fragment(text, x: x), let work = PDFObjects(bytes, page),
            work.importObjects(from: data, sourcePage: 0, at: Int(original.id) + 1, inheriting: original),
            work.remove(original), let result = work.result()
        else { throw Problem.invalid }
        return try verify(result)
    }

    private func fragment(_ string: String, x: CGFloat) -> Data? {
        var media = draft.page.bounds(for: .mediaBox)
        let output = NSMutableData()
        guard let consumer = CGDataConsumer(data: output),
            let cg = CGContext(consumer: consumer, mediaBox: &media, nil)
        else { return nil }
        let content = NSAttributedString(
            string: string, attributes: [.font: activeFont, .foregroundColor: draft.color])
        let line = CTLineCreateWithAttributedString(content)
        cg.beginPDFPage(nil)
        cg.translateBy(x: x, y: format.matrix.ty)
        cg.scaleBy(x: stretch, y: 1)
        cg.textMatrix = .identity
        cg.textPosition = .zero
        CTLineDraw(line, cg)
        cg.endPDFPage()
        cg.closePDF()
        return EmbeddedText.prepared(output as Data, text: string)
    }

    private func wordBreaks(in string: String) -> Set<Int> {
        var result = Set<Int>()
        var count = 0
        var separated = false
        var hasPrev = false
        for c in string {
            if c.isWhitespace {
                separated = true
                continue
            }
            if hasPrev && separated { result.insert(count) }
            count += 1
            separated = false
            hasPrev = true
        }
        return result
    }

    // Check the actual saved objects, not a string found elsewhere on the
    // page. A second reader confirms the replacement can be selected.
    private func verify(_ data: Data) throws -> Data {
        guard let check = PDFObjects(data, page) else { throw Problem.invalid }
        let all = check.items().filter { $0.kind == 1 }
        let count = all.count - runs.count + 1
        guard count >= (text.isEmpty ? 0 : 1), count <= 512 else {
            throw Problem.invalid
        }
        let survivors = runs.enumerated().compactMap { $0.offset == slot ? nil : $0.element }
        var cursor = 0
        var edited = [PDFObjects.Item]()
        for run in all {
            if cursor < survivors.count {
                let old = survivors[cursor].rect
                if abs(old.minX - run.rect.minX) < 0.6, abs(old.minY - run.rect.minY) < 0.6,
                    abs(old.width - run.rect.width) < 0.8, abs(old.height - run.rect.height) < 0.8
                {
                    cursor += 1
                    continue
                }
            }
            edited.append(run)
        }
        guard cursor == survivors.count, edited.count == count else { throw Problem.layout }
        var region = CGRect.null
        let crop = draft.page.bounds(for: .cropBox).insetBy(dx: -0.8, dy: -0.8)
        for run in edited {
            guard let f = check.format(run), abs(f.matrix.ty - format.matrix.ty) < 0.5,
                run.rect.width > 0, run.rect.height > 0
            else { throw Problem.invalid }
            guard contentID < 0 || check.contentID(run) == contentID else { throw Problem.layout }
            guard crop.union(original.rect).contains(run.rect) else { throw Problem.overflow }
            if let block = draft.paragraph,
                run.rect.minX < block.left - 1.5 || run.rect.maxX > block.left + block.width + 1.5
                    || run.rect.minY < block.bottom - 0.8 || run.rect.maxY > block.top + 0.8
            {
                throw Problem.overflow
            }
            region = region.union(run.rect)
        }
        for oldRun in survivors {
            let old = oldRun.rect
            let overlap = region.intersection(old)
            if !overlap.isNull && overlap.width > 0.65 && overlap.height > 0.65,
                !original.rect.insetBy(dx: -0.65, dy: -0.65).contains(overlap)
            {
                throw Problem.overflow
            }
        }
        guard !text.isEmpty else { return data }
        let expected = text.filter { !$0.isWhitespace }
        let contents = check.joinedText(edited[...])
        let expectedBreaks = wordBreaks(in: text)
        let actualBreaks = wordBreaks(in: contents)
        guard contents.filter({ !$0.isWhitespace }) == expected,
            expectedBreaks == actualBreaks,
            let pageView = PDFDocument(data: data)?.page(at: page),
            let found = pageView.selection(for: region.insetBy(dx: -0.8, dy: -1))?.string,
            found.filter({ !$0.isWhitespace }).contains(expected)
        else { throw Problem.invalid }
        return data
    }
}
