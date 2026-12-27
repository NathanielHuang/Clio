import AppKit
import PDFKit

// PDFKit can put an out-of-order margin label *after* the last letter and
// give that letter a negative advance. Removing the label fixes the text
// but leaves a missing letter (or a backwards highlight) at the line end.
final class ReadingSelectionIndex {
    private struct Line {
        let range, body, label: NSRange
        let row: ReadingTarget.NumberedRow
        let box: CGRect
        var reversedTail: Bool { body.length > 0 && body.location < label.location }

        func number(on page: PDFPage, within selected: NSRange? = nil) -> PaperSelection? {
            let digits = selected.map { NSIntersectionRange(label, $0) } ?? label
            guard digits.length > 0, let doc = page.document, let text = page.selection(for: digits)
            else { return nil }
            let first = digits.location - label.location
            let rect = row.cells[first..<(first + digits.length)].reduce(CGRect.null) { $0.union($1) }
            return PaperSelection.line(text, rect: rect, document: doc)
        }

        var tail: NSRange {
            NSRange(location: NSMaxRange(body) - row.tail.utf16.count, length: row.tail.utf16.count)
        }
        func rect(for part: NSRange, on page: PDFPage) -> CGRect? {
            guard NSMaxRange(part) == NSMaxRange(body), part.location <= tail.location else { return nil }
            let left: CGFloat
            if part.location == tail.location {
                left = row.tailStart
            } else if part.location == body.location {
                left = box.minX
            } else {
                // Exclude the backwards character when measuring the left edge.
                let prefix = NSRange(location: part.location, length: tail.location - part.location)
                guard let run = page.selection(for: prefix) else { return nil }
                left = run.bounds(for: page).minX
            }
            guard left > row.gutter, row.end > left else { return nil }
            return CGRect(x: left, y: box.minY, width: row.end - left, height: box.height)
        }
    }

    private final class Index {
        let crop: CGRect
        var lines = [Line]()

        init(_ page: PDFPage, reader: Reader) {
            crop = page.bounds(for: .cropBox)
            guard let text = page.string as NSString?, text.length > 0, text.length <= 100_000 else { return }
            var rows: [ReadingTarget.NumberedRow]?
            var start = 0
            while start < text.length {
                var next = 0
                var end = 0
                text.getLineStart(nil, end: &next, contentsEnd: &end, for: NSRange(location: start, length: 0))
                defer { start = next }
                guard end > start else { continue }
                let range = NSRange(location: start, length: end - start)
                func digit(_ offset: Int) -> CGRect? {
                    guard (48...57).contains(text.character(at: offset)),
                        let box = page.selection(for: NSRange(location: offset, length: 1))?.bounds(for: page),
                        box.minX < crop.minX + crop.width * 0.22
                    else { return nil }
                    return box
                }
                let suffix = digit(end - 1)
                let prefix = digit(start)
                guard prefix != nil || suffix != nil else { continue }
                if rows == nil {
                    rows = reader.readingGeometry.numberedRows(page, reader: reader)
                    if rows?.isEmpty == true { return }
                }
                let string = text.substring(with: range)
                // A leading or detached label also needs a second aligned number.
                // A lone tick or a small chapter number is not a line-number column.
                if let prefix, let rows,
                    let row = rows.first(where: {
                        abs(prefix.minX - $0.frame.minX) < 1 && prefix.minY - 1 <= $0.baseline
                            && $0.baseline <= prefix.maxY + 1 && string.hasPrefix($0.label)
                    }), rows.contains(where: { $0.label != row.label && abs($0.gutter - row.gutter) < 1 })
                {
                    let label = NSRange(location: start, length: row.cells.count)
                    guard let ink = page.selection(for: label)?.bounds(for: page),
                        abs(ink.maxX - row.gutter) < 1
                    else { continue }
                    var offset = NSMaxRange(label)
                    while offset < end && (text.character(at: offset) == 32 || text.character(at: offset) == 9)
                    {
                        offset += 1
                    }
                    let body = NSRange(location: offset, length: end - offset)
                    lines.append(Line(range: range, body: body, label: label, row: row, box: .null))
                    continue
                }
                guard let suffix,
                    let row = rows?.first(where: {
                        suffix.minY - 1 <= $0.baseline && $0.baseline <= suffix.maxY + 1
                            && string.hasSuffix($0.tail + $0.label)
                    })
                else { continue }
                let label = NSRange(location: end - row.cells.count, length: row.cells.count)
                let body = NSRange(location: start, length: label.location - start)
                guard let box = page.selection(for: body)?.bounds(for: page),
                    !box.isEmpty, box.minX > row.gutter, abs(box.maxX - row.tailStart) < 3,
                    row.end > row.tailStart, row.end - row.tailStart <= box.height * 2
                else { continue }
                lines.append(Line(range: range, body: body, label: label, row: row,
                    box: row.band.fitted(box) ?? box))
            }
            lines.sort { $0.row.frame.midY > $1.row.frame.midY }
        }
    }

    // Store only small value records; neither the page nor PDFium is retained.
    private let cache = NSMapTable<PDFPage, Index>(
        keyOptions: [.weakMemory, .objectPointerPersonality],
        valueOptions: .strongMemory)
    private func index(on page: PDFPage, in reader: Reader) -> Index {
        if let found = cache.object(forKey: page), found.crop == page.bounds(for: .cropBox) {
            return found
        }
        let index = Index(page, reader: reader)
        cache.setObject(index, forKey: page)
        return index
    }

    // A gesture starting on a label selects whole numbers in printed order.
    // Keep the hit padding out of the actual highlight and away from the text.
    final class NumberDrag {
        let page: PDFPage
        fileprivate let frame: CGRect
        fileprivate var end: (Int, CGFloat)?
        fileprivate init(page: PDFPage, frame: CGRect) {
            self.page = page
            self.frame = frame
        }
    }

    func beginNumbers(on page: PDFPage, at point: CGPoint, in reader: Reader) -> NumberDrag? {
        let crop = page.bounds(for: .cropBox)
        let padding = 4 / max(0.1, reader.pdf.scaleFactor)
        guard page.document === reader.current, point.x <= crop.minX + crop.width * 0.22 + padding
        else { return nil }
        let hits = index(on: page, in: reader).lines.lazy.filter { line in
            let row = line.row
            let dx = min(padding, (row.textStart - row.gutter) * 0.55)
            return row.frame.insetBy(dx: -dx, dy: -min(padding, row.size * 0.48)).contains(point)
        }
        guard
            let hit = hits.min(by: {
                abs($0.row.frame.midY - point.y) < abs($1.row.frame.midY - point.y)
            })
        else { return nil }
        return NumberDrag(page: page, frame: hit.row.frame)
    }

    func numbers(_ drag: NumberDrag, through page: PDFPage, at point: CGPoint, in reader: Reader)
        -> PaperSelection?
    {
        guard let doc = reader.current, drag.page.document === doc, page.document === doc else { return nil }
        let start = doc.index(for: drag.page)
        let end = doc.index(for: page)
        guard start < doc.pageCount, end < doc.pageCount else { return nil }
        let rows = index(on: page, in: reader).lines
        guard
            let target = rows.min(by: {
                abs($0.row.frame.midY - point.y) < abs($1.row.frame.midY - point.y)
            })
        else { return nil }
        let y = target.row.frame.midY
        if let last = drag.end, last == (end, y) { return nil }
        let forward = start < end || (start == end && drag.frame.midY >= y)
        let top = forward ? drag.frame.midY : y
        let bottom = forward ? y : drag.frame.midY
        let span = min(start, end)...max(start, end)
        var parts = [PDFSelection]()
        for n in span {
            guard let sheet = doc.page(at: n) else { return nil }
            for line in index(on: sheet, in: reader).lines {
                let center = line.row.frame.midY
                if n == span.lowerBound && center > top || n == span.upperBound && center < bottom { continue }
                if let label = line.number(on: sheet) { parts.append(label) }
            }
        }
        guard !parts.isEmpty else { return nil }
        drag.end = (end, y)
        return PaperSelection.join(parts, document: doc, numbers: true)
    }

    func adjusted(_ input: PDFSelection, in reader: Reader) -> PDFSelection {
        let pages = input.pages
        guard let doc = reader.current, !pages.isEmpty,
            pages.allSatisfy({ $0.document === doc && input.numberOfTextRanges(on: $0) == 1 })
        else { return input }
        var changedText = false
        var changedHeight = false
        var pieces = [PDFSelection]()
        var numbers = [PDFSelection]()
        func appendText(_ part: PDFSelection, on page: PDFPage, row: ReadingTarget.NumberedRow? = nil) {
            let box = part.bounds(for: page)
            var band = row?.band
            // Avoid extracting page geometry for ordinary text on unnumbered pages.
            if band == nil, let text = part.attributedString, text.length > 0,
                let font = text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
                ReadingTarget.SelectionBand.oversized(box, for: font.pointSize)
            {
                band = reader.readingGeometry.selectionBand(box, text: text.string, size: font.pointSize,
                    on: page, reader: reader)
            }
            if let rect = band?.fitted(box) {
                pieces.append(PaperSelection.line(part, rect: rect, document: doc))
                changedHeight = true
            } else {
                pieces.append(part)
            }
        }
        for part in input.selectionsByLine() {
            guard part.pages.count == 1, let page = part.pages.first, part.numberOfTextRanges(on: page) == 1
            else { return input }
            let range = part.range(at: 0, on: page)
            let index = index(on: page, in: reader)
            // PDFKit may include the terminating line feed in its range.
            guard
                let line = index.lines.first(where: {
                    range.location >= $0.range.location && range.location < NSMaxRange($0.range)
                        && NSMaxRange(range) <= NSMaxRange($0.range) + 1
                })
            else {
                appendText(part, on: page)
                continue
            }
            let body = NSIntersectionRange(line.body, range)
            let fixTail = line.reversedTail && NSMaxRange(range) > line.tail.location
            guard fixTail || body.length != NSIntersectionRange(line.range, range).length else {
                appendText(part, on: page, row: line.row)
                continue
            }
            changedText = true
            if body.length == 0 {
                if let label = line.number(on: page, within: range) { numbers.append(label) }
                continue
            }
            guard let text = page.selection(for: body) else { return input }
            if fixTail {
                guard let rect = line.rect(for: body, on: page) else { return input }
                pieces.append(PaperSelection.line(text, rect: rect, document: doc))
            } else {
                appendText(text, on: page, row: line.row)
            }
        }
        if pieces.isEmpty, !numbers.isEmpty {
            return PaperSelection.join(numbers, document: doc, numbers: true)
        }
        guard changedText || changedHeight, !pieces.isEmpty else { return input }
        return PaperSelection.join(pieces, document: doc, preserving: changedText ? nil : input)
    }

    // There may be no native selection at all when both ends fall in the
    // missing cell. Require a drag across its midpoint, never a plain click.
    func lastLetter(on page: PDFPage, from a: CGPoint, to b: CGPoint, in reader: Reader) -> PDFSelection? {
        guard let doc = reader.current, page.document === doc, abs(a.x - b.x) > 1,
            abs(a.x - b.x) < 100, abs(a.y - b.y) < 100
        else { return nil }
        for line in index(on: page, in: reader).lines where line.reversedTail {
            let mid = (line.row.tailStart + line.row.end) * 0.5
            guard let rect = line.rect(for: line.tail, on: page),
                rect.insetBy(dx: -1, dy: 0).contains(a), rect.insetBy(dx: -3, dy: 0).contains(b),
                min(a.x, b.x) <= mid, max(a.x, b.x) >= mid,
                let text = page.selection(for: line.tail)
            else { continue }
            return PaperSelection.join([PaperSelection.line(text, rect: rect, document: doc)], document: doc)
        }
        return nil
    }
}

// Keep PDFKit ranges for native selection commands. All Clio tools, including
// markup and pinning, use these same per-line bounds in page coordinates.
final class PaperSelection: PDFSelection {
    private var pieces = [PDFSelection]()
    private var rect: CGRect?
    private var nativeText = false
    private(set) var onlyNumbers = false

    static func line(_ text: PDFSelection, rect: CGRect, document: PDFDocument) -> PaperSelection {
        let line = PaperSelection(document: document)
        line.add(text)
        line.rect = rect
        return line
    }

    static func join(_ parts: [PDFSelection], document: PDFDocument, numbers: Bool = false,
        preserving input: PDFSelection? = nil) -> PaperSelection {
        let selection = PaperSelection(document: document)
        // A height-only correction must not reconstruct text or insert newlines.
        if let input {
            selection.add(input)
            selection.nativeText = true
        } else {
            selection.add(parts)
        }
        selection.pieces = parts
        selection.onlyNumbers = numbers
        selection.color = .clear
        return selection
    }

    override var string: String? {
        nativeText || pieces.isEmpty ? super.string : pieces.compactMap(\.string).joined(separator: "\n")
    }

    override var attributedString: NSAttributedString? {
        guard !nativeText, !pieces.isEmpty else { return super.attributedString }
        let text = NSMutableAttributedString()
        for part in pieces {
            if text.length > 0 { text.append(NSAttributedString(string: "\n")) }
            text.append(part.attributedString ?? NSAttributedString(string: part.string ?? ""))
        }
        return text
    }

    override func selectionsByLine() -> [PDFSelection] { pieces.isEmpty ? [self] : pieces }

    func write(to pasteboard: NSPasteboard) -> Bool {
        guard pages.first?.document?.allowsCopying == true, let text = attributedString, text.length > 0
        else { return false }
        pasteboard.clearContents()
        return pasteboard.writeObjects([text])
    }

    override func copy(with zone: NSZone? = nil) -> Any {
        let result = super.copy(with: zone)
        if let copy = result as? PaperSelection {
            copy.rect = rect
            copy.pieces = pieces
            copy.nativeText = nativeText
            copy.onlyNumbers = onlyNumbers
        }
        return result
    }

    override func bounds(for page: PDFPage) -> CGRect {
        if let rect { return pages.first === page ? rect : .null }
        return pieces.reduce(CGRect.null) { $1.pages.first === page ? $0.union($1.bounds(for: page)) : $0 }
    }

    func paint(in reader: Reader) {
        let visible = reader.pdf.visiblePages
        NSColor.selectedTextBackgroundColor.setFill()
        for line in pieces {
            guard let page = line.pages.first, visible.contains(page) else { continue }
            let box = line.bounds(for: page).intersection(page.bounds(for: reader.pdf.displayBox))
            if box.isEmpty { continue }
            let frame = reader.overlay.convert(reader.pdf.convert(box, from: page), from: reader.pdf)
            frame.fill()
        }
    }
}
