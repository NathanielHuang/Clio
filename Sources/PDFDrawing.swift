import AppKit
import PDFKit

/// New shapes need no changes to the underlying page content. Keep a value
/// snapshot per stroke so undo and background recovery never touch a live
/// PDFPage or an annotation that can subsequently be dragged or recolored.
struct PDFDrawing {
    let id = UUID()
    let page: Int
    private let type: PDFAnnotationSubtype
    private let bounds: CGRect
    private let color: NSColor
    private let interior: NSColor?
    private let width: CGFloat
    private let paths: [CGPath]
    private let start, end: CGPoint
    private let head, tail: PDFLineStyle

    init?(_ note: PDFAnnotation, page: Int) {
        switch note.type {
        case "Square": type = .square
        case "Circle": type = .circle
        case "Ink": type = .ink
        case "Line": type = .line
        default: return nil
        }
        self.page = page
        bounds = note.bounds
        color = note.color
        width = note.border?.lineWidth ?? 1
        interior = type == .square || type == .circle ? note.interiorColor : nil
        paths = type == .ink ? (note.paths ?? []).map { $0.cgPath } : []
        start = type == .line ? note.startPoint : .zero
        end = type == .line ? note.endPoint : .zero
        head = type == .line ? note.startLineStyle : .none
        tail = type == .line ? note.endLineStyle : .none
    }

    func apply(to doc: PDFDocument) -> PDFAnnotation? {
        guard let target = doc.page(at: page) else { return nil }
        let note = PDFAnnotation(bounds: bounds, forType: type, withProperties: nil)
        let edge = PDFBorder()
        edge.lineWidth = width
        note.border = edge
        note.color = color
        if let interior { note.interiorColor = interior }
        if type == .line {
            note.startPoint = start
            note.endPoint = end
            note.startLineStyle = head
            note.endLineStyle = tail
        }
        for path in paths { note.add(NSBezierPath(cgPath: path)) }
        target.addAnnotation(note)
        return note.page === target ? note : nil
    }
}

/// The base data is shared by all drawing revisions. Only export, save or
/// another editor that rewrites page objects needs a new complete PDF.
struct DrawingSnapshot {
    let base: Data
    let baseID: UUID
    // A recovery write often finishes before the user presses Save. Its
    // result belongs only to this specific immutable set of strokes.
    private final class Cache {
        let lock = NSLock()
        var output: Data?
    }
    private var cache = Cache()
    private(set) var marks: [PDFDrawing]

    init(base: Data, marks: [PDFDrawing] = [], baseID: UUID = UUID()) {
        self.base = base
        self.baseID = baseID
        self.marks = marks
    }

    mutating func append(_ mark: PDFDrawing) {
        cache = Cache()
        marks.append(mark)
    }

    mutating func remove(at index: Int) {
        cache = Cache()
        marks.remove(at: index)
    }

    func encoded() throws -> Data {
        guard !marks.isEmpty else { return base }
        // Recovery and export can ask for the same snapshot concurrently.
        return try cache.lock.withLock {
            if let output = cache.output { return output }
            let output = try render()
            cache.output = output
            return output
        }
    }

    private func render() throws -> Data {
        guard let doc = PDFDocument(data: base), marks.allSatisfy({ $0.apply(to: doc) != nil }),
            let updated = doc.dataRepresentation(), let check = PDFDocument(data: updated),
            check.pageCount == doc.pageCount,
            Set(marks.map(\.page)).allSatisfy({ i in
                check.page(at: i)?.annotations.count == doc.page(at: i)?.annotations.count
            })
        else { throw TeXFailure("无法写入新增图形，原文件未改动。") }
        return updated
    }
}

extension Reader {
    // A single change can be anywhere in the pending stack, including a line
    // underneath a later shape. Keep the same PDFKit document and page tiles.
    func restoreDrawing(_ target: Revision) -> PDFPage? {
        guard let doc = current, drawing.baseID == target.baseID, pageOrder == target.pageOrder,
            organizer == nil, !cropMode, drawing.marks.count == liveMarks.count,
            abs(drawing.marks.count - target.marks.count) == 1
        else { return nil }
        let adding = target.marks.count > liveMarks.count
        let (more, fewer) = adding ? (target.marks, drawing.marks) : (drawing.marks, target.marks)
        let i = fewer.indices.first { more[$0].id != fewer[$0].id } ?? fewer.count
        guard fewer[i...].indices.allSatisfy({ more[$0 + 1].id == fewer[$0].id }),
            let page = doc.page(at: more[i].page)
        else { return nil }
        if adding {
            guard let note = more[i].apply(to: doc) else { return nil }
            // PDFKit appends. Put only subsequent pending marks on this page back on top.
            for other in liveMarks[i...] where other.page === page {
                page.removeAnnotation(other)
                page.addAnnotation(other)
                guard other.page === page else { return nil }
            }
            liveMarks.insert(note, at: i)
        } else {
            let note = liveMarks[i]
            guard note.page === page, page.annotations.contains(where: { $0 === note }) else { return nil }
            page.removeAnnotation(note)
            guard !page.annotations.contains(where: { $0 === note }) else { return nil }
            liveMarks.remove(at: i)
        }
        drawing = DrawingSnapshot(base: drawing.base, marks: target.marks, baseID: target.baseID)
        // Undo will rebuild the controls after moving the history cursor.
        editSession.select([], refresh: false)
        endHover()
        return page
    }

    func mergeDrawings() throws {
        guard !drawing.marks.isEmpty else { return }
        let updated = try drawing.encoded()
        drawing = DrawingSnapshot(base: updated)
        engine = nil
        objects = []
    }

    func completePDF() throws -> Data {
        try mergeDrawings()
        return drawing.base
    }
}
