import AppKit

/// A temporary, click-through copy of a departing record. The real buttons are
/// removed immediately, so a second click always targets the current history.
final class PaperMist: NSView {
    static let duration = 1.34
    static let reflowDelay = 1.04
    private static let paperDuration = 0.96
    private static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    func stop() {
        for group in layer?.sublayers ?? [] { group.removeFromSuperlayer() }
    }

    func location(of item: NSView) -> CGPoint {
        var point = convert(item.bounds, from: item).origin
        if let layer = item.layer, layer.animation(forKey: "closeGap") != nil,
            let current = layer.presentation()?.transform
        {
            point.x += current.m41
            point.y += current.m42
        }
        return point
    }

    func dissolve(_ item: NSView, page: CGRect) {
        let frame = CGRect(origin: location(of: item), size: item.bounds.size)
        guard window != nil, bounds.intersects(frame), let layer,
            let rep = item.bitmapImageRepForCachingDisplay(in: item.bounds)
        else { return }
        item.cacheDisplay(in: item.bounds, to: rep)
        guard let snapshot = rep.cgImage else { return }
        let reduced = Self.reduced
        let duration = reduced ? 0.16 : Self.duration
        let group = CALayer()
        group.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock { [weak group] in group?.removeFromSuperlayer() }
        layer.addSublayer(group)

        // Two small, differently diffused impressions of the actual ink drift
        // behind the paper. They never require reopening or rendering the file.
        let pixels = CGAffineTransform(
            scaleX: CGFloat(snapshot.width) / frame.width, y: CGFloat(snapshot.height) / frame.height)
        if !reduced, let cg = snapshot.cropping(to: page.insetBy(dx: 1, dy: 1).applying(pixels)) {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rect = page.offsetBy(dx: frame.minX, dy: frame.minY)
            for soft in [true, false] {
                let width = Int(page.width * (soft ? 0.12 : 0.72))
                guard let ink = Self.impression(cg, width: width, dark: dark, soft: soft) else { continue }
                let veil = CALayer()
                veil.frame = rect
                veil.contents = ink
                group.addSublayer(veil)
                let distance = min(1, page.width / 120)
                let end = CATransform3DMakeTranslation(
                    (soft ? 19 : 9) * distance, (soft ? -22 : -12) * distance, 0)
                let scale: CGFloat = soft ? 1.18 : 1.07
                Self.animate(
                    veil, "transform",
                    [
                        NSValue(caTransform3D: CATransform3DIdentity),
                        NSValue(caTransform3D: CATransform3DScale(end, scale, scale, 1)),
                    ], duration)
                Self.animate(veil, "opacity", [0.0, 0.44, 0.88, 0.60, 0.24, 0.0], duration)
                veil.opacity = 0
            }
        }

        let paper = CALayer()
        paper.frame = frame
        paper.contents = snapshot
        group.addSublayer(paper)
        if !reduced {
            let mask = CALayer()
            mask.frame = paper.bounds
            mask.contents = Self.edging.last
            paper.mask = mask
            let dissolve = CAKeyframeAnimation(keyPath: "contents")
            dissolve.values = Self.edging
            dissolve.duration = Self.paperDuration
            dissolve.calculationMode = .discrete
            mask.add(dissolve, forKey: "dissolve")
            Self.animate(paper, "transform.scale", [1.0, 0.98, 0.97], Self.paperDuration)
        }
        Self.animate(
            paper, "opacity", [1.0, reduced ? 0.5 : 0.8, 0.0], reduced ? duration : Self.paperDuration)
        paper.opacity = 0
        if !reduced {
            let rect = page.offsetBy(dx: frame.minX, dy: frame.minY)
            Self.scatter(in: rect, on: group)
        }
        CATransaction.commit()
    }

    // A single field drives both the receding paper and the release of
    // flecks. Reuse the same small bitmap sequence across all visible covers.
    private static func edge(_ x: Double, _ y: Double) -> Double {
        let curl = sin(16 * y + 3 * cos(9 * x)) + 0.6 * cos(24 * x + 12 * y)
        let grain = 0.026 * sin(81 * x - 35 * y + 5 * curl)
        return 0.19 + 0.33 * (1 - x) + 0.29 * y + 0.068 * curl + grain
    }
    private static let dust: [CGImage] = {
        let w = 204, h = 264
        guard let context = bitmap(w, h) else { return [] }
        var seed: UInt32 = 1847
        func unit() -> Double {
            seed = seed &* 1664525 &+ 1013904223
            return Double(seed >> 8) / 16777216
        }
        struct Particle {
            let x, y, start, life, dx, dy, radius, strength, curl: Double
        }
        var dots = [Particle]()
        for _ in 0..<710 {
            let x = unit(), y = unit()
            let birth = max(0, min(0.60, edge(x, y) * 0.63 - 0.06 + 0.10 * unit()))
            let life = min(1 - birth, 0.27 + unit() * 0.28)
            dots.append(
                Particle(
                    x: 18 + x * 154, y: 34 + y * 212, start: birth, life: life,
                    dx: 4 + unit() * 21, dy: 9 + unit() * 30, radius: 0.48 + pow(unit(), 3) * 1.12,
                    strength: 0.23 + unit() * 0.56, curl: 3 + unit() * 9))
        }
        return (0...60).compactMap { step in
            context.clear(CGRect(x: 0, y: 0, width: w, height: h))
            let t = Double(step) / 60
            for p in dots {
                let a = (t - p.start) / p.life
                guard a > 0 && a < 1 else { continue }
                let wave = sin(a * .pi)
                let r = p.radius * (1 - a * 0.55)
                let x = p.x + a * p.dx + wave * p.curl * sin(p.y / 21 + a * 2)
                let y = p.y - a * p.dy + wave * 3 * cos(p.x / 12)
                context.setFillColor(gray: 1, alpha: p.strength * wave * (1 - a * 0.32))
                context.fillEllipse(in: CGRect(x: x - r, y: Double(h) - y - r, width: 2 * r, height: 2 * r))
            }
            return context.makeImage()
        }
    }()

    private static func scatter(in frame: CGRect, on group: CALayer) {
        let dustLayer = CALayer()
        dustLayer.name = "Ink flecks"
        let sx = frame.width / 154, sy = frame.height / 212
        dustLayer.frame = CGRect(
            x: frame.minX - 18 * sx, y: frame.minY - 34 * sy, width: 204 * sx, height: 264 * sy)
        let gradient = CAGradientLayer()
        gradient.frame = dustLayer.bounds
        gradient.colors = [irisInk.cgColor, quietInk.cgColor, teal.cgColor]
        gradient.startPoint = CGPoint(x: 1, y: 0)
        gradient.endPoint = CGPoint(x: 0, y: 1)
        let mask = CALayer()
        mask.frame = gradient.bounds
        mask.contents = dust.last
        gradient.mask = mask
        dustLayer.addSublayer(gradient)
        group.addSublayer(dustLayer)
        let movement = CAKeyframeAnimation(keyPath: "contents")
        movement.values = dust
        movement.calculationMode = .discrete
        movement.duration = duration
        mask.add(movement, forKey: "drift")
    }

    private static let edging: [CGImage] = {
        let n = 120
        let field = (0..<(n * n)).map { i -> Double in
            edge(Double(i % n) / Double(n), Double(i / n) / Double(n))
        }
        guard let context = bitmap(n, n), let data = context.data else { return [] }
        let pixels = data.bindMemory(to: UInt32.self, capacity: n * n)
        return (0...50).compactMap { step in
            let time = Double(step) / 50
            for i in field.indices {
                let k = min(1, max(0, 0.5 + (field[i] - time) * 3.1))
                pixels[i] = UInt32(255 * k * k * (3 - 2 * k)) << 24
            }
            return context.makeImage()
        }
    }()

    private static func bitmap(_ width: Int, _ height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }

    private static func impression(_ source: CGImage, width: Int, dark: Bool, soft: Bool) -> CGImage? {
        let height = Int(CGFloat(width) * 1.38)
        guard let context = bitmap(width, height), let data = context.data else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
        let rgba = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let tone = dark ? (220, 218, 230) : (75, 76, 88)
        for i in stride(from: 0, to: width * height * 4, by: 4) {
            let density = 255 - (Int(rgba[i]) + 2 * Int(rgba[i + 1]) + Int(rgba[i + 2])) / 4
            let alpha = min(soft ? 56 : 190, density * (soft ? 2 : 1))
            rgba[i] = UInt8(tone.0 * alpha / 255)
            rgba[i + 1] = UInt8(tone.1 * alpha / 255)
            rgba[i + 2] = UInt8(tone.2 * alpha / 255)
            rgba[i + 3] = UInt8(alpha)
        }
        return context.makeImage()
    }

    private static func animate(_ layer: CALayer, _ property: String, _ values: [Any], _ duration: Double) {
        let animation = CAKeyframeAnimation(keyPath: property)
        animation.values = values
        animation.duration = duration
        layer.add(animation, forKey: property)
    }

    static func appear(_ view: NSView) {
        guard let layer = view.layer else { return }
        animate(layer, "opacity", [0.0, 1.0], 0.16)
    }

    func revealEmpty(_ view: NSView) {
        guard let layer = view.layer else { return }
        if Self.reduced {
            Self.appear(view)
        } else {
            Self.animate(layer, "opacity", [0.0, 0.0, 0.0, 0.0, 1.0], Self.duration)
        }
    }

    func closeGap(from previous: CGPoint, item: NSView, button: NSView, gallery: Bool) {
        guard !Self.reduced else { return }
        let frame = convert(item.bounds, from: item)
        let dx = previous.x - frame.midX
        let dy = previous.y - frame.minY
        guard frame.intersects(bounds), abs(dx) + abs(dy) > 0.5 else { return }
        for view in [item, button] {
            // A thumbnail wrapping to the row above must not fly across its neighbors.
            if (gallery && abs(dy) > 1) || abs(dy) > item.frame.height * 1.5 {
                if let layer = view.layer {
                    let move = CAKeyframeAnimation(keyPath: "transform")
                    let old = NSValue(caTransform3D: CATransform3DMakeTranslation(dx, dy, 0))
                    let new = NSValue(caTransform3D: CATransform3DIdentity)
                    move.values = [old, old, new, new, new]
                    move.duration = 0.50
                    move.calculationMode = .discrete
                    layer.add(move, forKey: "closeGap")
                    Self.animate(layer, "opacity", [1.0, 0.0, 0.0, 0.46, 1.0], 0.50)
                }
                continue
            }
            let shift = CABasicAnimation(keyPath: "transform")
            shift.fromValue = NSValue(caTransform3D: CATransform3DMakeTranslation(dx, dy, 0))
            shift.toValue = NSValue(caTransform3D: CATransform3DIdentity)
            shift.duration = gallery ? 0.50 : 0.39
            shift.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0, 0.20, 1)
            view.layer?.add(shift, forKey: "closeGap")
        }
    }
}
