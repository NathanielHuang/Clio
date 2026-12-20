import CoreGraphics
import Foundation
import zlib

/// Built on the compiler queue, once per PDF. Only the compact table crosses
/// into WebKit. Keep the full SyncTeX file for exact, user-requested jumps.
struct TeXScrollIndex {
    let points: [[Double]]
    let range: [Double]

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
        var rows = [Int: Double]()
        var page = 0
        var first = pdf.numberOfPages
        var last = 0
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
                    y = 0
                case 125: page = 0
                default:
                    // A node is type+tag,line[,column]:x,y[:dimensions].
                    // '=' reuses the previous ordinate, even across input tags.
                    guard page > 0, page < top.count, (48...57).contains(line[1]),
                        let colon = strchr(line, 58), let comma = strchr(colon + 1, 44)
                    else { continue }
                    if comma[1] != 61 { y = strtod(comma + 1, nil) }
                    guard line.pointee != 91, tags.contains(strtol(line + 1, &end, 10)),
                        let next = end, next.pointee == 44, next < colon
                    else { continue }
                    let number = strtol(next + 1, nil, 10)
                    guard number > 0, number <= Int(Int32.max), rows[number] == nil else { continue }
                    // TeX scaled points → PDF points. Ignore running heads and page numbers.
                    let pt = (y * unit * magnification / 1000 + offset) / 65781.76
                    let height = top[page] - top[page - 1]
                    guard pt > height * 0.09, pt < height * 0.93 else { continue }
                    rows[number] = (top[page - 1] + pt) / total
                    first = min(first, page)
                    last = max(last, page)
                }
            }
        }
        let lines = rows.keys.sorted()
        let step = max(1, (lines.count + 1023) / 1024)
        points = stride(from: 0, to: lines.count, by: step).map { [Double(lines[$0]), rows[lines[$0]]!] }
        range =
            product.root == product.source || last == 0 ? [0, 1] : [top[first - 1] / total, top[last] / total]
    }
}
