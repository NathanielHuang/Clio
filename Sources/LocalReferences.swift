import AppKit
import PDFKit

// Resolve only numbered text near the cursor. Internal PDF links always win.
// The index owns no PDFKit pages or views and is discarded with each revision.
final class LocalReferences {
    struct Hit {
        let key: String
        let range: NSRange
        let label: String
    }
    struct Target {
        let page: Int
        let range: NSRange
    }
    static let pattern = try! NSRegularExpression(
        pattern:
            #"(?i)(图|圖|表|\bfig(?:ure)?\.?|\btable|式|\beq(?:uation)?\.?)\s*[\(（]?\s*([A-Z]?\d+(?:[.-]\d+)*[a-z]?)\s*[\)）]?|\[(\d{1,5})\]|[（(]([A-Z]?\d+(?:[.-]\d+)*[a-z]?)[)）]"#
    )
    static func entries(_ line: String, offset: Int = 0) -> [Hit] {
        let ns = line as NSString
        return pattern.matches(in: line, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            let prefix: String
            let number: String
            if match.range(at: 3).location != NSNotFound {
                prefix = "bib"
                number = ns.substring(with: match.range(at: 3))
            } else if match.range(at: 4).location != NSNotFound {
                prefix = "eq"
                number = ns.substring(with: match.range(at: 4)).lowercased()
            } else {
                let word = ns.substring(with: match.range(at: 1)).lowercased()
                prefix =
                    word == "表" || word == "table"
                    ? "table" : (word == "式" || word.hasPrefix("eq") ? "eq" : "fig")
                number = ns.substring(with: match.range(at: 2)).lowercased()
            }
            guard !number.isEmpty else { return nil }
            return Hit(
                key: prefix + number,
                range: NSRange(location: offset + match.range.location, length: match.range.length),
                label: ns.substring(with: match.range).trimmingCharacters(in: .whitespaces))
        }
    }
    static func index(_ bytes: Data, cancelled: () -> Bool = { false }) -> [String: Target] {
        guard let doc = PDFDocument(data: bytes), !doc.isLocked, doc.allowsCopying else { return [:] }
        var map = [String: Target]()
        var scores = [String: Int]()
        for i in 0..<doc.pageCount {
            guard !cancelled() else { return [:] }
            autoreleasepool {
                guard let page = doc.page(at: i), let text = page.string as NSString? else { return }
                text.enumerateSubstrings(in: NSRange(location: 0, length: text.length), options: .byLines) {
                    line, range, _, _ in
                    guard let line, line.utf16.count < 4096 else { return }
                    let value = line as NSString
                    for entry in entries(line) {
                        let start = value.substring(to: entry.range.location).trimmingCharacters(
                            in: .whitespaces)
                        let tail = value.substring(from: entry.range.upperBound).trimmingCharacters(
                            in: .whitespaces)
                        var score = 1
                        if entry.key.hasPrefix("eq") {
                            guard tail.isEmpty, entry.label.hasPrefix("(") || entry.label.hasPrefix("（") else {
                                continue
                            }
                            if !start.isEmpty { score += 1 }
                        } else {
                            guard start.isEmpty else { continue }
                            if entry.key.hasPrefix("bib") {
                                if i >= doc.pageCount / 2 { score += 1 }
                            } else {
                                let lower = tail.lowercased()
                                if [
                                    "中", "所示", "显示", "给出", "shows ", "illustrates ", "presents ", "is ", "and ",
                                ].contains(where: lower.hasPrefix) {
                                    continue
                                }
                                if let first = tail.first, ":.：、—".contains(first) { score += 2 }
                            }
                        }
                        guard score > (scores[entry.key] ?? 0) else { continue }
                        scores[entry.key] = score
                        let absolute = NSRange(
                            location: range.location + entry.range.location, length: entry.range.length)
                        map[entry.key] = Target(page: i, range: absolute)
                    }
                }
            }
        }
        return map
    }
    private var results: [String: Target]?
    private var scanning: BlockOperation?
    private var pending: (([String: Target]) -> Void)?
    deinit { scanning?.cancel() }
    func lookup(_ hit: Hit, bytes: Data, then: @escaping (Target) -> Void) {
        if let results {
            if let target = results[hit.key] { then(target) }
            return
        }
        pending = { map in if let target = map[hit.key] { then(target) } }
        guard scanning == nil else { return }
        let work = BlockOperation()
        scanning = work
        work.addExecutionBlock { [weak self, weak work] in
            let output = Self.index(bytes) { work?.isCancelled != false }
            guard work?.isCancelled == false else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.results = output
                self.scanning = nil
                self.pending?(output)
                self.pending = nil
            }
        }
        DispatchQueue.global(qos: .utility).async { work.start() }
    }
}

extension Reader {
    func localHover(_ point: CGPoint, page: PDFPage) {
        if peekTask != nil && hitBox.contains(point) && peekLink == nil { return }
        endHover()
        guard current?.allowsCopying == true else { return }
        hitBox = CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8)
        let ticket = hoverID
        let job = DispatchWorkItem { [weak self, weak page] in
            guard let self, let page, page.document === self.current, self.hoverID == ticket,
                let text = page.string as NSString?
            else { return }
            self.peekTask = nil
            let index = page.characterIndex(at: self.pdf.convert(point, to: page))
            guard index != NSNotFound, index >= 0, index < text.length else { return }
            let line = text.lineRange(for: NSRange(location: index, length: 0))
            guard line.length < 4096,
                let entry = LocalReferences.entries(text.substring(with: line), offset: line.location).first(
                    where: { NSLocationInRange(index, $0.range) }),
                let location = page.selection(for: entry.range)?.bounds(for: page)
            else { return }
            self.hitBox = self.pdf.convert(location, from: page)
            guard self.hitBox.insetBy(dx: -2, dy: -2).contains(point) else { return }
            let source = self.index(page)
            self.references.lookup(entry, bytes: self.bytes) { [weak self] dest in
                guard let self, self.hoverID == ticket, self.window != nil, self.findBar.isHidden,
                    !self.editing,
                    source != dest.page || NSIntersectionRange(entry.range, dest.range).length == 0,
                    let target = self.current?.page(at: dest.page),
                    let box = target.selection(for: dest.range)?.bounds(for: target)
                else { return }
                let paper = target.bounds(for: .cropBox)
                let ref: ReadingReference
                if entry.key.hasPrefix("bib") || entry.key.hasPrefix("eq") {
                    let h: CGFloat = entry.key.hasPrefix("eq") ? 108 : 132
                    let y = entry.key.hasPrefix("eq") ? box.midY - h / 2 : box.maxY - h + 14
                    let rect = CGRect(x: paper.minX + 10, y: y, width: paper.width - 20, height: h)
                        .intersection(paper)
                    guard !rect.isEmpty else { return }
                    ref = ReadingReference(
                        title: entry.label, rect: rect,
                        highlight: ReadingTarget.line(on: target, near: CGPoint(x: box.midX, y: box.midY)))
                } else {
                    ref = ReadingReference.region(
                        on: target, at: CGPoint(x: box.midX, y: box.midY), link: entry.label)
                }
                self.showReference(ref, target: target)
            }
        }
        peekTask = job
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: job)
    }
}
