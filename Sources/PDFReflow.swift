import AppKit
import PDFKit

enum ReflowMode: String {
    case fixed
    case linked

    var title: String {
        self == .fixed ? "固定版面" : "联动排版"
    }

    var hint: String {
        self == .fixed ? "其他内容不动，仅在当前段落空间内重排" : "同栏后续段落随增删自动上下移动，遇公式/图片/表格/页底暂停"
    }
}

struct ReflowPlan {
    let mode: ReflowMode
    let editedLayout: PDFParagraph.Layout
    let shifts: [(block: PageLayout.Block, dy: CGFloat)]
    let blockedBy: (kind: PageLayout.BlockKind, barrierY: CGFloat)?
    let fits: Bool
    let effectiveBottomLimit: CGFloat

    var blockedMessage: String? {
        guard let blockedBy else { return nil }
        let name: String
        switch blockedBy.kind {
        case .formula: name = "公式"
        case .figure: name = "图片"
        case .table: name = "表格"
        case .headerFooter: name = "页脚"
        case .caption: name = "图表标题"
        default: name = "版面边界"
        }
        return "遇到\(name)，联动已暂停"
    }
}

enum PDFReflow {
    static func plan(
        paragraph: PDFParagraph,
        text: String,
        font: NSFont,
        color: NSColor,
        alignment: NSTextAlignment,
        richAttributes: NSAttributedString?,
        useCalibratedKern: Bool,
        orderedAtomIDs: [Int],
        pageLayout: PageLayout?,
        mode: ReflowMode,
        customWidth: CGFloat? = nil
    ) -> ReflowPlan {
        guard mode == .linked, let pageLayout, let block = paragraph.block else {
            var bottom = paragraph.bottom
            if let customWidth, customWidth > paragraph.width, let pageLayout {
                for other in pageLayout.blocks where other.bounds.maxY < paragraph.originalBounds.minY
                    && other.bounds.minX < paragraph.left + customWidth && other.bounds.maxX > paragraph.left
                {
                    bottom = max(bottom, other.bounds.maxY + 1)
                }
            }
            let fixedLayout = paragraph.layout(
                text, font: font, color: color, alignment: alignment,
                richAttributes: richAttributes, useCalibratedKern: useCalibratedKern,
                customWidth: customWidth, bottomLimit: bottom,
                orderedAtomIDs: orderedAtomIDs)
            return ReflowPlan(
                mode: .fixed, editedLayout: fixedLayout, shifts: [],
                blockedBy: nil, fits: fixedLayout.fits,
                effectiveBottomLimit: bottom)
        }

        let (movable, barrier) = pageLayout.followingBlocks(
            after: block, right: paragraph.left + (customWidth ?? paragraph.width))
        let pageFloor = pageLayout.cropBox.minY + 18
        let barrierKind: PageLayout.BlockKind = barrier?.kind ?? .headerFooter
        let barrierTopY = max(pageFloor, (barrier?.topY ?? pageLayout.cropBox.minY) + 4)

        let probe = paragraph.layout(
            text, font: font, color: color, alignment: alignment,
            richAttributes: richAttributes, useCalibratedKern: useCalibratedKern,
            customWidth: customWidth, bottomLimit: barrierTopY,
            orderedAtomIDs: orderedAtomIDs)

        let oldBaseline = paragraph.linesMeta.last?.baseline ?? paragraph.baseline
        let newBaseline = probe.lines.last?.origin.y ?? paragraph.baseline
        let dy = newBaseline - oldBaseline
        let bottom = movable.last?.bounds.minY ?? paragraph.originalBounds.minY
        let slack = max(0, bottom - barrierTopY)
        var compression = max(0, -dy - slack)
        var shift = dy
        var previous = paragraph.originalBounds.minY
        let minimumGap = max(4, paragraph.leading * 0.45)
        var shifts = [(block: PageLayout.Block, dy: CGFloat)]()
        var fits = probe.fits

        // A gap belongs BEFORE its following block. Each point saved here reduces
        // the downward displacement of this block and every subsequent one.
        for sibling in movable {
            let gap = previous - sibling.bounds.maxY
            let take = min(compression, max(0, gap - minimumGap))
            shift += take
            compression -= take
            if sibling.bounds.minY + shift < barrierTopY - 0.01 { fits = false }
            if abs(shift) > 0.01 { shifts.append((sibling, shift)) }
            previous = sibling.bounds.minY
        }
        if !movable.isEmpty && compression > 0.01 { fits = false }
        return ReflowPlan(
            mode: .linked, editedLayout: probe, shifts: fits ? shifts : [],
            blockedBy: fits ? nil : (barrierKind, barrierTopY),
            fits: fits, effectiveBottomLimit: barrierTopY)
    }
}
