import AppKit
import PDFKit

/// Deterministic, click-invariant whole-page layout model.
/// Works primarily from geometry/typography for untagged academic PDFs,
/// and incorporates Tagged PDF structure tree boundaries when present.
struct PageLayout {
    enum BlockKind: String {
        case paragraph, heading, caption, formula, table, figure, lineNumber, headerFooter
    }

    enum RunKind {
        case cjk, latinNumber, styled, inlineMath, link
    }

    struct InlineAtom {
        let id: Int
        let runs: [PDFObjects.Item]
        let rawText: String
        let bounds: CGRect
        let baseline: CGFloat
        let ascent: CGFloat
        let descent: CGFloat
        let advance: CGFloat
        let relativeOffsets: [Int32: CGPoint]
    }

    struct RunPiece {
        let item: PDFObjects.Item
        let text: String
        let format: PDFObjects.TextFormat
        let ink: NSColor
        let kind: RunKind
        let baselineOffset: CGFloat
        let isSmall: Bool
        let linkIndex: Int?
    }

    enum LineToken {
        case run(RunPiece)
        case atom(InlineAtom)

        var minX: CGFloat {
            switch self {
            case .run(let p): return p.item.rect.minX
            case .atom(let a): return a.bounds.minX
            }
        }
        var maxX: CGFloat {
            switch self {
            case .run(let p): return p.item.rect.maxX
            case .atom(let a): return a.bounds.maxX
            }
        }
        var itemIDs: [Int32] {
            switch self {
            case .run(let p): return [p.item.id]
            case .atom(let a): return a.runs.map(\.id)
            }
        }
    }

    struct VisualLine {
        let baseline: CGFloat
        let startX: CGFloat
        let maxX: CGFloat
        let bounds: CGRect
        let dominantSize: CGFloat
        let dominantFormat: PDFObjects.TextFormat
        let dominantInk: NSColor
        let runs: [RunPiece]
        let whitespaceRuns: [PDFObjects.Item]
        let inlineAtoms: [InlineAtom]
        let tokens: [LineToken]
        let structGroupID: Int?
        let structType: String?
        let captionPrefix: [PDFObjects.Item]

        var allTextItems: [PDFObjects.Item] {
            runs.map(\.item) + inlineAtoms.flatMap(\.runs) + whitespaceRuns
        }
    }

    struct Block {
        let id: Int
        let kind: BlockKind
        let columnID: Int?
        let bounds: CGRect
        let editable: Bool
        let lines: [VisualLine]
        let runIDs: Set<Int32>
        let objectIDs: Set<Int32>
        let captionPrefixIDs: Set<Int32>
        let structTag: String?
        let allItems: [PDFObjects.Item]

        var isTextEditable: Bool {
            editable && !lines.isEmpty
                && (kind == .paragraph || kind == .heading || kind == .caption || kind == .headerFooter)
        }
    }

    struct Column {
        let id: Int
        let bounds: CGRect
        let blockIDs: [Int]
    }

    // Anchor a user decision to a pair of consecutive visual lines, not to a
    // transient block ID. Each boundary has only one current decision.
    struct Boundary: Hashable {
        let x1, y1, x2, y2: CGFloat
        init(_ a: VisualLine, _ b: VisualLine) {
            x1 = a.startX.rounded()
            y1 = a.baseline.rounded()
            x2 = b.startX.rounded()
            y2 = b.baseline.rounded()
        }
    }
    typealias ManualOverrides = [Boundary: Bool]

    let pageIndex: Int
    let revisionID: UUID
    let cropBox: CGRect
    let columns: [Column]
    let blocks: [Block]
    let runToBlock: [Int32: Int]
    let objectToBlock: [Int32: Int]

    func block(forRun id: Int32) -> Block? {
        guard let bid = runToBlock[id], blocks.indices.contains(bid) else { return nil }
        return blocks[bid]
    }

    func block(forObject id: Int32) -> Block? {
        guard let bid = objectToBlock[id], blocks.indices.contains(bid) else { return nil }
        return blocks[bid]
    }

    func block(at point: CGPoint, tolerance: CGFloat = 2.5, editableOnly: Bool = true) -> Block? {
        let padded = blocks.enumerated().filter { (_, b) in
            (!editableOnly || b.isTextEditable)
                && b.bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(point)
        }
        if let exact = padded.first(where: { $0.element.bounds.contains(point) }) {
            return exact.element
        }
        return padded.min(by: { a, b in
            a.element.bounds.width * a.element.bounds.height
                < b.element.bounds.width * b.element.bounds.height
        })?.element
    }

    func rightEdge(of block: Block) -> CGFloat {
        var edge = cropBox.maxX - 8
        if let column = block.columnID, columns.indices.contains(column) {
            edge = min(edge, columns[column].bounds.maxX - 3)
        }
        // A margin note or another text box can share a column even on single-column pages.
        for other in blocks where other.id != block.id && other.bounds.minX >= block.bounds.maxX
            && other.bounds.maxY > block.bounds.minY && other.bounds.minY < block.bounds.maxY
        {
            edge = min(edge, other.bounds.minX - 2)
        }
        return max(block.bounds.maxX, edge)
    }

    func followingBlocks(after target: Block, right: CGFloat)
        -> (movable: [Block], barrier: (kind: BlockKind, topY: CGFloat)?)
    {
        let below = blocks.filter {
            $0.id != target.id && $0.kind != .lineNumber && $0.bounds.maxY <= target.bounds.minY + 1.5
        }.sorted { $0.bounds.maxY > $1.bounds.maxY }

        var movable = [Block]()
        var left = target.bounds.minX
        var right = max(right, target.bounds.maxX)
        for b in below {
            // A short line can move a wider paragraph. Keep its entire path clear.
            let obstacle = !b.isTextEditable || b.kind == .caption || b.kind == .headerFooter
            guard (b.bounds.minX < right && b.bounds.maxX > left)
                || (obstacle && b.columnID == target.columnID) else { continue }
            guard b.columnID == target.columnID, b.kind == .paragraph || b.kind == .heading,
                b.bounds.maxY <= (movable.last ?? target).bounds.minY + 1.5
            else { return (movable, (b.kind, b.bounds.maxY)) }
            movable.append(b)
            left = min(left, b.bounds.minX)
            right = max(right, b.bounds.maxX)
        }
        return (movable, nil)
    }

    // MARK: - Whole-Page Analysis

    private static let captionPrefixRegex = try! NSRegularExpression(
        pattern: #"^(?:图|表|Figure|Fig\.?|Table|Algorithm|Listing)\s*[0-9A-Za-z.\-]+\s*[:：.]?$"#,
        options: [.caseInsensitive]
    )
    private static let lineNumberRegex = try! NSRegularExpression(pattern: #"^\d{1,5}$"#)
    private static let eqNumberRegex = try! NSRegularExpression(pattern: #"^\(\s*\d+(?:\.\d+)*\s*\)$"#)
    private static let listStartRegex = try! NSRegularExpression(
        pattern: #"^(?:[•·▪◦\-–—]|\d+[.)、]|\(\d+\)|\[\d+\])\s*"#
    )

    static func analyze(
        engine: PDFObjects, objects: [PDFObjects.Item], page: PDFPage, revisionID: UUID,
        overrides: ManualOverrides? = nil
    ) -> PageLayout {
        let crop = page.bounds(for: .cropBox)
        let pageIndex = engine.index
        guard page.rotation % 360 == 0, !objects.isEmpty else {
            return PageLayout(
                pageIndex: pageIndex, revisionID: revisionID, cropBox: crop,
                columns: [], blocks: [], runToBlock: [:], objectToBlock: [:])
        }

        let tags = engine.structTags()
        let textItems = objects.filter { $0.kind == 1 }
        let rawTexts = engine.textPieces(textItems[...])
        var textByID = [Int32: String]()
        var formatByID = [Int32: PDFObjects.TextFormat]()
        var inkByID = [Int32: NSColor]()
        textByID.reserveCapacity(textItems.count)
        formatByID.reserveCapacity(textItems.count)
        inkByID.reserveCapacity(textItems.count)

        for (item, raw) in zip(textItems, rawTexts) {
            textByID[item.id] = raw
            if let fmt = engine.format(item) { formatByID[item.id] = fmt }
            inkByID[item.id] = engine.ink(item) ?? paperInk
        }

        let links = page.annotations.enumerated().filter { $0.element.type == "Link" }
        let pageArea = max(1, crop.width * crop.height)

        // 1. Classify thin horizontal/vertical rules vs figures.
        var hRules = [PDFObjects.Item]()
        var virtualHRules = [CGRect]()
        var figureCandidates = [PDFObjects.Item]()
        for item in objects where [2, 3, 5].contains(item.kind) {
            let r = item.rect
            if r.width * r.height >= pageArea * 0.80 { continue }
            if item.kind == 2 && r.height <= 2.6 && r.width >= 24 {
                hRules.append(item)
            } else if item.kind == 2 && r.width <= 2.6 && r.height >= 24 {
                figureCandidates.append(item)
            } else if item.kind == 2, let vec = engine.vector(item), vec.fill == nil {
                var extracted = [CGRect]()
                var curPt: CGPoint?
                var onlyHoriz = true
                vec.path.applyWithBlock { elemPtr in
                    let elem = elemPtr.pointee
                    switch elem.type {
                    case .moveToPoint:
                        curPt = elem.points[0]
                    case .addLineToPoint:
                        let next = elem.points[0]
                        if let start = curPt {
                            if abs(next.y - start.y) <= 1.2 && abs(next.x - start.x) >= 24 {
                                extracted.append(
                                    CGRect(
                                        x: min(start.x, next.x), y: min(start.y, next.y) - 0.5,
                                        width: abs(next.x - start.x), height: max(1, abs(next.y - start.y) + 1)))
                            } else {
                                onlyHoriz = false
                            }
                        }
                        curPt = next
                    case .closeSubpath:
                        break
                    default:
                        onlyHoriz = false
                    }
                }
                if onlyHoriz && extracted.count >= 2 {
                    virtualHRules.append(contentsOf: extracted)
                    hRules.append(item)
                } else {
                    figureCandidates.append(item)
                }
            } else {
                figureCandidates.append(item)
            }
        }

        // Cluster figure components by proximity.
        let figGap = max(3, min(7, crop.width / 90))
        var figureClusters = [(box: CGRect, items: [PDFObjects.Item])]()
        var remainingFigs = figureCandidates
        while let seed = remainingFigs.first {
            remainingFigs.removeFirst()
            var box = seed.rect
            var group = [seed]
            var grew = true
            while grew {
                grew = false
                remainingFigs.removeAll { item in
                    guard box.insetBy(dx: -figGap, dy: -figGap).intersects(item.rect) else { return false }
                    box = box.union(item.rect)
                    group.append(item)
                    grew = true
                    return true
                }
            }
            // Absorb horizontal axes rules sitting tightly inside a multi-part figure.
            if group.count >= 2 {
                hRules.removeAll { rule in
                    guard box.insetBy(dx: -figGap, dy: -figGap).intersects(rule.rect),
                        rule.rect.width < crop.width * 0.78
                    else { return false }
                    box = box.union(rule.rect)
                    group.append(rule)
                    return true
                }
            }
            // Keep isolated small rectangles/bars only if non-trivial graphic or image.
            if group.count > 1 || seed.kind == 3 || seed.kind == 5
                || (seed.rect.width >= 10 && seed.rect.height >= 10)
            {
                figureClusters.append((box, group))
            }
        }

        // Estimate dominant body font size.
        var sizeHist = [Int: Int]()
        for item in textItems {
            let trimmed = (textByID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let f = formatByID[item.id], f.horizontal else { continue }
            let bucket = Int((f.size * 2).rounded())
            sizeHist[bucket, default: 0] += trimmed.count
        }
        let bodySize = CGFloat(sizeHist.max(by: { $0.value < $1.value })?.key ?? 22) / 2.0

        // 2. Filter text inside figures -> absorbed into figure blocks.
        var consumedTextIDs = Set<Int32>()
        var figureBlocks = [(box: CGRect, items: [PDFObjects.Item])]()
        for (box, items) in figureClusters {
            var members = items
            if items.count > 1 || items.first?.kind == 3 || items.first?.kind == 5 {
                for t in textItems where !consumedTextIDs.contains(t.id) {
                    if box.insetBy(dx: -1.5, dy: -1.5).contains(t.rect) {
                        consumedTextIDs.insert(t.id)
                        members.append(t)
                    }
                }
            }
            figureBlocks.append((box, members))
        }

        // 3. Detect academic tables from parallel horizontal rules (single or compound paths).
        var tableRegions = [(box: CGRect, items: [PDFObjects.Item])]()
        var allHRuleBoxes: [(rect: CGRect, item: PDFObjects.Item?)] = hRules.compactMap { item in
            item.rect.height <= 2.6 ? (item.rect, item) : nil
        }
        allHRuleBoxes += virtualHRules.map { ($0, nil) }
        allHRuleBoxes.sort { $0.rect.midY > $1.rect.midY }
        var usedRuleIdx = Set<Int>()
        var usedRules = Set<Int32>()
        for i in allHRuleBoxes.indices {
            guard !usedRuleIdx.contains(i) else { continue }
            let top = allHRuleBoxes[i].rect
            guard top.midY < crop.maxY - crop.height * 0.08 else { continue }
            let matched = allHRuleBoxes.indices.filter { j in
                guard j >= i, !usedRuleIdx.contains(j) else { return false }
                let other = allHRuleBoxes[j].rect
                return abs(other.minX - top.minX) < 14
                    && abs(other.maxX - top.maxX) < 14
                    && top.midY - other.midY <= crop.height * 0.65
            }
            guard matched.count >= 2 else { continue }
            let bottom = allHRuleBoxes[matched.last!].rect
            let height = top.midY - bottom.midY
            guard height >= max(24, bodySize * 2.0) else { continue }
            let region = CGRect(
                x: min(top.minX, bottom.minX) - 2,
                y: bottom.minY - 2,
                width: max(top.maxX, bottom.maxX) - min(top.minX, bottom.minX) + 4,
                height: top.maxY - bottom.minY + 4)
            let enclosedTexts = textItems.filter {
                !consumedTextIDs.contains($0.id)
                    && region.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY))
            }
            let hasMultiCol = hasTabularLayout(enclosedTexts, bodySize: bodySize)
            if hasMultiCol || (matched.count >= 3 && enclosedTexts.count >= 6 && height < crop.height * 0.5) {
                var members = [PDFObjects.Item]()
                var seenMemberID = Set<Int32>()
                for idx in matched {
                    usedRuleIdx.insert(idx)
                    if let it = allHRuleBoxes[idx].item, seenMemberID.insert(it.id).inserted {
                        usedRules.insert(it.id)
                        members.append(it)
                    }
                }
                for item in hRules where item.rect.height > 2.6 && region.insetBy(dx: -4, dy: -4).contains(item.rect) {
                    if seenMemberID.insert(item.id).inserted {
                        usedRules.insert(item.id)
                        members.append(item)
                    }
                }
                for t in enclosedTexts {
                    consumedTextIDs.insert(t.id)
                    members.append(t)
                }
                tableRegions.append((region, members))
            }
        }

        // 4. Identify remaining horizontal text runs (non-whitespace).
        var bodyCandidates = [PDFObjects.Item]()
        var whitespacePool = [PDFObjects.Item]()
        for item in textItems where !consumedTextIDs.contains(item.id) {
            let trimmed = (textByID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                whitespacePool.append(item)
                continue
            }
            guard let f = formatByID[item.id], f.horizontal else { continue }
            bodyCandidates.append(item)
        }

        // 5. Identify headers & footers (strictly outer bands separated by a rule or large gap).
        var headerFooterItems = [PDFObjects.Item]()
        let headerBandY = crop.maxY - crop.height * 0.11
        let footerBandY = crop.minY + crop.height * 0.09
        let bodyCore = bodyCandidates.filter {
            $0.rect.midY <= headerBandY && $0.rect.midY >= footerBandY
        }
        let bodyTop = bodyCore.map(\.rect.maxY).max() ?? headerBandY
        let bodyBottom = bodyCore.map(\.rect.minY).min() ?? footerBandY
        let headerRules = hRules.filter { !usedRules.contains($0.id) && $0.rect.midY >= crop.maxY - crop.height * 0.15 }
        let footerRules = hRules.filter { !usedRules.contains($0.id) && $0.rect.midY <= crop.minY + crop.height * 0.12 }

        bodyCandidates.removeAll { item in
            let isHeader =
                item.rect.minY > headerBandY
                && (headerRules.contains { $0.rect.midY < item.rect.minY + 2 }
                    || item.rect.minY - bodyTop > bodySize * 1.6
                    || (item.rect.minY > crop.maxY - crop.height * 0.09 && bodyCore.count >= 4))
            let isFooter =
                item.rect.maxY < footerBandY
                && (footerRules.contains { $0.rect.midY > item.rect.maxY - 2 }
                    || bodyBottom - item.rect.maxY > bodySize * 1.6
                    || (item.rect.maxY < crop.minY + crop.height * 0.075 && bodyCore.count >= 4))
            if isHeader || isFooter {
                headerFooterItems.append(item)
                return true
            }
            return false
        }

        // 6. Identify margin line numbers (e.g. academic manuscript line numbers 426..431).
        var lineNumberItems = [PDFObjects.Item]()
        let proseLengths = bodyCandidates.compactMap { item -> CGRect? in
            let t = (textByID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if t.count >= 4 || !matches(lineNumberRegex, t) { return item.rect }
            return nil
        }
        if proseLengths.count >= 2 {
            let mainLeft = proseLengths.map(\.minX).sorted()[max(0, proseLengths.count / 10)]
            let mainRight = proseLengths.map(\.maxX).sorted()[min(proseLengths.count - 1, proseLengths.count * 9 / 10)]
            let numCandidates = bodyCandidates.filter { item in
                let t = (textByID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let fSize = formatByID[item.id]?.size ?? bodySize
                let inLeftMargin = item.rect.maxX < mainLeft - max(4, bodySize * 0.45)
                let inRightMargin = item.rect.minX > mainRight + max(4, bodySize * 0.45)
                return (inLeftMargin || inRightMargin) && fSize <= bodySize * 1.05 && matches(lineNumberRegex, t)
            }
            if numCandidates.count >= 2 {
                let numIDs = Set(numCandidates.map(\.id))
                lineNumberItems = numCandidates
                bodyCandidates.removeAll { numIDs.contains($0.id) }
            }
        }

        // 7. Column segmentation via horizontal projection gutters.
        let columnBounds = detectColumns(bodyCandidates, crop: crop, bodySize: bodySize)

        // Keep a full-width row together even if the font changes mid-line.
        var byColumn = [Int?: [PDFObjects.Item]]()
        if columnBounds.count == 1 {
            byColumn[0] = bodyCandidates
        } else {
            func row(_ item: PDFObjects.Item) -> CGFloat {
                ((formatByID[item.id]?.matrix.ty ?? item.rect.midY) / max(1, bodySize * 0.4)).rounded()
            }
            let spanning = Set(bodyCandidates.filter { item in
                columnBounds.dropLast().contains { col in
                    item.rect.minX < col.maxX - 2 && item.rect.maxX > col.maxX + 2
                }
            }.map(row))
            for item in bodyCandidates {
                let column = spanning.contains(row(item)) ? nil : nearestColumn(item.rect, in: columnBounds)
                byColumn[column, default: []].append(item)
            }
        }

        // 8. Build blocks per bucket (columns + full-width band).
        var blocks = [Block]()
        var colBlockIDs = [Int: [Int]]()

        func appendBlock(
            kind: BlockKind, columnID: Int?, bounds: CGRect, editable: Bool, lines: [VisualLine] = [],
            objectItems: [PDFObjects.Item] = [], captionPrefixIDs: Set<Int32> = [], structTag: String? = nil
        ) {
            let id = blocks.count
            let allItems =
                lines.isEmpty ? objectItems : lines.flatMap(\.allTextItems)
            var collectedRunIDs = Set<Int32>()
            if lines.isEmpty {
                for obj in objectItems where obj.kind == 1 { collectedRunIDs.insert(obj.id) }
            } else {
                for line in lines {
                    for rp in line.runs { collectedRunIDs.insert(rp.item.id) }
                    for atom in line.inlineAtoms {
                        for r in atom.runs { collectedRunIDs.insert(r.id) }
                    }
                    for ws in line.whitespaceRuns { collectedRunIDs.insert(ws.id) }
                }
            }
            let runIDs = collectedRunIDs
            let objIDs = Set(objectItems.map(\.id)).union(runIDs)
            blocks.append(
                Block(
                    id: id, kind: kind, columnID: columnID, bounds: bounds, editable: editable,
                    lines: lines, runIDs: runIDs, objectIDs: objIDs,
                    captionPrefixIDs: captionPrefixIDs, structTag: structTag, allItems: allItems))
            if let columnID { colBlockIDs[columnID, default: []].append(id) }
        }

        for (box, items) in figureBlocks {
            appendBlock(kind: .figure, columnID: nearestColumn(box, in: columnBounds), bounds: box, editable: false, objectItems: items)
        }
        for (box, items) in tableRegions {
            appendBlock(kind: .table, columnID: nearestColumn(box, in: columnBounds), bounds: box, editable: false, objectItems: items)
        }
        for item in lineNumberItems {
            appendBlock(kind: .lineNumber, columnID: nil, bounds: item.rect, editable: false, objectItems: [item])
        }

        // Obstacles that interrupt vertical paragraph continuity.
        let obstacleBoxes =
            figureBlocks.map(\.box) + tableRegions.map(\.box)
            + hRules.filter { !usedRules.contains($0.id) }.map(\.rect)

        // Build header/footer lines as standalone editable blocks.
        let hfLines = assembleVisualLines(
            headerFooterItems, whitespace: &whitespacePool, textByID: textByID, formatByID: formatByID,
            inkByID: inkByID, links: links, tags: tags, bodySize: bodySize, crop: crop,
            nearFigureBoxes: [])
        for line in hfLines {
            appendBlock(
                kind: .headerFooter, columnID: nil, bounds: line.bounds, editable: true, lines: [line],
                structTag: line.structType)
        }

        let nearBoxes = figureBlocks.map(\.box) + tableRegions.map(\.box)

        // Process each column (and full-width band).
        let sortedBuckets: [Int?] = columnBounds.indices.map { Optional($0) } + [nil]
        for colID in sortedBuckets {
            guard let colItems = byColumn[colID], !colItems.isEmpty else { continue }
            var visualLines = assembleVisualLines(
                colItems, whitespace: &whitespacePool, textByID: textByID, formatByID: formatByID,
                inkByID: inkByID, links: links, tags: tags, bodySize: bodySize, crop: crop,
                nearFigureBoxes: nearBoxes)
            visualLines.sort { a, b in
                if abs(a.baseline - b.baseline) > 1.5 { return a.baseline > b.baseline }
                return a.startX < b.startX
            }

            // Detect display formulas (single-line or stacked fraction/matrix clusters).
            let formulaMask = detectDisplayFormulas(visualLines, bodySize: bodySize)

            // Compute true text column edges (excluding page margins and gutter slack).
            let colLeft = visualLines.map(\.startX).min() ?? crop.minX
            let colRight = visualLines.map(\.maxX).max() ?? crop.maxX

            var idx = 0
            while idx < visualLines.count {
                if formulaMask[idx] {
                    var cluster = [visualLines[idx]]
                    var box = visualLines[idx].bounds
                    var j = idx + 1
                    while j < visualLines.count && formulaMask[j]
                        && visualLines[j - 1].baseline - visualLines[j].baseline
                            < max(visualLines[j - 1].dominantSize, visualLines[j].dominantSize) * 2.2
                    {
                        cluster.append(visualLines[j])
                        box = box.union(visualLines[j].bounds)
                        j += 1
                    }
                    let allRuns = cluster.flatMap(\.allTextItems)
                    appendBlock(
                        kind: .formula, columnID: colID, bounds: box, editable: false,
                        lines: cluster, objectItems: allRuns, structTag: cluster.first?.structType)
                    idx = j
                    continue
                }

                // Isolate protected caption prefixes before creating caption block.
                let firstLine = visualLines[idx]
                if !firstLine.captionPrefix.isEmpty {
                    let prefixBox = firstLine.captionPrefix.dropFirst().reduce(firstLine.captionPrefix[0].rect) {
                        $0.union($1.rect)
                    }
                    let prefixIDs = Set(firstLine.captionPrefix.map(\.id))
                    let captionBounds = firstLine.bounds
                    appendBlock(
                        kind: .caption, columnID: colID, bounds: captionBounds, editable: true,
                        lines: [firstLine], captionPrefixIDs: prefixIDs, structTag: firstLine.structType)
                    _ = prefixBox
                    idx += 1
                    continue
                }

                var paraLines = [firstLine]
                var establishedPitch: CGFloat?
                var paraMaxRight = firstLine.maxX
                var j = idx + 1
                while j < visualLines.count {
                    if formulaMask[j] { break }
                    let prev = paraLines.last!
                    let next = visualLines[j]
                    if !next.captionPrefix.isEmpty { break }
                    let gapBetween = obstacleBoxes.contains { obs in
                        obs.maxX > min(prev.startX, next.startX)
                            && obs.minX < max(prev.maxX, next.maxX)
                            && obs.maxY <= prev.bounds.maxY + 1
                            && obs.minY >= next.bounds.minY - 1
                            && obs.midY < prev.baseline && obs.midY > next.baseline
                    }
                    if gapBetween { break }

                    // Respect Tagged PDF distinct structure element boundaries when present.
                    if let pg = prev.structGroupID, let ng = next.structGroupID, pg != ng {
                        break
                    }

                    if let separate = overrides?[Boundary(prev, next)] {
                        if separate || prev.baseline <= next.baseline { break }
                        paraLines.append(next)
                        paraMaxRight = max(paraMaxRight, next.maxX)
                        j += 1
                        continue
                    }

                    let refSize = max(prev.dominantSize, next.dominantSize)
                    let dy = prev.baseline - next.baseline
                    if dy <= refSize * 0.72 || dy > refSize * 2.45 { break }
                    if let pitch = establishedPitch, abs(dy - pitch) > max(2.8, refSize * 0.36) {
                        break
                    }

                    // Split on font size jump > 22%.
                    if abs(prev.dominantSize - next.dominantSize) / max(1, refSize) > 0.22 {
                        break
                    }

                    // Split headings from regular body text.
                    let prevAllBold = prev.runs.allSatisfy(\.format.isBold) && !prev.runs.isEmpty
                    let nextAllBold = next.runs.allSatisfy(\.format.isBold) && !next.runs.isEmpty
                    if prevAllBold != nextAllBold && prev.maxX < colRight - refSize * 2.6 {
                        break
                    }

                    // Split on new paragraph indent or list item marker.
                    let nextText = lineText(next)
                    if matches(listStartRegex, nextText) && !prev.runs.isEmpty {
                        break
                    }
                    let indentDelta = next.startX - prev.startX
                    let prevLineIsFirst = paraLines.count == 1
                    // First line of paragraph may be indented (prev.startX > next.startX).
                    // A NEW paragraph starts when next is newly indented rightward.
                    if indentDelta > refSize * 1.05 { break }
                    if !prevLineIsFirst && abs(next.startX - prev.startX) > refSize * 0.85 { break }
                    if prevLineIsFirst && prev.startX - next.startX > refSize * 3.2 { break }

                    // Split if previous line stopped noticeably short of column right edge.
                    let refRight = max(paraMaxRight, next.maxX)
                    if prev.maxX < max(next.maxX - refSize * 2.8, refRight - refSize * 3.2) {
                        break
                    }
                    if next.startX - colLeft > refSize * 2.5 && prev.maxX < colRight - refSize * 2.0 {
                        break
                    }

                    if establishedPitch == nil { establishedPitch = dy }
                    paraMaxRight = max(paraMaxRight, next.maxX)
                    paraLines.append(next)
                    j += 1
                }

                let pBounds = paraLines.dropFirst().reduce(paraLines[0].bounds) { $0.union($1.bounds) }
                let tag = paraLines.first?.structType
                let kind: BlockKind
                if let tag, tag.hasPrefix("H") {
                    kind = .heading
                } else if tag == "CAPTION" {
                    kind = .caption
                } else if paraLines.count == 1
                    && (paraLines[0].dominantSize >= bodySize * 1.18
                        || (paraLines[0].runs.allSatisfy(\.format.isBold)
                            && !paraLines[0].runs.isEmpty
                            && paraLines[0].maxX < colRight - bodySize * 2.4))
                {
                    kind = .heading
                } else {
                    kind = .paragraph
                }
                appendBlock(
                    kind: kind, columnID: colID, bounds: pBounds, editable: true,
                    lines: paraLines, structTag: tag)
                idx = j
            }
        }

        // Sort columns left-to-right and their block IDs top-to-bottom.
        let sortedCols = columnBounds.enumerated().map { (i, rect) in
            let ids = (colBlockIDs[i] ?? []).filter { blocks.indices.contains($0) }.sorted {
                blocks[$0].bounds.maxY > blocks[$1].bounds.maxY
            }
            return Column(id: i, bounds: rect, blockIDs: ids)
        }

        var runMap = [Int32: Int]()
        var objMap = [Int32: Int]()
        for block in blocks {
            for rid in block.runIDs { runMap[rid] = block.id }
            for oid in block.objectIDs { objMap[oid] = block.id }
        }

        return PageLayout(
            pageIndex: pageIndex, revisionID: revisionID, cropBox: crop,
            columns: sortedCols, blocks: blocks, runToBlock: runMap, objectToBlock: objMap)
    }

    // MARK: - Helpers

    private static func matches(_ regex: NSRegularExpression, _ text: String) -> Bool {
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private static func nearestColumn(_ rect: CGRect, in columns: [CGRect]) -> Int? {
        let hits = columns.indices.filter {
            rect.maxX > columns[$0].minX + 2 && rect.minX < columns[$0].maxX - 2
        }
        return hits.count == 1 ? hits[0] : nil
    }

    private static func hasTabularLayout(_ items: [PDFObjects.Item], bodySize: CGFloat) -> Bool {
        guard items.count >= 4 else { return false }
        let sorted = items.sorted { $0.rect.midY > $1.rect.midY }
        var rows = [[PDFObjects.Item]]()
        for item in sorted {
            if var last = rows.last, abs(last[0].rect.midY - item.rect.midY) < bodySize * 0.5 {
                last.append(item)
                rows[rows.count - 1] = last
            } else {
                rows.append([item])
            }
        }
        var gappedRows = 0
        for row in rows {
            let xs = row.sorted { $0.rect.minX < $1.rect.minX }
            var gaps = 0
            for (a, b) in zip(xs, xs.dropFirst()) {
                if b.rect.minX - a.rect.maxX > bodySize * 1.4 { gaps += 1 }
            }
            if gaps >= 1 { gappedRows += 1 }
        }
        return gappedRows >= 2
    }

    private static func detectColumns(_ items: [PDFObjects.Item], crop: CGRect, bodySize: CGFloat) -> [CGRect] {
        guard items.count >= 4, crop.width > 120 else { return [crop] }
        let step: CGFloat = 2
        let bins = max(1, Int(ceil(crop.width / step)))
        var occ = [Int](repeating: 0, count: bins)
        for item in items {
            let lo = max(0, Int(floor((item.rect.minX - crop.minX) / step)))
            let hi = min(bins - 1, Int(floor((item.rect.maxX - crop.minX) / step)))
            if hi >= lo && (hi - lo) < Int(Double(bins) * 0.72) {
                for b in lo...hi { occ[b] += 1 }
            }
        }
        let minGutterBins = max(5, Int(ceil(max(10, bodySize * 1.05) / step)))
        let innerLo = Int(Double(bins) * 0.22)
        let innerHi = Int(Double(bins) * 0.78)
        var splits = [CGFloat]()
        var b = innerLo
        while b < innerHi {
            if occ[b] == 0 {
                var end = b
                while end < innerHi && occ[end] == 0 { end += 1 }
                if end - b >= minGutterBins {
                    // Verify significant text exists on both sides of the gutter.
                    let leftCount = occ[0..<b].reduce(0, +)
                    let rightCount = occ[end..<bins].reduce(0, +)
                    if leftCount >= 8 && rightCount >= 8 {
                        let mid = crop.minX + CGFloat(b + end) * 0.5 * step
                        splits.append(mid)
                    }
                }
                b = end
            } else {
                b += 1
            }
        }
        // A full-width title or abstract fills an otherwise clear central gutter.
        // Require repeated, substantial text on BOTH sides of the same vertical strip.
        if splits.isEmpty, items.count >= 8 {
            let bands = Dictionary(grouping: items) { floor(($0.rect.midY - crop.minY) / max(8, bodySize * 2)) }
            var left = crop.minX, right = crop.maxX, support = 0
            for band in bands.values {
                let lhs = band.filter { $0.rect.minX < crop.midX }.map(\.rect).reduce(CGRect.null) { $0.union($1) }
                let rhs = band.filter { $0.rect.maxX > crop.midX }.map(\.rect).reduce(CGRect.null) { $0.union($1) }
                guard lhs.width > crop.width * 0.18, rhs.width > crop.width * 0.18,
                    rhs.minX - lhs.maxX >= CGFloat(minGutterBins) * step,
                    rhs.minX - lhs.maxX < crop.width * 0.14 else { continue }
                left = max(left, lhs.maxX)
                right = min(right, rhs.minX)
                support += 1
            }
            if support >= 4 && right - left >= CGFloat(minGutterBins) * step {
                splits.append((left + right) * 0.5)
            }
        }
        guard !splits.isEmpty else { return [crop] }
        var cols = [CGRect]()
        var x = crop.minX
        for s in splits {
            cols.append(CGRect(x: x, y: crop.minY, width: s - x, height: crop.height))
            x = s
        }
        cols.append(CGRect(x: x, y: crop.minY, width: crop.maxX - x, height: crop.height))
        return cols
    }

    private static func lineText(_ line: VisualLine) -> String {
        line.tokens.map { token in
            switch token {
            case .run(let p): return p.text
            case .atom(let a): return a.rawText
            }
        }.joined(separator: "")
    }

    private static func assembleVisualLines(
        _ items: [PDFObjects.Item], whitespace: inout [PDFObjects.Item],
        textByID: [Int32: String], formatByID: [Int32: PDFObjects.TextFormat],
        inkByID: [Int32: NSColor], links: [(offset: Int, element: PDFAnnotation)],
        tags: [Int32: (groupID: Int, type: String)], bodySize: CGFloat, crop: CGRect,
        nearFigureBoxes: [CGRect]
    ) -> [VisualLine] {
        guard !items.isEmpty else { return [] }
        let sorted = items.compactMap { item -> (PDFObjects.Item, PDFObjects.TextFormat, String)? in
            guard let f = formatByID[item.id] else { return nil }
            let raw = (textByID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            return (item, f, raw)
        }.sorted { a, b in
            if abs(a.1.matrix.ty - b.1.matrix.ty) > 0.3 { return a.1.matrix.ty > b.1.matrix.ty }
            return a.0.rect.minX < b.0.rect.minX
        }
        guard !sorted.isEmpty else { return [] }

        // Step A: Group horizontally compatible runs into raw rows.
        typealias RawRow = (
            entries: [(item: PDFObjects.Item, fmt: PDFObjects.TextFormat, text: String)],
            box: CGRect, baseline: CGFloat, maxSize: CGFloat
        )
        var rows = [RawRow]()
        for (item, fmt, text) in sorted {
            let y = fmt.matrix.ty
            let rSize = fmt.size
            // Try matching any recent row with compatible baseline and horizontal adjacency.
            var matchedIndex: Int?
            for ri in rows.indices.reversed() {
                let row = rows[ri]
                if row.baseline - y > max(row.maxSize, rSize) * 1.4 { break }
                let tol = max(row.maxSize, rSize) * 0.42
                let sameBase = abs(row.baseline - y) <= tol
                let overlapY =
                    min(row.box.maxY, item.rect.maxY) - max(row.box.minY, item.rect.minY)
                    >= min(row.box.height, item.rect.height) * 0.55
                guard sameBase || overlapY else { continue }
                let maxGap = max(row.maxSize, rSize) * 2.8
                let horizOK =
                    (item.rect.minX >= row.box.maxX - max(row.maxSize, rSize) * 0.75
                        && item.rect.minX - row.box.maxX <= maxGap)
                    || (row.box.minX >= item.rect.maxX - max(row.maxSize, rSize) * 0.75
                        && row.box.minX - item.rect.maxX <= maxGap)
                    || item.rect.intersects(row.box.insetBy(dx: -max(row.maxSize, rSize) * 0.5, dy: 0))
                if horizOK {
                    matchedIndex = ri
                    break
                }
            }
            if let ri = matchedIndex {
                var row = rows[ri]
                row.entries.append((item, fmt, text))
                row.box = row.box.union(item.rect)
                if rSize > row.maxSize {
                    row.maxSize = rSize
                    row.baseline = y
                }
                rows[ri] = row
            } else {
                rows.append(([(item, fmt, text)], item.rect, y, rSize))
            }
        }

        // Step B: Attach small superscripts/subscripts into their host rows.
        var absorbed = Set<Int>()
        for j in rows.indices {
            let sub = rows[j]
            guard sub.maxSize < bodySize * 0.80 else { continue }
            if let host = rows.indices.first(where: { k in
                k != j && !absorbed.contains(k) && rows[k].maxSize >= max(sub.maxSize * 1.15, bodySize * 0.82)
                    && sub.box.minX >= rows[k].box.minX - rows[k].maxSize * 0.45
                    && sub.box.maxX <= rows[k].box.maxX + rows[k].maxSize * 1.25
                    && sub.baseline >= rows[k].baseline - rows[k].maxSize * 0.50
                    && sub.baseline <= rows[k].baseline + rows[k].maxSize * 0.72
            }) {
                rows[host].entries.append(contentsOf: sub.entries)
                rows[host].box = rows[host].box.union(sub.box)
                absorbed.insert(j)
            }
        }

        // Step C: Build VisualLine with unified mixed-language pieces, caption prefix protection,
        // and protected inline math atom clustering.
        var lines = [VisualLine]()
        var atomCounter = 1

        for (ri, row) in rows.enumerated() where !absorbed.contains(ri) {
            let entries = row.entries.sorted { a, b in
                if abs(a.item.rect.minX - b.item.rect.minX) > 0.25 {
                    return a.item.rect.minX < b.item.rect.minX
                }
                return a.fmt.matrix.ty > b.fmt.matrix.ty
            }
            guard !entries.isEmpty else { continue }

            // Compute dominant size/format weighted by character count.
            var domSizeWeight = [Int: CGFloat]()
            var dominant = entries.max(by: { $0.item.rect.width < $1.item.rect.width })!
            for e in entries {
                let b = Int((e.fmt.size * 2).rounded())
                domSizeWeight[b, default: 0] += CGFloat(e.text.count)
            }
            let domSize = CGFloat(domSizeWeight.max(by: { $0.value < $1.value })?.key ?? Int((dominant.fmt.size * 2).rounded())) / 2.0
            if let bestDom = entries.filter({ abs($0.fmt.size - domSize) <= 0.6 && !$0.fmt.isMathFont })
                .max(by: { $0.text.count < $1.text.count })
            {
                dominant = bestDom
            }
            // Dominant baseline comes from full-size entries (mode/median weighted by width).
            let fullEntries = entries.filter { $0.fmt.size >= domSize * 0.80 }
            let domBaseline: CGFloat
            if let longest = fullEntries.max(by: { $0.item.rect.width < $1.item.rect.width }) {
                domBaseline = longest.fmt.matrix.ty
            } else {
                domBaseline = dominant.fmt.matrix.ty
            }
            let domInk = inkByID[dominant.item.id] ?? paperInk

            // Check caption prefix protection (e.g. bold "图 2:" followed by regular caption body).
            var prefixItems = [PDFObjects.Item]()
            var bodyStartIndex = 0
            if entries.count >= 2 {
                let isNearFigOrCentered =
                    nearFigureBoxes.contains { $0.insetBy(dx: -24, dy: -64).intersects(row.box) }
                    || abs(row.box.midX - crop.midX) < max(12, domSize * 1.4)
                var prefixText = ""
                for k in 0..<min(3, entries.count - 1) {
                    prefixText += (prefixText.isEmpty ? "" : " ") + entries[k].text
                    let compact = entries[0...k].map(\.text).joined()
                    let isLabel = matches(captionPrefixRegex, compact) || matches(captionPrefixRegex, prefixText)
                    if isLabel {
                        let nextEntry = entries[k + 1]
                        let distinctStyle =
                            entries[0...k].contains {
                                $0.fmt.baseName != nextEntry.fmt.baseName
                                    || $0.fmt.isBold != nextEntry.fmt.isBold
                            }
                        if distinctStyle && (isNearFigOrCentered || compact.contains(":") || compact.contains("：")) {
                            prefixItems = entries[0...k].map(\.item)
                            bodyStartIndex = k + 1
                            break
                        }
                    }
                }
            }
            let activeEntries = Array(entries[bodyStartIndex...])
            guard !activeEntries.isEmpty else { continue }

            // Collect whitespace objects that lie within this line's bounds.
            var lineWS = [PDFObjects.Item]()
            let lineSpan = activeEntries.dropFirst().reduce(activeEntries[0].item.rect) { $0.union($1.item.rect) }
            whitespace.removeAll { ws in
                if lineSpan.insetBy(dx: -1.5, dy: -1.5).contains(CGPoint(x: ws.rect.midX, y: ws.rect.midY)) {
                    lineWS.append(ws)
                    return true
                }
                return false
            }

            // Classify each entry into RunPiece & detect inline math clusters.
            var rawPieces = [RunPiece]()
            for e in activeEntries {
                let isSmall = e.fmt.size < domSize * 0.78
                let rawOffset = e.fmt.matrix.ty - domBaseline
                let baselineOffset = (isSmall || abs(rawOffset) > domSize * 0.14) && abs(rawOffset) > 0.6 ? rawOffset : 0
                let ink = inkByID[e.item.id] ?? domInk
                let linkIdx = links.first {
                    $0.element.bounds.insetBy(dx: -1, dy: -2).contains(CGPoint(x: e.item.rect.midX, y: e.item.rect.midY))
                }?.offset
                let hasMathUnicode = e.text.unicodeScalars.contains { FontScripts.isMathOnlyScalar($0) }
                let hasCJK = FontScripts.containsCJK(e.text)
                let kind: RunKind
                if linkIdx != nil {
                    kind = .link
                } else if e.fmt.isMathFont || hasMathUnicode
                    || (isSmall && abs(baselineOffset) > domSize * 0.12 && !isDegreeLike(e.text))
                {
                    kind = .inlineMath
                } else if e.fmt.isBold != dominant.fmt.isBold || e.fmt.isItalic != dominant.fmt.isItalic
                    || abs(e.fmt.size - domSize) > 0.45 || ink != domInk
                {
                    kind = .styled
                } else if hasCJK {
                    kind = .cjk
                } else {
                    kind = .latinNumber
                }
                rawPieces.append(
                    RunPiece(
                        item: e.item, text: e.text, format: e.fmt, ink: ink, kind: kind,
                        baselineOffset: baselineOffset, isSmall: isSmall, linkIndex: linkIdx))
            }

            // Determine if a piece should be promoted into an inline math atom:
            // protect complex math fonts, Greek/math symbols, and base+sub/superscript clusters;
            // keep regular numbers, units, degrees ("17°", "39.5°", "1/16") and Latin words editable.
            var isAtomFlags = [Bool](repeating: false, count: rawPieces.count)
            for idx in rawPieces.indices {
                let p = rawPieces[idx]
                if p.kind == .link { continue }
                if p.format.isMathFont || p.text.unicodeScalars.contains(where: { FontScripts.isMathOnlyScalar($0) }) {
                    // Single plain digit/punctuation accidentally in math font stays editable only if isolated.
                    let plainDigitsOnly = p.text.allSatisfy { $0.isNumber || ".,:;+-()/%°".contains($0) }
                    if !plainDigitsOnly || p.isSmall || abs(p.baselineOffset) > domSize * 0.12 {
                        isAtomFlags[idx] = true
                    }
                } else if p.isSmall && abs(p.baselineOffset) > domSize * 0.14 && !isDegreeLike(p.text) {
                    isAtomFlags[idx] = true
                    // Attach adjacent base variable directly preceding the sub/superscript.
                    if idx > 0 {
                        let prev = rawPieces[idx - 1]
                        let gap = p.item.rect.minX - prev.item.rect.maxX
                        if gap < domSize * 0.45 && prev.kind != .link && !FontScripts.containsCJK(prev.text)
                            && prev.text.count <= 3
                        {
                            isAtomFlags[idx - 1] = true
                        }
                    }
                }
            }

            // Build ordered tokens, merging consecutive flagged inline math runs into single InlineAtoms.
            var tokens = [LineToken]()
            var normalRuns = [RunPiece]()
            var atoms = [InlineAtom]()
            var k = 0
            while k < rawPieces.count {
                if isAtomFlags[k] {
                    var group = [rawPieces[k]]
                    var end = k + 1
                    while end < rawPieces.count && isAtomFlags[end]
                        && rawPieces[end].item.rect.minX - group.last!.item.rect.maxX < domSize * 0.55
                    {
                        group.append(rawPieces[end])
                        end += 1
                    }
                    let uRect = group.dropFirst().reduce(group[0].item.rect) { $0.union($1.item.rect) }
                    let ascent = max(domSize * 0.78, uRect.maxY - domBaseline)
                    let descent = max(domSize * 0.22, domBaseline - uRect.minY)
                    var offsets = [Int32: CGPoint]()
                    for p in group {
                        offsets[p.item.id] = CGPoint(
                            x: p.format.matrix.tx - uRect.minX, y: p.format.matrix.ty - domBaseline)
                    }
                    let atom = InlineAtom(
                        id: atomCounter, runs: group.map(\.item),
                        rawText: group.map(\.text).joined(),
                        bounds: uRect, baseline: domBaseline,
                        ascent: ascent, descent: descent,
                        advance: max(2, uRect.width + 0.6),
                        relativeOffsets: offsets)
                    atomCounter += 1
                    atoms.append(atom)
                    tokens.append(.atom(atom))
                    k = end
                } else {
                    normalRuns.append(rawPieces[k])
                    tokens.append(.run(rawPieces[k]))
                    k += 1
                }
            }

            let groupTag = activeEntries.compactMap { tags[$0.item.id] }.first
            let bounds = lineSpan
            lines.append(
                VisualLine(
                    baseline: domBaseline,
                    startX: activeEntries.first!.fmt.matrix.tx,
                    maxX: bounds.maxX,
                    bounds: bounds,
                    dominantSize: domSize,
                    dominantFormat: dominant.fmt,
                    dominantInk: domInk,
                    runs: normalRuns,
                    whitespaceRuns: lineWS,
                    inlineAtoms: atoms,
                    tokens: tokens,
                    structGroupID: groupTag?.groupID,
                    structType: groupTag?.type,
                    captionPrefix: prefixItems))
        }
        return lines
    }

    private static func isDegreeLike(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed == "°" || trimmed == "◦" || trimmed == "º"
    }

    private static func detectDisplayFormulas(_ lines: [VisualLine], bodySize: CGFloat) -> [Bool] {
        var mask = [Bool](repeating: false, count: lines.count)
        for (i, line) in lines.enumerated() {
            if line.structType == "FORMULA" {
                mask[i] = true
                continue
            }
            let totalPieces = line.runs + line.inlineAtoms.map { atom in
                RunPiece(
                    item: atom.runs[0], text: atom.rawText, format: line.dominantFormat,
                    ink: line.dominantInk, kind: .inlineMath, baselineOffset: 0, isSmall: false, linkIndex: nil)
            }
            var nonWSChars = 0
            var mathChars = 0
            var hasCJK = false
            for token in line.tokens {
                switch token {
                case .run(let p):
                    let t = p.text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if matches(eqNumberRegex, t) { continue }
                    nonWSChars += t.count
                    if FontScripts.containsCJK(t) { hasCJK = true }
                    if p.format.isMathFont || t.unicodeScalars.contains(where: { FontScripts.isMathOnlyScalar($0) }) {
                        mathChars += t.count
                    }
                case .atom(let a):
                    let t = a.rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    nonWSChars += t.count
                    mathChars += t.count
                }
            }
            _ = totalPieces
            if nonWSChars > 0 && !hasCJK && CGFloat(mathChars) / CGFloat(nonWSChars) >= 0.55 {
                // Make sure a short standalone single-word English formula-like label isn't over-flagged if pure Latin.
                let hasOperator = lineText(line).contains { "=+-×÷≤≥≠∈∑∫∂√()[]".contains($0) }
                if hasOperator || line.inlineAtoms.count >= 2
                    || line.runs.contains(where: { $0.format.isMathFont })
                    || line.inlineAtoms.contains(where: { $0.rawText.unicodeScalars.contains(where: { FontScripts.isMathOnlyScalar($0) }) })
                {
                    mask[i] = true
                }
            }
            // Also catch short pure math-atom lines (e.g. standalone displayed fraction/matrix line).
            if !mask[i] && !hasCJK && line.runs.isEmpty && !line.inlineAtoms.isEmpty && line.dominantSize >= bodySize * 0.6 {
                mask[i] = true
            }
        }
        return mask
    }

}
