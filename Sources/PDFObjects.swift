import AppKit
import CoreText
import PDFKit

// All calls are serialized on the main thread. Keep the input bytes alive until close.
final class PDFObjects {
    static let initialize: Void = { FPDF_InitLibrary() }()
    struct Item {
        var id: Int32
        var kind: Int32
        var rect: CGRect
        var title: String { [1: "文字", 2: "矢量图形", 3: "图片", 4: "渐变", 5: "组合图"][kind] ?? "对象" }
    }
    // Switching pages in the same revision should not reparse the whole PDF.
    // Hold a single backing buffer as long as any page from that revision lives.
    private final class Source {
        let bytes: NSData
        let handle: PRef
        let editable: Bool
        init?(_ data: Data) {
            _ = PDFObjects.initialize
            let safe = EmbeddedText.isolateCollidingSubsets(in: data)
            bytes = safe as NSData
            guard let file = FPDF_LoadMemDocument64(bytes.bytes, bytes.length, nil) else { return nil }
            handle = file
            editable = FPDF_GetSecurityHandlerRevision(file) < 0 && FPDF_GetSignatureCount(file) == 0
        }
        deinit { FPDF_CloseDocument(handle) }
    }
    private let source: Source
    private var document: PRef { source.handle }
    let page: PRef
    let index: Int
    private var tiles = [Int64: [Int32]]()
    private var unindexed = [Int32]()
    private var indexedCount = 0
    private var curves = [Int32: Vector]()
    private var formats = [Int32: TextFormat]()
    var editable: Bool { source.editable }
    convenience init?(_ data: Data, _ index: Int) {
        guard let source = Source(data) else { return nil }
        self.init(source, index)
    }
    private init?(_ source: Source, _ index: Int) {
        guard index >= 0, let n = Int32(exactly: index), let p = FPDF_LoadPage(source.handle, n) else {
            return nil
        }
        self.source = source
        self.index = index
        page = p
    }
    func anotherPage(_ index: Int) -> PDFObjects? { PDFObjects(source, index) }
    deinit { FPDF_ClosePage(page) }
    func items() -> [Item] {
        var all = [Item]()
        for id in 0..<max(0, FPDFPage_CountObjects(page)) {
            guard let obj = FPDFPage_GetObject(page, id) else { continue }
            var a: Float = 0
            var b: Float = 0
            var c: Float = 0
            var d: Float = 0
            guard FPDFPageObj_GetBounds(obj, &a, &b, &c, &d) != 0, [a, b, c, d].allSatisfy({ $0.isFinite })
            else { continue }
            let box = CGRect(x: CGFloat(a), y: CGFloat(b), width: CGFloat(c - a), height: CGFloat(d - b))
                .standardized
            if box.width + box.height > 0.1 {
                all.append(Item(id: id, kind: FPDFPageObj_GetType(obj), rect: box))
            }
        }
        return all
    }
    func text(_ item: Item) -> String {
        joinedText([item][...])
    }
    func joinedText(_ items: ArraySlice<Item>) -> String {
        textPieces(items).joined()
    }
    func textPieces(_ items: ArraySlice<Item>) -> [String] {
        guard let layer = FPDFText_LoadPage(page) else { return [] }
        defer { FPDFText_ClosePage(layer) }
        return items.map { text($0, layer: layer) }
    }
    private func text(_ item: Item, layer: PRef) -> String {
        guard item.kind == 1, let o = FPDFPage_GetObject(page, item.id) else { return "" }
        let size = FPDFTextObj_GetText(o, layer, nil, 0)
        guard size > 2 && size < 4_000_000 && size % 2 == 0 else { return "" }
        var buffer = [UInt16](repeating: 0, count: Int(size / 2))
        guard FPDFTextObj_GetText(o, layer, &buffer, size) > 0 else { return "" }
        return String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF16.self)
    }
    func transform(_ item: Item, to box: CGRect) -> Bool {
        guard editable, let obj = FPDFPage_GetObject(page, item.id) else { return false }
        let src = item.rect
        let sx = src.width > 0.01 ? box.width / src.width : 1
        let sy = src.height > 0.01 ? box.height / src.height : 1
        FPDFPageObj_Transform(obj, sx, 0, 0, sy, box.minX - src.minX * sx, box.minY - src.minY * sy)
        return true
    }
    func translate(_ item: Item, dx: CGFloat, dy: CGFloat) -> Bool {
        guard editable, dx.isFinite, dy.isFinite, let obj = FPDFPage_GetObject(page, item.id) else {
            return false
        }
        if abs(dx) < 0.0001 && abs(dy) < 0.0001 { return true }
        FPDFPageObj_Transform(obj, 1, 0, 0, 1, dx, dy)
        return true
    }
    func remove(_ item: Item) -> Bool {
        guard editable, let obj = FPDFPage_GetObject(page, item.id), FPDFPage_RemoveObject(page, obj) != 0
        else { return false }
        FPDFPageObj_Destroy(obj)
        return true
    }
    func color(_ item: Item, _ color: NSColor) -> Bool {
        guard editable, let obj = FPDFPage_GetObject(page, item.id), let c = color.usingColorSpace(.sRGB) else {
            return false
        }
        let r = UInt32(max(0, min(255, (c.redComponent * 255).rounded())))
        let g = UInt32(max(0, min(255, (c.greenComponent * 255).rounded())))
        let b = UInt32(max(0, min(255, (c.blueComponent * 255).rounded())))
        var oldR: UInt32 = 0
        var oldG: UInt32 = 0
        var oldB: UInt32 = 0
        var oldA: UInt32 = 0
        let fillAlpha =
            (FPDFPageObj_GetFillColor(obj, &oldR, &oldG, &oldB, &oldA) != 0 && oldA > 0) ? oldA : 255
        oldA = 0
        let strokeAlpha =
            (FPDFPageObj_GetStrokeColor(obj, &oldR, &oldG, &oldB, &oldA) != 0 && oldA > 0) ? oldA : 255
        if item.kind == 2 {
            var fillMode: Int32 = 0
            var stroke: Int32 = 0
            if FPDFPath_GetDrawMode(obj, &fillMode, &stroke) != 0 {
                if fillMode != 0 && stroke != 0 {
                    return FPDFPageObj_SetStrokeColor(obj, r, g, b, strokeAlpha) != 0
                }
                var changed = false
                if fillMode != 0, FPDFPageObj_SetFillColor(obj, r, g, b, fillAlpha) != 0 { changed = true }
                if stroke != 0, FPDFPageObj_SetStrokeColor(obj, r, g, b, strokeAlpha) != 0 {
                    changed = true
                }
                return changed
            }
        }
        if item.kind == 1 {
            let rm = FPDFTextObj_GetTextRenderMode(obj)
            var changed = false
            if rm != 1, FPDFPageObj_SetFillColor(obj, r, g, b, fillAlpha) != 0 { changed = true }
            if rm == 1 || rm == 2, FPDFPageObj_SetStrokeColor(obj, r, g, b, strokeAlpha) != 0 {
                changed = true
            }
            return changed
        }
        let fill = FPDFPageObj_SetFillColor(obj, r, g, b, fillAlpha)
        let stroke = FPDFPageObj_SetStrokeColor(obj, r, g, b, strokeAlpha)
        return fill != 0 || stroke != 0
    }
    func insert(_ image: CGImage, at rect: CGRect) -> Bool {
        guard editable, image.width > 0, image.height > 0 else { return false }
        let scale = min(1, 3200.0 / CGFloat(max(image.width, image.height)))
        let w = max(1, Int(CGFloat(image.width) * scale))
        let h = max(1, Int(CGFloat(image.height) * scale))
        guard
            let context = CGContext(
                data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                    | CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return false }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let bytes = context.data else { return false }
        let pixels = bytes.assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            let a = Int(pixels[i + 3])
            if a > 0 && a < 255 {
                for c in 0..<3 { pixels[i + c] = UInt8(clamping: Int(pixels[i + c]) * 255 / a) }
            }
        }
        guard let bitmap = FPDFBitmap_CreateEx(Int32(w), Int32(h), 4, bytes, Int32(w * 4)) else { return false }
        defer { FPDFBitmap_Destroy(bitmap) }
        guard let ob = FPDFPageObj_NewImageObj(document) else { return false }
        guard FPDFImageObj_SetBitmap(nil, 0, ob, bitmap) != 0,
            FPDFImageObj_SetMatrix(ob, rect.width, 0, 0, rect.height, rect.minX, rect.minY) != 0
        else {
            FPDFPageObj_Destroy(ob)
            return false
        }
        return FPDFPage_InsertObject(page, ob) != 0
    }
    func rotate(_ item: Item, around center: CGPoint, angle: CGFloat) -> Bool {
        guard editable, let object = FPDFPage_GetObject(page, item.id), angle.isFinite else { return false }
        let c = cos(angle)
        let s = sin(angle)
        FPDFPageObj_Transform(
            object, c, s, -s, c,
            center.x * (1 - c) + center.y * s, center.y * (1 - c) - center.x * s)
        return true
    }
    func lineStyle(_ item: Item, width: CGFloat?, fill: NSColor?, changeFill: Bool) -> Bool {
        guard item.kind == 2, let object = FPDFPage_GetObject(page, item.id) else { return false }
        var mode: Int32 = 0
        var stroke: Int32 = 0
        guard FPDFPath_GetDrawMode(object, &mode, &stroke) != 0 else { return false }
        if let width {
            var matrix = ClioMatrix()
            var scale: CGFloat = 1
            if FPDFPageObj_GetMatrix(object, &matrix) != 0 {
                let detF = abs(matrix.a * matrix.d - matrix.b * matrix.c)
                let det = CGFloat(detF).squareRoot()
                if det.isFinite && det > 0.001 { scale = det }
            }
            guard FPDFPageObj_SetStrokeWidth(object, Float(width / scale)) != 0 else { return false }
            stroke = width > 0 ? 1 : 0
        }
        if changeFill {
            mode = fill == nil ? 0 : 2
            if let c = fill?.usingColorSpace(.sRGB) {
                func byte(_ v: CGFloat) -> UInt32 { UInt32(min(255, max(0, (v * 255).rounded()))) }
                guard
                    FPDFPageObj_SetFillColor(
                        object, byte(c.redComponent), byte(c.greenComponent),
                        byte(c.blueComponent), byte(c.alphaComponent)) != 0
                else { return false }
            }
        }
        return (mode != 0 || stroke != 0) && FPDFPath_SetDrawMode(object, mode, stroke) != 0
    }

    // Resolve ownership on the original page once. A moved link must not be
    // transformed again if it lands inside a second selected paragraph.
    func updateLinks(on original: PDFPage, boxes: [Int: CGRect] = [:],
        moves: [(from: CGRect, to: CGRect)]) -> Bool
    {
        guard !boxes.isEmpty || !moves.isEmpty else { return true }
        var remaining = Set(boxes.keys)
        for (index, link) in original.annotations.enumerated() where link.type == "Link" {
            let old = link.bounds
            let center = CGPoint(x: old.midX, y: old.midY)
            let dest: CGRect
            if let box = boxes[index] {
                dest = box
                remaining.remove(index)
            } else if let (src, dst) = moves.first(where: { $0.from.insetBy(dx: -2, dy: -2).contains(center) }) {
                guard src.width > 0, src.height > 0 else { return false }
                let sx = dst.width / src.width, sy = dst.height / src.height
                dest = CGRect(x: dst.minX + (old.minX - src.minX) * sx,
                    y: dst.minY + (old.minY - src.minY) * sy, width: old.width * sx, height: old.height * sy)
            } else { continue }
            guard !dest.isEmpty, !dest.isInfinite, !old.isEmpty,
                let note = FPDFPage_GetAnnot(page, Int32(index)) else { return false }
            defer { FPDFPage_CloseAnnot(note) }
            var rect = ClioBounds()
            let linkSubtype: Int32 = 2
            guard FPDFAnnot_GetSubtype(note) == linkSubtype, FPDFAnnot_GetRect(note, &rect) != 0,
                abs(CGFloat(rect.left) - old.minX) < 0.5, abs(CGFloat(rect.bottom) - old.minY) < 0.5
            else { return false }
            var quad = [Float](repeating: 0, count: 8)
            for i in 0..<FPDFAnnot_CountAttachmentPoints(note) {
                guard FPDFAnnot_GetAttachmentPoints(note, i, &quad) != 0 else { return false }
                for j in stride(from: 0, to: 8, by: 2) {
                    quad[j] = Float(dest.minX + (CGFloat(quad[j]) - old.minX) * dest.width / old.width)
                    quad[j + 1] = Float(dest.minY + (CGFloat(quad[j + 1]) - old.minY) * dest.height / old.height)
                }
                guard FPDFAnnot_SetAttachmentPoints(note, i, &quad) != 0 else { return false }
            }
            rect = ClioBounds(left: Float(dest.minX), top: Float(dest.maxY),
                right: Float(dest.maxX), bottom: Float(dest.minY))
            guard FPDFAnnot_SetRect(note, &rect) != 0 else { return false }
        }
        return remaining.isEmpty
    }

    func contentID(_ item: Item) -> Int32 {
        guard let obj = FPDFPage_GetObject(page, item.id) else { return -1 }
        return FPDFPageObj_GetMarkedContentID(obj)
    }

    // Share the original marked-content sequence, including its parent tree entry.
    // The source must still belong to this document until all fragments inherit it.
    private func carryMarks(from source: PRef, to target: PRef) -> Bool {
        guard FPDFPageObj_GetMarkedContentID(source) >= 0 else { return true }
        for i in 0..<max(0, FPDFPageObj_CountMarks(source)) {
            guard let mark = FPDFPageObj_GetMark(source, UInt(i)),
                FPDFPageObjMark_GetParamValueType(mark, "ActualText") == 0,
                FPDFPageObj_AddExistingMark(target, mark) != 0
            else { return false }
        }
        return FPDFPageObj_GetMarkedContentID(target) == FPDFPageObj_GetMarkedContentID(source)
    }

    // Importing into the destination document first gives the copied objects
    // their own valid image/font resources, even for a subset font.
    func importObjects(
        from bytes: Data, sourcePage: Int, ids: Set<Int32>? = nil, offset: CGPoint = .zero,
        at insertion: Int? = nil, inheriting sourceItem: Item? = nil
    )
        -> Bool
    {
        guard editable, let from = Source(bytes), var index = Int32(exactly: sourcePage) else { return false }
        let end = FPDF_GetPageCount(document)
        guard FPDF_ImportPagesByIndex(document, from.handle, &index, 1, end) != 0 else { return false }
        defer { FPDFPage_Delete(document, end) }
        guard let temp = FPDF_LoadPage(document, end) else { return false }
        defer { FPDF_ClosePage(temp) }
        let selected = (0..<max(0, FPDFPage_CountObjects(temp))).filter { ids?.contains($0) ?? true }
        guard !selected.isEmpty, ids == nil || ids?.count == selected.count else { return false }
        let objects = selected.compactMap { FPDFPage_GetObject(temp, $0) }
        guard objects.count == selected.count else { return false }
        if let sourceItem {
            guard let source = FPDFPage_GetObject(page, sourceItem.id),
                objects.allSatisfy({ carryMarks(from: source, to: $0) })
            else { return false }
        }
        for (i, obj) in objects.enumerated() {
            guard FPDFPage_RemoveObject(temp, obj) != 0 else { return false }
            if offset != .zero { FPDFPageObj_Transform(obj, 1, 0, 0, 1, offset.x, offset.y) }
            if let insertion {
                guard FPDFPage_InsertObjectAtIndex(page, obj, insertion + i) != 0 else { return false }
            } else if FPDFPage_InsertObject(page, obj) == 0 {
                return false
            }
        }
        return true
    }

    func reorder(_ ids: Set<Int32>, front: Bool) -> Bool {
        guard editable else { return false }
        let indexes = 0..<max(0, FPDFPage_CountObjects(page))
        let moving = indexes.filter { ids.contains($0) == front }
        let objects = moving.compactMap { FPDFPage_GetObject(page, $0) }
        guard objects.count == moving.count else { return false }
        for obj in objects {
            guard FPDFPage_RemoveObject(page, obj) != 0 else { return false }
            if FPDFPage_InsertObject(page, obj) == 0 { return false }
        }
        return true
    }

    // Move selected objects one visual step above or below the nearest
    // overlapping unselected object in paint order.
    func reorderStep(_ ids: Set<Int32>, forward: Bool) -> Bool {
        guard editable, !ids.isEmpty else { return false }
        let all = items()
        let count = Int(FPDFPage_CountObjects(page))
        guard count > 1 else { return true }
        let selectedItems = all.filter { ids.contains($0.id) }
        guard !selectedItems.isEmpty else { return false }
        let union = selectedItems.dropFirst().reduce(selectedItems[0].rect) { $0.union($1.rect) }
        let unselected = all.filter { !ids.contains($0.id) && $0.rect.intersects(union) }
        guard let minID = ids.min(), let maxID = ids.max() else { return false }
        let targetInsert: Int
        if forward {
            let candidate =
                unselected.first(where: { $0.id > maxID })
                ?? all.first(where: { !ids.contains($0.id) && $0.id > maxID })
            guard let nextObj = candidate else { return true }
            targetInsert = Int(nextObj.id)
        } else {
            let candidate =
                unselected.last(where: { $0.id < minID })
                ?? all.last(where: { !ids.contains($0.id) && $0.id < minID })
            guard let prevObj = candidate else { return true }
            targetInsert = Int(prevObj.id)
        }
        let movingIDs = (0..<Int32(count)).filter { ids.contains($0) }
        let movingObjs = movingIDs.compactMap { FPDFPage_GetObject(page, $0) }
        guard movingObjs.count == movingIDs.count else { return false }
        var insertAt = targetInsert
        if forward {
            let removedBefore = movingIDs.filter { Int($0) <= targetInsert }.count
            insertAt = max(0, targetInsert + 1 - removedBefore)
        }
        for obj in movingObjs {
            guard FPDFPage_RemoveObject(page, obj) != 0 else { return false }
        }
        for (offset, obj) in movingObjs.enumerated() {
            if FPDFPage_InsertObjectAtIndex(page, obj, insertAt + offset) == 0 { return false }
        }
        return true
    }

    func structTags() -> [Int32: (groupID: Int, type: String)] {
        guard let tree = FPDF_StructTree_GetForPage(page) else { return [:] }
        defer { FPDF_StructTree_Close(tree) }
        var nextGroup = 1
        var mcidToGroup = [Int32: (Int, String)]()
        let blockTypes = Set([
            "P", "H", "H1", "H2", "H3", "H4", "H5", "H6", "CAPTION", "LI", "LBODY",
            "FORMULA", "TABLE", "TD", "TH", "FIGURE",
        ])
        func elementType(_ el: PRef) -> String {
            let needed = FPDF_StructElement_GetType(el, nil, 0)
            guard needed >= 2, needed < 256, needed % 2 == 0 else { return "" }
            var buf = [UInt16](repeating: 0, count: Int(needed / 2))
            guard FPDF_StructElement_GetType(el, &buf, needed) > 0 else { return "" }
            return String(decoding: buf.prefix(while: { $0 != 0 }), as: UTF16.self).uppercased()
        }
        func walk(_ el: PRef, current: (Int, String)?, depth: Int) {
            guard depth < 32 else { return }
            let type = elementType(el)
            let active: (Int, String)?
            if blockTypes.contains(type) {
                let g = (nextGroup, type)
                nextGroup += 1
                active = g
            } else {
                active = current
            }
            if let active {
                let mcidCount = FPDF_StructElement_GetMarkedContentIdCount(el)
                if mcidCount > 0 {
                    for i in 0..<mcidCount {
                        let mcid = FPDF_StructElement_GetMarkedContentIdAtIndex(el, i)
                        if mcid >= 0 && mcidToGroup[mcid] == nil {
                            mcidToGroup[mcid] = active
                        }
                    }
                } else {
                    let single = FPDF_StructElement_GetMarkedContentID(el)
                    if single >= 0 && mcidToGroup[single] == nil {
                        mcidToGroup[single] = active
                    }
                }
            }
            let children = max(0, FPDF_StructElement_CountChildren(el))
            for i in 0..<children {
                if let child = FPDF_StructElement_GetChildAtIndex(el, i) {
                    walk(child, current: active, depth: depth + 1)
                }
            }
        }
        let roots = max(0, FPDF_StructTree_CountChildren(tree))
        for i in 0..<roots {
            if let child = FPDF_StructTree_GetChildAtIndex(tree, i) {
                walk(child, current: nil, depth: 0)
            }
        }
        guard !mcidToGroup.isEmpty else { return [:] }
        var result = [Int32: (groupID: Int, type: String)]()
        for id in 0..<max(0, FPDFPage_CountObjects(page)) {
            guard let obj = FPDFPage_GetObject(page, id) else { continue }
            let mcid = FPDFPageObj_GetMarkedContentID(obj)
            if mcid >= 0, let entry = mcidToGroup[mcid] {
                result[id] = entry
            }
        }
        return result
    }

    func fontData(_ item: Item) -> Data? {
        guard item.kind == 1, let obj = FPDFPage_GetObject(page, item.id),
            let font = FPDFTextObj_GetFont(obj), FPDFFont_GetIsEmbedded(font) == 1
        else { return nil }
        var needed = 0
        guard FPDFFont_GetFontData(font, nil, 0, &needed) != 0, needed > 12, needed <= 16_000_000 else {
            return nil
        }
        var buffer = Data(count: needed)
        var written = 0
        let ok = buffer.withUnsafeMutableBytes { raw -> Int32 in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return 0 }
            return FPDFFont_GetFontData(font, ptr, needed, &written)
        }
        guard ok != 0, written > 12, written <= needed else { return nil }
        if written < needed { buffer.removeSubrange(written..<needed) }
        return buffer
    }

    func glyphWidth(_ item: Item, glyph: UInt32, size: CGFloat) -> CGFloat? {
        guard item.kind == 1, let obj = FPDFPage_GetObject(page, item.id),
            let font = FPDFTextObj_GetFont(obj)
        else { return nil }
        var width: Float = 0
        guard FPDFFont_GetGlyphWidth(font, glyph, Float(size), &width) != 0,
            width.isFinite, width >= 0
        else { return nil }
        return CGFloat(width)
    }

    func renderRegion(
        _ region: CGRect, cropBox: CGRect, scale: CGFloat, hiding hiddenIDs: Set<Int32> = [],
        transparent: Bool = false
    ) -> CGImage? {
        let clipped = region.intersection(cropBox)
        guard !clipped.isNull, !clipped.isEmpty, scale.isFinite, scale > 0 else { return nil }
        var effScale = scale
        let rawW = ceil(clipped.width * effScale)
        let rawH = ceil(clipped.height * effScale)
        let maxSide = max(rawW, rawH)
        if maxSide > 4096 { effScale *= 4096 / maxSide }
        let w = max(1, Int(ceil(clipped.width * effScale)))
        let h = max(1, Int(ceil(clipped.height * effScale)))
        guard let bmp = FPDFBitmap_Create(Int32(w), Int32(h), 1) else { return nil }
        defer { FPDFBitmap_Destroy(bmp) }
        FPDFBitmap_FillRect(bmp, 0, 0, Int32(w), Int32(h), transparent ? 0x0000_0000 : 0xFFFF_FFFF)
        let renderBlock: (PRef) -> CGImage? = { targetPage in
            let sizeX = Int32(round(cropBox.width * effScale))
            let sizeY = Int32(round(cropBox.height * effScale))
            let startX = -Int32(round((clipped.minX - cropBox.minX) * effScale))
            let startY = -Int32(round((cropBox.maxY - clipped.maxY) * effScale))
            FPDF_RenderPageBitmap(bmp, targetPage, startX, startY, sizeX, sizeY, 0, 0x01)
            let stride = Int(FPDFBitmap_GetStride(bmp))
            guard let rawPtr = FPDFBitmap_GetBuffer(bmp), stride >= w * 4 else { return nil }
            let copy = Data(bytes: rawPtr, count: stride * h)
            guard let provider = CGDataProvider(data: copy as CFData) else { return nil }
            let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
            return CGImage(
                width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }
        if !hiddenIDs.isEmpty {
            // Load an independent page object list on the same immutable
            // revision. SetIsActive affects rendering immediately. Generating
            // content here would write hidden objects back to the shared PDF.
            guard let scratch = anotherPage(index) else { return nil }
            let total = max(0, FPDFPage_CountObjects(scratch.page))
            for id in hiddenIDs where id >= 0 && id < total {
                if let obj = FPDFPage_GetObject(scratch.page, id) {
                    guard FPDFPageObj_SetIsActive(obj, 0) != 0 else { return nil }
                }
            }
            return withExtendedLifetime(scratch) { renderBlock(scratch.page) }
        }
        return renderBlock(page)
    }

    func renderOnly(_ ids: Set<Int32>, in region: CGRect, cropBox: CGRect, scale: CGFloat) -> CGImage? {
        guard !ids.isEmpty else { return nil }
        let total = max(0, FPDFPage_CountObjects(page))
        var hidden = Set<Int32>()
        for id in 0..<total where !ids.contains(id) { hidden.insert(id) }
        return renderRegion(region, cropBox: cropBox, scale: scale, hiding: hidden, transparent: true)
    }

    func result() -> Data? {
        guard editable else { return nil }
        // Quartz embeds sRGB as an ICC profile. When PDFium rewrites a
        // content stream it can silently turn ICC text or vector fills black,
        // including tinted paper backgrounds and nearby shapes outside the
        // edited paragraph. Resolve visible ink before generating that stream.
        for index in 0..<max(0, FPDFPage_CountObjects(page)) {
            guard let obj = FPDFPage_GetObject(page, index) else { continue }
            let kind = FPDFPageObj_GetType(obj)
            var r: UInt32 = 0
            var g: UInt32 = 0
            var b: UInt32 = 0
            var a: UInt32 = 0
            if kind == 1 {
                let mode = FPDFTextObj_GetTextRenderMode(obj)
                if [0, 2, 4, 6].contains(mode), FPDFPageObj_GetFillColor(obj, &r, &g, &b, &a) != 0,
                    r | g | b != 0, FPDFPageObj_SetFillColor(obj, r, g, b, a) == 0
                {
                    return nil
                }
                if [1, 2, 5, 6].contains(mode), FPDFPageObj_GetStrokeColor(obj, &r, &g, &b, &a) != 0,
                    r | g | b != 0, FPDFPageObj_SetStrokeColor(obj, r, g, b, a) == 0
                {
                    return nil
                }
            } else if kind == 2 {
                var fillMode: Int32 = 0
                var stroke: Int32 = 0
                guard FPDFPath_GetDrawMode(obj, &fillMode, &stroke) != 0 else { continue }
                if fillMode != 0, FPDFPageObj_GetFillColor(obj, &r, &g, &b, &a) != 0,
                    r | g | b != 0, FPDFPageObj_SetFillColor(obj, r, g, b, a) == 0
                {
                    return nil
                }
                if stroke != 0, FPDFPageObj_GetStrokeColor(obj, &r, &g, &b, &a) != 0,
                    r | g | b != 0, FPDFPageObj_SetStrokeColor(obj, r, g, b, a) == 0
                {
                    return nil
                }
            }
        }
        guard FPDFPage_GenerateContent(page) != 0 else { return nil }
        return savedCopy()
    }
    func savedCopy() -> Data? {
        guard editable else { return nil }
        let out = NSMutableData()
        var writer = Writer()
        writer.version = 1
        writer.data = Unmanaged.passUnretained(out).toOpaque()
        writer.WriteBlock = { target, ptr, size in
            guard let token = target?.pointee.data, let ptr else { return 0 }
            Unmanaged<NSMutableData>.fromOpaque(token).takeUnretainedValue().append(ptr, length: Int(size))
            return 1
        }
        guard FPDF_SaveAsCopy(document, &writer, 2) != 0 else { return nil }
        return out as Data
    }
}

// PDFium supplies local path coordinates. Resolve each Bézier once, in page
// space, for picking and for the live overlay. Never use the object's bounding
// rectangle as the hit target for a stroked path.
extension PDFObjects {
    struct Vector {
        let path: CGPath
        let fill: CGPathFillRule?
        let lineWidth: CGFloat

        func contains(_ point: CGPoint, tolerance: CGFloat) -> Bool {
            if let fill, path.contains(point, using: fill) { return true }
            guard lineWidth > 0 else { return false }
            let outline = path.copy(
                strokingWithWidth: lineWidth + tolerance * 2,
                lineCap: .round, lineJoin: .round, miterLimit: 4)
            return outline.contains(point)
        }
    }

    private func matrix(_ obj: PRef) -> CGAffineTransform {
        var m = ClioMatrix()
        guard FPDFPageObj_GetMatrix(obj, &m) != 0 else { return .identity }
        return CGAffineTransform(
            a: CGFloat(m.a), b: CGFloat(m.b), c: CGFloat(m.c),
            d: CGFloat(m.d), tx: CGFloat(m.e), ty: CGFloat(m.f))
    }

    func vector(_ item: Item) -> Vector? {
        if let cached = curves[item.id] { return cached }
        guard item.kind == 2, let obj = FPDFPage_GetObject(page, item.id) else { return nil }
        let count = FPDFPath_CountSegments(obj)
        var mode: Int32 = 0
        var stroke: Int32 = 0
        var width: Float = 0
        guard count > 0, count <= 500_000,
            FPDFPath_GetDrawMode(obj, &mode, &stroke) != 0, mode != 0 || stroke != 0
        else { return nil }
        _ = FPDFPageObj_GetStrokeWidth(obj, &width)
        let m = matrix(obj)
        let path = CGMutablePath()
        var controls = [CGPoint]()
        for i in 0..<count {
            var x: Float = 0
            var y: Float = 0
            guard let seg = FPDFPath_GetPathSegment(obj, i),
                FPDFPathSegment_GetPoint(seg, &x, &y) != 0
            else { return nil }
            let pt = CGPoint(x: CGFloat(x), y: CGFloat(y)).applying(m)
            guard pt.x.isFinite, pt.y.isFinite else { return nil }
            switch FPDFPathSegment_GetType(seg) {
            case 2: path.move(to: pt)
            case 0: path.addLine(to: pt)
            case 1:
                if controls.count < 2 {
                    controls.append(pt)
                    continue
                }
                path.addCurve(to: pt, control1: controls[0], control2: controls[1])
                controls.removeAll(keepingCapacity: true)
            default: return nil
            }
            if FPDFPathSegment_GetClose(seg) != 0 { path.closeSubpath() }
        }
        let scale = sqrt(abs(m.a * m.d - m.b * m.c))
        let vector = Vector(
            path: path, fill: mode == 0 ? nil : (mode == 1 ? .evenOdd : .winding),
            lineWidth: stroke != 0 ? max(0.15, scale * CGFloat(width)) : 0)
        if curves.count < 8192 { curves[item.id] = vector }
        return vector
    }

    func pick(_ point: CGPoint, among all: [Item], on media: CGRect, tolerance: CGFloat) -> Item? {
        var near: Item?
        // Respect the paint order. A true hit takes priority over an enlarged
        // target, including when several adjacent thin curves overlap.
        let candidates: [Item]
        if all.count > 300, tolerance <= 32, abs(point.x) < 1e7, abs(point.y) < 1e7 {
            func key(_ x: Int, _ y: Int) -> Int64 { (Int64(x) << 32) ^ Int64(UInt32(truncatingIfNeeded: y)) }
            if indexedCount != all.count {
                indexedCount = all.count
                tiles.removeAll(keepingCapacity: true)
                unindexed.removeAll()
                for (i, item) in all.enumerated() {
                    let box = item.rect.insetBy(dx: -4, dy: -4)
                    guard box.width < 520, box.height < 520, abs(box.minX) < 1e7, abs(box.minY) < 1e7 else {
                        unindexed.append(Int32(i))
                        continue
                    }
                    for x in Int(floor(box.minX / 64))...Int(floor(box.maxX / 64)) {
                        for y in Int(floor(box.minY / 64))...Int(floor(box.maxY / 64)) {
                            tiles[key(x, y), default: []].append(Int32(i))
                        }
                    }
                }
            }
            var subset = Set(unindexed)
            for x in Int(floor((point.x - tolerance) / 64))...Int(floor((point.x + tolerance) / 64)) {
                for y in Int(floor((point.y - tolerance) / 64))...Int(floor((point.y + tolerance) / 64)) {
                    subset.formUnion(tiles[key(x, y)] ?? [])
                }
            }
            candidates = subset.sorted().map { all[Int($0)] }
        } else {
            candidates = all
        }
        for item in candidates.reversed() {
            let rect = item.rect
            guard rect.insetBy(dx: -tolerance, dy: -tolerance).contains(point) else { continue }
            if item.kind == 2 {
                guard let v = vector(item) else { continue }
                if rect.width * rect.height >= media.width * media.height * 0.98 && v.fill != nil { continue }
                if v.contains(point, tolerance: 0) { return item }
                if near == nil, v.contains(point, tolerance: tolerance) { near = item }
            } else if item.kind == 1 || item.kind == 3 || item.kind == 5 {
                if rect.contains(point) { return item }
                if near == nil, item.kind == 1 { near = item }
            }
        }
        return near
    }

    func ink(_ item: Item) -> NSColor? {
        guard let obj = FPDFPage_GetObject(page, item.id) else { return nil }
        var r: UInt32 = 0
        var g: UInt32 = 0
        var b: UInt32 = 0
        var a: UInt32 = 0
        let stroke =
            (item.kind == 2 && vector(item)?.fill == nil)
            || (item.kind == 1 && FPDFTextObj_GetTextRenderMode(obj) == 1)
        let found =
            stroke
            ? FPDFPageObj_GetStrokeColor(obj, &r, &g, &b, &a)
            : FPDFPageObj_GetFillColor(obj, &r, &g, &b, &a)
        guard found != 0 else { return nil }
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    struct TextFormat {
        let baseName: String
        let familyName: String
        let matrix: CGAffineTransform
        let size: CGFloat
        let weight: Int
        let flags: Int
        let italicAngle: Int
        let fauxBold: Bool
        let ascent: CGFloat?
        let descent: CGFloat?
        let isEmbedded: Bool
        var horizontal: Bool { matrix.a > 0 && matrix.d > 0 && abs(matrix.b) < 0.01 && abs(matrix.c) < 0.01 }
    }
    func format(_ item: Item) -> TextFormat? {
        if let f = formats[item.id] { return f }
        guard item.kind == 1, let obj = FPDFPage_GetObject(page, item.id) else { return nil }
        var pointSize: Float = 0
        var name = [CChar](repeating: 0, count: 512)
        var family = [CChar](repeating: 0, count: 512)
        let m = matrix(obj)
        guard FPDFTextObj_GetFontSize(obj, &pointSize) != 0 else { return nil }
        var weight = -1
        var flags = 0
        var italicAngle = 0
        var ascent: CGFloat?
        var descent: CGFloat?
        var embedded = false
        let scaleY = hypot(m.c, m.d)
        if let font = FPDFTextObj_GetFont(obj) {
            _ = FPDFFont_GetBaseFontName(font, &name, name.count)
            name[name.count - 1] = 0
            _ = FPDFFont_GetFamilyName(font, &family, family.count)
            family[family.count - 1] = 0
            weight = Int(FPDFFont_GetWeight(font))
            flags = Int(FPDFFont_GetFlags(font))
            var angle: Int32 = 0
            if FPDFFont_GetItalicAngle(font, &angle) != 0 { italicAngle = Int(angle) }
            var asc: Float = 0
            if FPDFFont_GetAscent(font, pointSize, &asc) != 0, asc.isFinite, asc > 0 {
                ascent = CGFloat(asc) * scaleY
            }
            var desc: Float = 0
            if FPDFFont_GetDescent(font, pointSize, &desc) != 0, desc.isFinite {
                descent = CGFloat(desc) * scaleY
            }
            embedded = FPDFFont_GetIsEmbedded(font) == 1
        }
        let size = CGFloat(pointSize) * scaleY
        let face = String(cString: name).components(separatedBy: "+").last ?? ""
        let fam = String(cString: family).trimmingCharacters(in: .whitespacesAndNewlines)
        let fauxBold = FPDFTextObj_GetTextRenderMode(obj) == 2
        let f = TextFormat(
            baseName: face, familyName: fam, matrix: m, size: max(3, min(512, size)),
            weight: weight, flags: flags, italicAngle: italicAngle, fauxBold: fauxBold,
            ascent: ascent, descent: descent, isEmbedded: embedded)
        formats[item.id] = f
        return f
    }

    // Connect adjacent graphical components, leaving body text and the
    // figure caption outside. The resulting selection is inspectable and
    // can still be trimmed with Shift-click before any mutation.
    func figure(_ seed: Item, in all: [Item], on pageBox: CGRect) -> [Item] {
        let area = pageBox.width * pageBox.height
        var box = seed.rect
        var result = [seed]
        var rest = all.filter {
            $0.id != seed.id && [2, 3, 5].contains($0.kind) && $0.rect.width * $0.rect.height < area * 0.8
        }
        let gap = max(3, min(7, pageBox.width / 90))
        for _ in 0..<32 {
            let old = result.count
            rest.removeAll { item in
                guard box.insetBy(dx: -gap, dy: -gap).intersects(item.rect) else { return false }
                box = box.union(item.rect)
                result.append(item)
                return true
            }
            if old == result.count { break }
        }
        if result.count > 1 {
            result += all.filter { $0.kind == 1 && box.contains($0.rect) }
        }
        return result
    }

    // Only join horizontal runs that have compatible baselines, leading,
    // font sizes and column edges. Fall back to the chosen run on ambiguity.
    func paragraph(_ seed: Item, in all: [Item]) -> [Item] {
        guard let f = format(seed), f.horizontal else { return [seed] }
        let size = f.size
        typealias Row = (runs: [Item], box: CGRect, baseline: CGFloat, maxSize: CGFloat)
        let runs: [(Item, CGFloat, CGFloat)] = all.compactMap { item in
            guard item.kind == 1, let g = format(item), g.horizontal,
                g.size >= size * 0.55 && g.size <= size * 1.35
            else { return nil }
            return (item, g.matrix.ty, g.size)
        }.sorted { $0.1 > $1.1 }
        var rows = [Row]()
        var start = 0
        while start < runs.count {
            var end = start + 1
            let anchorY = runs[start].1
            let anchorSize = runs[start].2
            while end < runs.count,
                anchorY - runs[end].1 < max(anchorSize, runs[end].2) * 0.35
            {
                end += 1
            }
            for (run, y, rSize) in runs[start..<end].sorted(by: { $0.0.rect.minX < $1.0.rect.minX }) {
                if var prev = rows.last,
                    abs(prev.baseline - y) < max(prev.maxSize, rSize) * 0.35,
                    run.rect.minX - prev.box.maxX < max(prev.maxSize, rSize) * 2.2,
                    run.rect.minX > prev.box.maxX - max(prev.maxSize, rSize) * 0.65
                {
                    prev.runs.append(run)
                    prev.box = prev.box.union(run.rect)
                    if rSize > prev.maxSize {
                        prev.maxSize = rSize
                        prev.baseline = y
                    }
                    rows[rows.count - 1] = prev
                } else {
                    rows.append(([run], run.rect, y, rSize))
                }
            }
            start = end
        }
        guard let i = rows.firstIndex(where: { $0.runs.contains { $0.id == seed.id } }) else { return [seed] }
        // Attach tiny inline superscripts/subscripts that sit within a row's x-span.
        for j in rows.indices where j != i && rows[j].maxSize < size * 0.72 {
            let sub = rows[j]
            if let host = rows.indices.first(where: { k in
                k != j && rows[k].maxSize >= size * 0.85
                    && sub.box.minX >= rows[k].box.minX - size * 0.4
                    && sub.box.maxX <= rows[k].box.maxX + size * 0.9
                    && sub.baseline >= rows[k].baseline - size * 0.35
                    && sub.baseline <= rows[k].baseline + size * 0.58
            }) {
                rows[host].runs.append(contentsOf: sub.runs)
                rows[host].runs.sort { $0.rect.minX < $1.rect.minX }
                rows[host].box = rows[host].box.union(sub.box)
            }
        }
        let bodyIndices = rows.indices.filter { rows[$0].maxSize >= size * 0.82 && rows[$0].maxSize <= size * 1.22 }
        guard bodyIndices.contains(i) else { return rows[i].runs }
        let seedRow = rows[i]
        let column = bodyIndices.filter { j in
            let b = rows[j].box
            let overlap = min(seedRow.box.maxX, b.maxX) - max(seedRow.box.minX, b.minX)
            return overlap > 0 || abs(seedRow.box.minX - b.minX) < size * 3.0
        }
        guard let k = column.firstIndex(of: i) else { return seedRow.runs }
        var result = seedRow.runs
        var establishedPitch: CGFloat?
        var columnRight = seedRow.box.maxX
        func compatible(_ top: Row, _ bottom: Row, walkingUp: Bool) -> Bool {
            let dy = top.baseline - bottom.baseline
            guard dy > size * 0.85 && dy < size * 2.35 else { return false }
            if let pitch = establishedPitch, abs(dy - pitch) > max(2.5, size * 0.32) { return false }
            let indent = top.box.minX - bottom.box.minX
            // Reject if the bottom row is newly indented (start of a new paragraph).
            guard indent > -size * 0.75 && indent < size * 3.0 else { return false }
            // Ensure top row reaches near the column's right edge rather than ending early as a heading/short paragraph end.
            let refRight = walkingUp ? max(bottom.box.maxX, columnRight) : max(top.box.maxX, columnRight)
            guard top.box.maxX >= max(bottom.box.maxX - size * 2.8, refRight - size * 3.2) else {
                return false
            }
            if walkingUp && top.box.maxX < bottom.box.maxX - size * 2.2 { return false }
            return true
        }
        var lo = k
        var hi = k
        while lo > 0 {
            let prevIndex = lo - 1
            let top = rows[column[prevIndex]]
            let bottom = rows[column[lo]]
            if abs(top.baseline - bottom.baseline) <= size * 0.35 {
                if let next = (0..<prevIndex).reversed().first(where: {
                    abs(rows[column[$0]].baseline - bottom.baseline) > size * 0.35
                }) {
                    let candidate = rows[column[next]]
                    guard compatible(candidate, bottom, walkingUp: true) else { break }
                    if establishedPitch == nil { establishedPitch = candidate.baseline - bottom.baseline }
                    columnRight = max(columnRight, candidate.box.maxX)
                    lo = next
                    result = candidate.runs + result
                    continue
                }
                break
            }
            guard compatible(top, bottom, walkingUp: true) else { break }
            if establishedPitch == nil { establishedPitch = top.baseline - bottom.baseline }
            columnRight = max(columnRight, top.box.maxX)
            lo = prevIndex
            result = top.runs + result
        }
        while hi + 1 < column.count {
            let nextIndex = hi + 1
            let top = rows[column[hi]]
            let bottom = rows[column[nextIndex]]
            if abs(top.baseline - bottom.baseline) <= size * 0.35 {
                if let next = ((nextIndex + 1)..<column.count).first(where: {
                    abs(top.baseline - rows[column[$0]].baseline) > size * 0.35
                }) {
                    let candidate = rows[column[next]]
                    guard compatible(top, candidate, walkingUp: false) else { break }
                    if establishedPitch == nil { establishedPitch = top.baseline - candidate.baseline }
                    columnRight = max(columnRight, candidate.box.maxX)
                    hi = next
                    result += candidate.runs
                    continue
                }
                break
            }
            guard compatible(top, bottom, walkingUp: false) else { break }
            if establishedPitch == nil { establishedPitch = top.baseline - bottom.baseline }
            columnRight = max(columnRight, bottom.box.maxX)
            hi = nextIndex
            result += bottom.runs
        }
        return result
    }

}

// A font subset may have a full Unicode map but contain outlines for only
// a few characters. Reuse codes only for glyphs actually used by this font.
extension PDFObjects {
    struct GlyphLayout {
        let characters: [Unicode.Scalar]
        let origins: [CGFloat]
        let alphabet: Set<Unicode.Scalar>
        let advances: [Unicode.Scalar: CGFloat]
    }

    func glyphLayout(_ item: Item) -> GlyphLayout? {
        guard item.kind == 1, let target = FPDFPage_GetObject(page, item.id),
            let font = FPDFTextObj_GetFont(target), let layer = FPDFText_LoadPage(page)
        else { return nil }
        defer { FPDFText_ClosePage(layer) }
        let count = FPDFText_CountChars(layer)
        guard (1...250_000).contains(count) else { return nil }
        var characters = [Unicode.Scalar]()
        var origins = [CGFloat]()
        var known = Set<Unicode.Scalar>()
        var widths = [Unicode.Scalar: CGFloat]()
        for i in 0..<count {
            guard let obj = FPDFText_GetTextObject(layer, i),
                obj == target || FPDFTextObj_GetFont(obj) == font,
                FPDFText_IsGenerated(layer, i) == 0,
                let scalar = Unicode.Scalar(FPDFText_GetUnicode(layer, i)), scalar.value > 0,
                scalar.value != 0xfffd
            else { continue }
            known.insert(scalar)
            guard obj == target else { continue }
            var x = 0.0
            var y = 0.0
            guard FPDFText_GetCharOrigin(layer, i, &x, &y) != 0, x.isFinite else { return nil }
            if widths[scalar] == nil {
                var bounds = ClioBounds()
                if FPDFText_GetLooseCharBox(layer, i, &bounds) != 0 {
                    let value = CGFloat(bounds.right - bounds.left)
                    if value.isFinite && value > 0 { widths[scalar] = value }
                }
            }
            characters.append(scalar)
            origins.append(x)
        }
        guard !characters.isEmpty else { return nil }
        return GlyphLayout(characters: characters, origins: origins, alphabet: known, advances: widths)
    }

    private func setCharacters(_ text: String, object: PRef, offsets: [CGFloat]?) -> Bool {
        guard !text.isEmpty, !text.utf16.contains(0),
            FPDFText_SetText(object, Array(text.utf16) + [0]) != 0
        else { return false }
        if let offsets, offsets.count > 1 {
            let positions = offsets.dropFirst().map { Float($0 - offsets[0]) }
            guard positions.allSatisfy({ $0.isFinite }),
                FPDFText_SetPositions(object, positions, positions.count) != 0
            else { return false }
        }
        return true
    }

    func updateText(_ item: Item, _ text: String, offsets: [CGFloat]?) -> Bool {
        guard editable, item.kind == 1, let obj = FPDFPage_GetObject(page, item.id),
            let f = format(item), f.horizontal
        else { return false }
        return setCharacters(text, object: obj, offsets: offsets?.map { $0 / f.matrix.a })
    }

    // Retain the embedded font, original glyph positions and baseline for
    // untouched characters on both sides of a replacement. The source object
    // stays alive until both pieces have acquired the font.
    func insertOriginal(
        _ item: Item, _ glyphs: GlyphLayout, range: Range<Int>, at insertion: Int,
        shift: CGFloat = 0
    ) -> Bool {
        guard !range.isEmpty, editable, let source = FPDFPage_GetObject(page, item.id),
            FPDFTextObj_GetTextRenderMode(source) == 0, let font = FPDFTextObj_GetFont(source)
        else { return false }
        var size: Float = 0
        var m = ClioMatrix()
        var r: UInt32 = 0
        var g: UInt32 = 0
        var b: UInt32 = 0
        var a: UInt32 = 0
        guard FPDFPageObj_GetMatrix(source, &m) != 0, m.a > 0,
            FPDFPageObj_GetFillColor(source, &r, &g, &b, &a) != 0,
            FPDFTextObj_GetFontSize(source, &size) != 0,
            let obj = FPDFPageObj_CreateTextObj(document, font, size)
        else { return false }
        let text = String(String.UnicodeScalarView(glyphs.characters[range]))
        m.e = Float(glyphs.origins[range.lowerBound] + shift)
        let positions = glyphs.origins[range].map { $0 / CGFloat(m.a) }
        guard carryMarks(from: source, to: obj), setCharacters(text, object: obj, offsets: positions),
            FPDFPageObj_SetMatrix(obj, &m) != 0, FPDFPageObj_SetFillColor(obj, r, g, b, a) != 0
        else {
            FPDFPageObj_Destroy(obj)
            return false
        }
        return FPDFPage_InsertObjectAtIndex(page, obj, insertion) != 0
    }
}
