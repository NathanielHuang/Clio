import CoreGraphics
import Foundation
import zlib

/// Built on the compiler queue, once per PDF. Only the bounded scroll table
/// crosses into WebKit. More detailed positions stay with this compilation.
struct TeXScrollIndex {
    // [source line, fraction down the PDF, fraction through the wrapped source line]
    let points: [[Double]]
    let range: [Double]

    private struct Row {
        let page: Int
        // Same coordinates as synctex view: x, bottom measured from top, width, height.
        let box: CGRect
        var center: CGFloat { box.minY - box.height / 2 }
    }
    private var wrapped = [Int: [Row]]()
    private var equations = [Int: [Int]]()
    private var targets = [Int: Row]()

    // A CLI query can return the first of many matches for one input line.
    // Keep the normal SyncTeX lookup for single text lines and other files.
    func forward(_ line: Int, fraction: Double) -> (Int, CGRect)? {
        if let row = targets[line] { return (row.page, row.box) }
        guard let rows = wrapped[line], fraction.isFinite else { return nil }
        let row = rows[min(rows.count - 1, Int(max(0, min(1, fraction)) * Double(rows.count)))]
        return (row.page, row.box)
    }

    func backward(_ line: Int, page: Int, y: CGFloat) -> (line: Int, fraction: Double) {
        if let lines = equations[line] {
            for n in lines {
                guard let row = targets[n], row.page == page else { continue }
                if abs(row.center - y) <= row.box.height / 2 + 1 { return (n, 0) }
            }
        }
        if let rows = wrapped[line], let i = rows.indices.filter({ rows[$0].page == page })
            .min(by: { abs(rows[$0].center - y) < abs(rows[$1].center - y) }) {
            return (line, (Double(i) + 0.5) / Double(rows.count))
        }
        return (line, 0)
    }

    init(_ product: TeXProduct) {
        let path = product.pdf.deletingPathExtension().appendingPathExtension("synctex.gz").path
        guard let pdf = CGPDFDocument(product.pdf as CFURL), pdf.numberOfPages > 0,
            let stream = gzopen(path, "rb")
        else {
            points = []
            range = [0, 1]
            return
        }
        defer { gzclose(stream) }
        var top = [0.0]
        for i in 1...pdf.numberOfPages {
            let height = pdf.page(at: i)?.getBoxRect(.mediaBox).height ?? 0
            top.append(top[i - 1] + (height.isFinite && height > 0 ? height : 792))
        }
        let total = top[pdf.numberOfPages]
        var tags = Set<Int>()
        var boxes = [Int: [Row]]()
        var baselines = [Int: [Row]]()
        var page = 0
        var verticalDepth = 0, bodyDepth = 0, headDepth = 0
        var unit = 1.0
        var magnification = 1000.0
        var offset = 0.0
        var y = 0.0
        var buffer = [CChar](repeating: 0, count: 8192)
        buffer.withUnsafeMutableBufferPointer { storage in
            let line = storage.baseAddress!
            var end: UnsafeMutablePointer<CChar>?
            while gzgets(stream, line, Int32(storage.count)) != nil {
                switch line.pointee {
                case 73:  // Input:tag:path
                    let fields = String(cString: line).trimmingCharacters(in: .newlines)
                        .split(separator: ":", maxSplits: 2)
                    if fields.count == 3, fields[0] == "Input", let tag = Int(fields[1]),
                        product.original(String(fields[2])) == product.source
                    {
                        tags.insert(tag)
                    }
                case 77, 85, 89:
                    let fields = String(cString: line).trimmingCharacters(in: .newlines)
                        .split(separator: ":", maxSplits: 1)
                    guard fields.count == 2, let v = Double(fields[1]), v.isFinite else { continue }
                    switch fields[0] {
                    case "Magnification": magnification = v
                    case "Unit": unit = v
                    case "Y Offset": offset = v
                    default: break
                    }
                case 123:  // {page
                    page = strtol(line + 1, nil, 10)
                    verticalDepth = 0
                    bodyDepth = 0
                    headDepth = 0
                    y = 0
                case 125: page = 0
                case 93:  // ] end of a vertical box
                    if verticalDepth == headDepth { headDepth = 0 }
                    verticalDepth = max(0, verticalDepth - 1)
                default:
                    // A node is type+tag,line[,column]:x,y[:dimensions].
                    // '=' reuses the previous ordinate, even across input tags.
                    guard page > 0, page < top.count, (48...57).contains(line[1]),
                        let colon = strchr(line, 58), let comma = strchr(colon + 1, 44)
                    else { continue }
                    if comma[1] != 61 { y = strtod(comma + 1, nil) }
                    let kind = line.pointee
                    let scale = unit * magnification / 1000 / 65781.76
                    let height = top[page] - top[page - 1]
                    if kind == 91 {  // [
                        verticalDepth += 1
                        // LaTeX ships the running head and body as sibling vboxes.
                        // The footer after the body may carry the next source line
                        // (including the closing tag of a page-spanning equation).
                        if verticalDepth == 3, let dims = strchr(comma + 1, 58),
                            let h = strchr(dims + 1, 44) {
                            let size = strtod(h + 1, nil) * scale
                            if size > height * 0.35 { bodyDepth = verticalDepth }
                            else if bodyDepth == 0 && size < height * 0.08 && y * scale < height * 0.22 {
                                headDepth = verticalDepth
                            }
                        }
                        continue
                    }
                    guard headDepth == 0, verticalDepth >= bodyDepth else { continue }
                    guard kind == 40 || kind == 120 || kind == 103,  // horizontal box, text, glue
                        tags.contains(strtol(line + 1, &end, 10)),
                        let next = end, next.pointee == 44, next < colon
                    else { continue }
                    let number = strtol(next + 1, nil, 10)
                    guard number > 0, number <= Int(Int32.max) else { continue }
                    let pt = y * scale + offset / 65781.76
                    guard pt > height * 0.09, pt < height * 0.93 else { continue }
                    if kind != 40 {
                        // Several input lines can share a paragraph's closing box tag.
                        guard pt > height * 0.13, pt < height * 0.87,
                            boxes[number] == nil else { continue }
                        if let last = baselines[number]?.last, last.page == page - 1,
                            abs(last.box.minY - pt) < 3 { continue }
                        let rect = CGRect(x: 0, y: pt, width: 0, height: 0)
                        baselines[number, default: []].append(Row(page: page - 1, box: rect))
                        continue
                    }
                    guard let dims = strchr(comma + 1, 58),
                        let h = strchr(dims + 1, 44), let d = strchr(h + 1, 44) else { continue }
                    let width = strtod(dims + 1, nil) * scale
                    let ascent = strtod(h + 1, nil) * scale
                    let depth = strtod(d + 1, nil) * scale
                    // Exclude empty struts, nested symbols and running page numbers.
                    guard width >= 24, ascent > 0, ascent + depth >= 3, ascent + depth <= height,
                        depth > 0 || (pt > height * 0.13 && pt < height * 0.87) else { continue }
                    let rect = CGRect(x: strtod(colon + 1, nil) * scale, y: pt + depth,
                        width: width, height: ascent + depth)
                    let row = Row(page: page - 1, box: rect)
                    if let last = boxes[number]?.last, last.page == row.page,
                        abs(last.center - row.center) < max(3, min(last.box.height, rect.height) * 0.5) {
                        continue
                    }
                    boxes[number, default: []].append(row)
                }
            }
        }

        let source = (product.inputs.sourceText ?? "").split(separator: "\n", omittingEmptySubsequences: false)
        // amsmath often attributes every printed row to \end{align}. Only
        // infer individual line numbers when the source and output agree.
        var start: (name: Substring, line: Int)?
        let displays: Set<Substring> = ["align", "alignat", "flalign", "gather", "multline"]
        for (i, raw) in source.enumerated() {
            let text = raw.drop(while: { $0 == " " || $0 == "\t" })
            guard text.hasPrefix("\\begin{") || text.hasPrefix("\\end{"),
                let brace = text.firstIndex(of: "}"), let open = text.firstIndex(of: "{")
            else { continue }
            let name = text[text.index(after: open)..<brace].prefix(while: { $0 != "*" })
            guard displays.contains(name) else { continue }
            if text.hasPrefix("\\begin") { start = (name, i + 1); continue }
            defer { start = nil }
            guard let start, start.name == name, let rows = boxes[i + 1], rows.count > 1 else { continue }
            let lines = ((start.line + 1)..<(i + 1)).filter {
                let s = source[$0 - 1].drop(while: { $0 == " " || $0 == "\t" })
                return !s.isEmpty && !s.hasPrefix("%") && !s.hasPrefix("\\label{")
            }
            boxes[i + 1] = nil
            guard lines.count == rows.count else { continue }
            equations[i + 1] = lines
            for (n, row) in zip(lines, rows) {
                boxes[n] = [row]
                targets[n] = row
            }
        }

        var anchors = [[Double]]()
        var first = pdf.numberOfPages, last = 0
        for n in Set(boxes.keys).union(baselines.keys).sorted() {
            guard n <= source.count else { continue }
            let text = source[n - 1].drop(while: { $0 == " " || $0 == "\t" })
            guard !text.isEmpty, !text.hasPrefix("%"), !text.hasPrefix("\\end{") else { continue }
            var rows = boxes[n] ?? baselines[n] ?? []
            // A caption can carry both its own box and its figure's outer box.
            if rows.count > 1 && rows.contains(where: { $0.box.height > 36 }) {
                let body = rows.filter { $0.box.height <= 36 }
                rows = body.isEmpty ? [rows[0]] : body
            }
            if rows.count > 1 && rows[0].box.width > 0 { wrapped[n] = rows }
            if let row = rows.first, row.box.height > 36 { targets[n] = row }
            for (i, row) in rows.enumerated() {
                first = min(first, row.page)
                last = max(last, row.page + 1)
                anchors.append([Double(n), (top[row.page] + row.center) / total,
                    (Double(i) + 0.5) / Double(rows.count)])
            }
        }
        let count = min(1024, anchors.count)
        points = (0..<count).map { anchors[$0 * (anchors.count - 1) / max(1, count - 1)] }
        range = product.root == product.source || last == 0 ? [0, 1] : [top[first] / total, top[last] / total]
    }
}
