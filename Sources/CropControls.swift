import AppKit

/// Directions belong to the source (possibly rotated PDF) while hit areas,
/// pointer shapes and highlights belong to the screen.
struct CropGrip {
    let x: Int, y: Int
    let center: CGPoint
    let area: CGRect
    let cursor: NSCursor

    private static let directions = [(-1, -1), (-1, 0), (-1, 1), (0, -1), (0, 1), (1, -1), (1, 0), (1, 1)]
    static func centers(_ box: CGRect) -> [CGPoint] {
        directions.map { x, y in
            CGPoint(x: box.midX + CGFloat(x) * box.width / 2, y: box.midY + CGFloat(y) * box.height / 2)
        }
    }

    static func handles(_ box: CGRect, flipped: Bool, project: (CGPoint) -> CGPoint = { $0 }) -> [CropGrip] {
        guard !box.isEmpty, !box.isInfinite else { return [] }
        let mid = project(CGPoint(x: box.midX, y: box.midY))
        let corner = project(box.origin)
        let w = 2 * abs(corner.x - mid.x)
        let h = 2 * abs(corner.y - mid.y)
        return zip(directions, centers(box)).map { axes, point in
            let p = project(point)
            let dx = p.x - mid.x
            let dy = p.y - mid.y
            let size: CGSize
            let cursor: NSCursor
            if axes.0 != 0 && axes.1 != 0 {
                let descending = flipped ? dx * dy > 0 : dx * dy < 0
                cursor = .frameResize(position: descending ? .topLeft : .topRight, directions: .all)
                size = CGSize(width: 16, height: 16)
            } else if abs(dx) > abs(dy) {
                cursor = .resizeLeftRight
                size = CGSize(width: 16, height: h)
            } else {
                cursor = .resizeUpDown
                size = CGSize(width: w, height: 16)
            }
            let area = CGRect(
                x: p.x - size.width / 2, y: p.y - size.height / 2,
                width: size.width, height: size.height)
            return CropGrip(x: axes.0, y: axes.1, center: p, area: area, cursor: cursor)
        }
    }

    static func hit(_ point: CGPoint, in grips: [CropGrip]) -> CropGrip? {
        grips.lazy.filter { $0.area.contains(point) }.min {
            hypot($0.center.x - point.x, $0.center.y - point.y)
                < hypot($1.center.x - point.x, $1.center.y - point.y)
        }
    }
}

final class CropBar: NSVisualEffectView {
    private var items: [NSView] = []
    private var caption: Tool?
    private var fullWidth: CGFloat = 0
    private var previousLimit: CGFloat = 0

    func configure(_ controls: [NSView]) {
        items = controls
        for control in items { addSubview(control) }
        caption = items.compactMap { $0 as? Tool }.first { $0.strong }
        fullWidth = items.reduce(CGFloat(7)) { $0 + (($1 as? Tool)?.intrinsicContentSize.width ?? 1) + 3 }
        arrange(width: fullWidth)
    }

    func arrange(width limit: CGFloat) {
        guard limit > 0 && previousLimit != limit else { return }
        previousLimit = limit
        let compact = limit < fullWidth
        if let caption, caption.title.isEmpty != compact {
            caption.title = compact ? "" : "复制截图"
            caption.imagePosition = compact ? .imageOnly : .imageLeading
            caption.style()
        }
        // Keep all commands accessible when a preview occupies a narrow pane.
        var x: CGFloat = 5
        var y: CGFloat = 5
        var width: CGFloat = 0
        for item in items {
            let tool = item as? Tool
            item.isHidden = compact && tool == nil
            if item.isHidden { continue }
            let size = tool?.intrinsicContentSize ?? CGSize(width: 1, height: 15)
            if x > 5 && x + size.width + 5 > limit {
                x = 5
                y += 31
            }
            item.frame = CGRect(
                x: x, y: floor(y + 14 - size.height / 2), width: size.width, height: size.height)
            x += size.width + 3
            width = max(width, x + 2)
        }
        frame.size = CGSize(width: width, height: y + 33)
    }
}
