import PDFKit

/// Never pass a PDFKit string range to characterBounds(at:). On TeX pages
/// with math, ligatures or margin numbers the two indices can drift apart.
/// Use text, baselines and outlines from the same PDFium text page.
enum ReadingTarget {
    fileprivate struct Glyph {
        let value: Unicode.Scalar
        let bounds: CGRect
        let origin, end: CGFloat
        let baseline, size: CGFloat
    }

    fileprivate struct Run {
        let glyphs: [Glyph]
        let bounds: CGRect
        let key: String
        init(_ glyphs: [Glyph]) {
            self.glyphs = glyphs
            bounds = glyphs.reduce(CGRect.null) { $0.union($1.bounds) }
            key = normalized(String(String.UnicodeScalarView(glyphs.map(\.value))))
        }

        func match(_ title: String) -> CGRect? {
            guard !title.isEmpty else { return nil }
            if key == title { return bounds }
            // Run-in headings can be followed by an entire paragraph.
            guard key.hasPrefix(title), title.count >= 2, title.contains(where: \.isLetter) else { return nil }
            var count = 0
            var rect = CGRect.null
            for glyph in glyphs {
                rect = rect.union(glyph.bounds)
                count += normalized(String(glyph.value)).count
                if count >= title.count { return rect }
            }
            return nil
        }
    }
    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Keep geometry for one page and a lightweight outline index. No native
    /// PDFium resources or strong references to the reader survive a lookup.
    final class Geometry {
        private weak var lastPage: PDFPage?
        private var lastCrop = CGRect.null
        private var runs = [Run]()
        private weak var indexedDocument: PDFDocument?
        private var anchors = [Int: [(CGPoint, String)]]()

        // Link annotations often have no label (or just "4.2"). Resolve the
        // matching outline destination, not the chapter enclosing this page.
        func heading(in reader: Reader, on page: PDFPage, at pt: CGPoint) -> String? {
            guard let doc = reader.current else { return nil }
            if indexedDocument !== doc {
                indexedDocument = doc
                anchors.removeAll()
                var budget = 4096
                func record(_ parent: PDFOutline, _ level: Int) {
                    guard level < 24 else { return }
                    for i in 0..<parent.numberOfChildren {
                        guard budget > 0 else { return }
                        budget -= 1
                        guard let child = parent.child(at: i) else { continue }
                        if let dest = child.destination, let p = dest.page, let name = child.label {
                            anchors[reader.index(p), default: []].append((dest.point, name))
                        }
                        record(child, level + 1)
                    }
                }
                if let root = doc.outlineRoot { record(root, 0) }
            }
            return anchors[reader.index(page)]?.first {
                abs($0.0.y - pt.y) < 1 && abs($0.0.x - pt.x) < 1
            }?.1
        }

        fileprivate func rows(_ page: PDFPage, crop: CGRect, reader: Reader) -> [Run] {
            if lastPage === page && lastCrop == crop { return runs }
            lastPage = page
            lastCrop = crop
            runs.removeAll(keepingCapacity: false)
            guard let source = PDFObjects(reader.bytes, reader.index(page)),
                let text = FPDFText_LoadPage(source.page)
            else { return [] }
            defer {
                FPDFText_ClosePage(text)
                withExtendedLifetime(source) {}
            }
            let count = FPDFText_CountChars(text)
            guard count > 0, count <= 100_000 else { return [] }
            var glyphs = [Glyph]()
            glyphs.reserveCapacity(Int(count))
            for i in 0..<count {
                guard let value = Unicode.Scalar(FPDFText_GetUnicode(text, i)), value.value > 32,
                    !value.properties.isWhitespace, FPDFText_IsGenerated(text, i) == 0
                else { continue }
                var left = 0.0
                var right = 0.0
                var bottom = 0.0
                var top = 0.0
                var x = 0.0
                var y = 0.0
                guard FPDFText_GetCharBox(text, i, &left, &right, &bottom, &top) != 0,
                    FPDFText_GetCharOrigin(text, i, &x, &y) != 0,
                    left < right, bottom < top, y.isFinite
                else { continue }
                let box = CGRect(x: left, y: bottom, width: right - left, height: top - bottom).intersection(
                    crop)
                guard !box.isEmpty, box.width < crop.width * 0.65 else { continue }
                let em = max(box.height, min(150, FPDFText_GetFontSize(text, i)))
                var cell = ClioBounds()
                let end = FPDFText_GetLooseCharBox(text, i, &cell) != 0 ? CGFloat(cell.right) : box.maxX
                glyphs.append(Glyph(value: value, bounds: box, origin: x, end: max(box.maxX, end),
                    baseline: y, size: em))
            }
            glyphs.sort { $0.baseline > $1.baseline }
            var start = 0
            while start < glyphs.count {
                let first = glyphs[start]
                var end = start + 1
                while end < glyphs.count && first.baseline - glyphs[end].baseline < max(1, first.size * 0.14) {
                    end += 1
                }
                var run = [Glyph]()
                for g in glyphs[start..<end].sorted(by: { $0.bounds.minX < $1.bounds.minX }) {
                    if let previous = run.last {
                        let gap = g.bounds.minX - previous.bounds.maxX
                        let size = max(previous.size, g.size)
                        let marginal =
                            min(previous.size, g.size) < 0.72 * size
                            && (previous.bounds.maxX < crop.minX + 0.22 * crop.width
                                || g.bounds.minX > crop.maxX - 0.22 * crop.width)
                        if gap > size * 1.65 || (marginal && gap > size * 0.36) {
                            runs.append(Run(run))
                            run.removeAll(keepingCapacity: true)
                        }
                    }
                    run.append(g)
                }
                if !run.isEmpty { runs.append(Run(run)) }
                start = end
            }
            return runs
        }

        // On pages without usable margin labels an inflated rectangle can
        // contain several lines. Match the selected ink, never the nearest
        // baseline to the rectangle's center (it may be the next line).
        func selectionBand(_ box: CGRect, text: String, size: CGFloat, on page: PDFPage, reader: Reader)
            -> SelectionBand?
        {
            // Keep punctuation and math symbols, which can be the whole selection.
            let selected = text.unicodeScalars.filter { $0.value > 32 && !$0.properties.isWhitespace }
            guard !selected.isEmpty else { return nil }
            var match: SelectionBand?
            for run in rows(page, crop: page.bounds(for: .cropBox), reader: reader)
            where run.bounds.intersects(box) {
                let cells = run.glyphs.filter { box.contains(CGPoint(x: $0.bounds.midX, y: $0.baseline)) }
                guard let first = cells.first, cells.lazy.map(\.value).elementsEqual(selected) else { continue }
                guard match == nil else { return nil }
                let ink = cells.reduce(CGRect.null) { $0.union($1.bounds) }
                match = SelectionBand(baseline: first.baseline, size: size, ink: ink)
            }
            return match
        }

        // Confirm the small, detached number on the printed baseline. In some TeX
        // PDFs it is the last string on the line but the leftmost ink on the paper.
        func numberedRows(_ page: PDFPage, reader: Reader) -> [NumberedRow] {
            let crop = page.bounds(for: .cropBox)
            let lines = rows(page, crop: crop, reader: reader)
            var result = [NumberedRow]()
            for (i, label) in lines.enumerated() where i + 1 < lines.count {
                guard label.bounds.maxX < crop.minX + crop.width * 0.22,
                    (1...6).contains(label.glyphs.count),
                    label.glyphs.allSatisfy({ (48...57).contains($0.value.value) }),
                    let number = label.glyphs.first, let first = lines[i + 1].glyphs.first,
                    number.size < first.size * 0.75, first.origin - label.bounds.maxX > first.size * 0.35,
                    abs(number.baseline - first.baseline) < first.size * 0.2
                else { continue }
                var last = first
                var ink = CGRect.null
                for run in lines[(i + 1)...] {
                    guard let glyph = run.glyphs.last, abs(glyph.baseline - first.baseline) < first.size * 0.2
                    else { break }
                    if glyph.end > last.end { last = glyph }
                    ink = ink.union(run.bounds)
                }
                // The label uses its own small font. PDFKit reports the height of
                // the adjacent text (and sometimes its width) for these digits.
                let cells = label.glyphs.map { glyph in
                    CGRect(x: glyph.origin, y: glyph.baseline - glyph.size * 0.2,
                        width: glyph.end - glyph.origin, height: glyph.size)
                        .union(glyph.bounds).intersection(crop)
                }
                let frame = cells.reduce(CGRect.null) { $0.union($1) }
                guard !frame.isEmpty, frame.maxX < first.origin,
                    frame.width <= number.size * CGFloat(cells.count) * 1.2 else { continue }
                result.append(NumberedRow(label: label.key, cells: cells, frame: frame,
                    textStart: first.origin, baseline: number.baseline, size: first.size,
                    band: SelectionBand(baseline: first.baseline, size: first.size, ink: ink),
                    tail: String(last.value), tailStart: last.origin, end: min(crop.maxX, last.end)))
            }
            return result
        }
    }

    // PDFKit applies the largest font descent on a line to every substring.
    // A math delimiter can reserve several lines even for one normal letter.
    struct SelectionBand {
        let baseline, size: CGFloat
        let ink: CGRect

        static func oversized(_ box: CGRect, for size: CGFloat) -> Bool {
            size > 0 && box.height > 1.65 * size
        }

        func fitted(_ box: CGRect) -> CGRect? {
            guard !ink.isEmpty, Self.oversized(box, for: max(size, ink.height)),
                box.minY <= baseline, baseline <= box.maxY else { return nil }
            // Keep a normal text cell around the baseline and include any
            // actual ink extending beyond it. Never change the selected width.
            let bottom = max(box.minY, min(baseline - size * 0.25, ink.minY - size * 0.06))
            let top = min(box.maxY, max(baseline + size * 0.94, ink.maxY + size * 0.06))
            return CGRect(x: box.minX, y: bottom, width: box.width, height: top - bottom)
        }
    }

    struct NumberedRow {
        let label: String
        let cells: [CGRect]
        let frame: CGRect
        let textStart, baseline, size: CGFloat
        let band: SelectionBand
        var gutter: CGFloat { frame.maxX }
        let tail: String
        let tailStart, end: CGFloat
    }

    static func line(on page: PDFPage, near point: CGPoint, title: String? = nil, fallback: CGRect? = nil)
        -> CGRect
    {
        let crop = page.bounds(for: .cropBox)
        let y = (crop.minY...crop.maxY).contains(point.y) ? point.y : max(crop.minY, crop.maxY - 48)
        let x = (crop.minX...crop.maxX).contains(point.x) ? point.x : crop.midX
        let window = CGRect(x: crop.minX, y: y - 40, width: crop.width, height: 59).intersection(crop)
        if let r = page.document?.delegate as? Reader, page.document === r.current {
            let rows = r.readingGeometry.rows(page, crop: crop, reader: r)
            let nearby = rows.filter { $0.bounds.intersects(window) }
            let chapter = fallback == nil ? r.readingGeometry.heading(in: r, on: page, at: point) : nil
            let key = normalized(chapter ?? title ?? "")
            // Some outline entries contain only the heading, omitting its printed number.
            if !key.isEmpty {
                var best: (CGFloat, CGRect)?
                for row in rows where abs(row.bounds.midY - y) <= 98 {
                    let box: CGRect
                    if let exact = row.match(key) {
                        box = exact
                    } else if key.count >= 3 && row.key.hasSuffix(key) {
                        box = row.bounds
                    } else {
                        continue
                    }
                    let distance = abs(box.midY - y) + min(21, abs(box.minX - x) * 0.12)
                    if best == nil || distance < best!.0 { best = (distance, box) }
                }
                if let best { return best.1 }
                // A bookmark can label a paragraph without printing a title.
                // Its raised anchor can lie exactly on the preceding baseline.
                // Point to the indented paragraph instead of shading unrelated text.
                if chapter != nil,
                    let start = nearby.filter({ row in
                        let b = row.bounds
                        return abs(b.minX - x) < max(3, b.height * 0.5) && b.height >= 4
                            && b.maxY <= y + 2 && y - b.midY < max(24, b.height * 3.2)
                            && row.key.count > 1
                    }).max(by: { $0.bounds.midY < $1.bounds.midY })
                {
                    let b = start.bounds
                    return CGRect(x: max(crop.minX, b.minX - 4), y: b.minY, width: 1, height: b.height)
                }
            }
            func score(_ run: Run) -> CGFloat {
                let b = run.bounds
                let dx = max(0, b.minX - x, x - b.maxX)
                let margin =
                    run.key.count <= 5 && run.key.allSatisfy(\.isNumber)
                    && (b.maxX < crop.minX + crop.width * 0.22 || b.minX > crop.maxX - crop.width * 0.22)
                // Hyperref targets are usually *above* a heading. SyncTeX reports
                // the actual text box instead, so prefer a centered line there.
                let above: CGFloat = fallback == nil && b.minY > y + 1 ? 18 : 0
                let small: CGFloat = b.height < 3 ? 12 : 0
                return abs(b.midY - y) + min(30, dx * 0.22) + above + small + (margin ? 52 : 0)
            }
            if let best = nearby.min(by: { score($0) < score($1) }), score(best) < 47 { return best.bounds }
        }

        // Preserve a valid SyncTeX box for image-only or encrypted pages.
        if let fallback {
            let box = fallback.intersection(crop)
            if !box.isEmpty { return box }
        }
        let lines = page.selection(for: window)?.selectionsByLine() ?? []
        let boxes = lines.map { $0.bounds(for: page).intersection(crop) }.filter {
            !$0.isEmpty && $0.intersects(window)
        }
        if let b = boxes.min(by: { abs($0.midY - y) < abs($1.midY - y) }) { return b }
        return CGRect(x: x - 2, y: y - 10, width: 14, height: 12).intersection(crop)
    }
}
