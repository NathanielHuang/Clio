import AppKit
import PDFKit
import UniformTypeIdentifiers

let teal = adaptiveInk(0x415e52, 0xb1cebf)
let irisInk = adaptiveInk(0x685f83, 0xc5bcde)
let amberInk = adaptiveInk(0xb96031, 0xf2aa76)
func adaptiveInk(_ light: UInt32, _ dark: UInt32) -> NSColor {
    NSColor(name: nil) { appearance in
        let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        return NSColor(
            srgbRed: CGFloat((value >> 16) & 255) / 255, green: CGFloat((value >> 8) & 255) / 255,
            blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}
// Shared by the window, toolbars and both navigation rails. The same two
// neutrals are stops in the home gradient. Split headers use the selected document’s tint.
let headerTone = adaptiveInk(0xf6f6f5, 0x29292a)
let canvasTone = adaptiveInk(0xf0f0f1, 0x242426)
let dividerTone = adaptiveInk(0xdcdcde, 0x414144)
let sourceTone = adaptiveInk(0xfbfcfb, 0x212322)
let raisedTone = adaptiveInk(0xfcfcfb, 0x39393c)
let glyphTone = adaptiveInk(0x414b46, 0xdce3df)
let primaryInk = adaptiveInk(0x222d28, 0xeaf0eb)
let quietInk = adaptiveInk(0x606964, 0xb0b9b4)
let paperInk = NSColor(srgbRed: 0.12, green: 0.17, blue: 0.23, alpha: 1)
let fm = FileManager.default
func systemIcon(_ name: String, _ size: CGFloat = 15) -> NSImage? {
    NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
        .init(pointSize: size, weight: .regular))
}
func label(
    _ text: String, _ size: CGFloat = 13, _ weight: NSFont.Weight = .regular, _ color: NSColor = .labelColor
) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: size, weight: weight)
    l.textColor = color
    l.lineBreakMode = .byTruncatingTail
    l.setContentCompressionResistancePriority(.init(350), for: .horizontal)
    return l
}
class Surface: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var radius: CGFloat
    init(_ color: NSColor = .windowBackgroundColor, _ radius: CGFloat = 0) {
        self.color = color
        self.radius = radius
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        color.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

/// The pin shelf and tab strip have no system scrollbars. Apply each wheel
/// or momentum delta to their own clip, even just after resizing the viewport.
final class SingleAxisScrollView: NSScrollView {
    private let horizontal: Bool
    init(horizontal: Bool) {
        self.horizontal = horizontal
        super.init(frame: .zero)
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        hasHorizontalScroller = false
        hasVerticalScroller = false
    }
    required init?(coder: NSCoder) { fatalError() }

    override func scrollWheel(with event: NSEvent) {
        let clip = contentView
        var target = clip.bounds
        if horizontal {
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            let delta = abs(dx) >= abs(dy) ? dx : dy
            target.origin.x -= delta * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll)
        } else {
            // The shelf's document is flipped.
            target.origin.y -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : verticalLineScroll)
        }
        let origin = clip.constrainBoundsRect(target).origin
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        reflectScrolledClipView(clip)
    }
}

extension NSView {
    func fill(_ child: NSView, _ p: CGFloat = 0, below sibling: NSView? = nil) {
        if let sibling { addSubview(child, positioned: .below, relativeTo: sibling) }
        else { addSubview(child) }
        child.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            child.leftAnchor.constraint(equalTo: leftAnchor, constant: p),
            child.rightAnchor.constraint(equalTo: rightAnchor, constant: -p),
            child.topAnchor.constraint(equalTo: topAnchor, constant: p),
            child.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -p),
        ])
    }
    @discardableResult func wide(_ w: CGFloat) -> Self {
        widthAnchor.constraint(equalToConstant: w).isActive = true
        return self
    }
    @discardableResult func high(_ h: CGFloat) -> Self {
        heightAnchor.constraint(equalToConstant: h).isActive = true
        return self
    }
}
func spacer() -> NSView {
    let v = NSView()
    let c = v.widthAnchor.constraint(equalToConstant: 10000)
    c.priority = .init(1)
    c.isActive = true
    return v
}
func row(_ views: [NSView] = [], gap: CGFloat = 5) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .horizontal
    s.alignment = .centerY
    s.spacing = gap
    s.distribution = .fill
    s.detachesHiddenViews = true
    return s
}
func column(_ views: [NSView], gap: CGFloat = 0) -> NSStackView {
    let s = NSStackView(views: views)
    s.orientation = .vertical
    s.alignment = .width
    s.spacing = gap
    s.distribution = .fill
    s.detachesHiddenViews = true
    return s
}
func separator(_ vertical: Bool = false) -> NSView {
    let line = Surface(dividerTone)
    if vertical { return line.wide(1).high(15) }
    return line.high(1)
}
extension NSStackView {
    func replace(_ views: [NSView]) {
        for v in arrangedSubviews {
            removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        for v in views { addArrangedSubview(v) }
    }
}
func centerLabel(_ lbl: NSTextField, x: CGFloat, containerHeight: CGFloat, width: CGFloat) {
    let h = ceil(lbl.intrinsicContentSize.height)
    lbl.frame = CGRect(x: x, y: floor((containerHeight - h) / 2), width: width, height: h)
}
final class ToolCell: NSButtonCell {
    override var isHighlighted: Bool {
        didSet { (controlView as? Tool)?.style() }
    }
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let hasImage = image != nil
        let text = attributedTitle
        let hasText = text.length > 0 && !title.isEmpty
        guard hasImage || hasText else { return }
        let flipped = controlView.isFlipped
        let gap: CGFloat = hasImage && hasText ? 4.5 : 0
        let imgSize = image?.size ?? .zero
        let line: CTLine? = hasText ? CTLineCreateWithAttributedString(text) : nil
        var textAdv: CGFloat = 0
        var asc: CGFloat = 0
        var desc: CGFloat = 0
        if let line {
            textAdv = CGFloat(CTLineGetTypographicBounds(line, &asc, &desc, nil))
        }
        let maxContentW = max(
            1, alignment == .left || alignment == .right ? cellFrame.width - 16 : cellFrame.width - 8)
        let renderedTextW = min(textAdv, max(1, maxContentW - (hasImage ? imgSize.width + gap : 0)))
        let drawLine: CTLine?
        let drawTextW: CGFloat
        if let line {
            if textAdv > renderedTextW + 0.5, let font = text.attribute(.font, at: 0, effectiveRange: nil) {
                let ellipsis = NSAttributedString(
                    string: "…",
                    attributes: [
                        .font: font,
                        .foregroundColor: text.attribute(.foregroundColor, at: 0, effectiveRange: nil)
                            ?? NSColor.labelColor,
                    ])
                drawLine = CTLineCreateTruncatedLine(
                    line, Double(renderedTextW), .end, CTLineCreateWithAttributedString(ellipsis))
            } else {
                drawLine = line
            }
            if let drawLine {
                drawTextW = min(
                    renderedTextW, CGFloat(CTLineGetTypographicBounds(drawLine, nil, nil, nil)))
            } else {
                drawTextW = 0
            }
        } else {
            drawLine = nil
            drawTextW = 0
        }
        let showText = drawLine != nil
        let totalW = (hasImage ? imgSize.width : 0) + (hasImage && showText ? gap : 0) + (showText ? drawTextW : 0)
        let startX: CGFloat
        if alignment == .left {
            startX = cellFrame.minX + 8
        } else if alignment == .right {
            startX = cellFrame.maxX - 8 - totalW
        } else {
            startX = cellFrame.midX - totalW / 2
        }
        let imgX: CGFloat
        let textX: CGFloat
        if hasImage && showText && imagePosition == .imageTrailing {
            textX = startX
            imgX = startX + drawTextW + gap
        } else {
            imgX = startX
            textX = startX + (hasImage ? imgSize.width + gap : 0)
        }
        let scale = controlView.window?.backingScaleFactor ?? 1
        if let image {
            let rect = NSRect(
                x: (imgX * scale).rounded() / scale,
                y: ((cellFrame.midY - imgSize.height / 2) * scale).rounded() / scale,
                width: imgSize.width,
                height: imgSize.height)
            super.drawImage(image, withFrame: rect, in: controlView)
        }
        if let drawLine, let cg = NSGraphicsContext.current?.cgContext {
            let glyphBounds = CTLineGetBoundsWithOptions(drawLine, .useGlyphPathBounds)
            let commonBaseline =
                (controlView as? Tool)?.sharesBaseline == true
                || ((controlView as? Tool)?.usesCustomFont == true && !hasImage)
            let opticalCenter =
                !commonBaseline && glyphBounds.height > 0.5 ? glyphBounds.midY : (asc - desc) * 0.5
            cg.saveGState()
            cg.clip(to: cellFrame.insetBy(dx: 4, dy: 0))
            cg.textMatrix = flipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity
            let baselineY =
                flipped
                ? (cellFrame.midY + opticalCenter)
                : (cellFrame.midY - opticalCenter)
            cg.textPosition = CGPoint(
                x: (textX * scale).rounded() / scale, y: (baselineY * scale).rounded() / scale)
            CTLineDraw(drawLine, cg)
            cg.restoreGState()
        }
    }
}
class Tool: NSButton {
    override class var cellClass: AnyClass? {
        get { ToolCell.self }
        set {}
    }
    var handler: (() -> Void)?
    var chosen = false { didSet { style() } }
    var tint: NSColor? { didSet { style() } }
    var normal: NSColor = .clear { didSet { style() } }
    var strong = false {
        didSet {
            if !usesCustomFont {
                font = .systemFont(ofSize: 12.5, weight: strong ? .semibold : .medium)
            }
            style()
        }
    }
    var usesCustomFont = false
    var sharesBaseline = false
    var pillActive: Bool? = nil { didSet { style() } }
    // AppKit gives borderless buttons different alignment insets for each
    // SF Symbol. The editing strip already draws its own centered content.
    override var alignmentRectInsets: NSEdgeInsets {
        sharesBaseline ? NSEdgeInsetsZero : super.alignmentRectInsets
    }
    override var alignment: NSTextAlignment { didSet { style() } }
    override var isEnabled: Bool { didSet { style() } }
    override var isHighlighted: Bool { didSet { style() } }
    private var over = false
    private var tracking: NSTrackingArea?
    init(
        _ symbol: String, _ name: String = "", _ help: String = "", selected: Bool = false,
        _ run: @escaping () -> Void
    ) {
        super.init(frame: .zero)
        handler = run
        title = name
        font = .systemFont(ofSize: 12.5, weight: .medium)
        if !symbol.isEmpty {
            image = systemIcon(symbol, 14)
            imagePosition = name.isEmpty ? .imageOnly : .imageLeading
        }
        imageHugsTitle = true
        toolTip = help.isEmpty ? name : help
        setAccessibilityLabel(help.isEmpty ? name : help)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.cornerCurve = .continuous
        chosen = selected
        target = self
        action = #selector(fire)
        style()
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc func fire() { handler?() }
    override var intrinsicContentSize: NSSize {
        let w = (title as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 13)]).width
        let iconW = image.map { ceil($0.size.width) } ?? 0
        if image == nil {
            let minW: CGFloat = strong ? 52 : 28
            return NSSize(width: max(minW, ceil(w) + (strong ? 22 : 14)), height: 28)
        }
        if title.isEmpty { return NSSize(width: max(28, iconW + 12), height: 28) }
        return NSSize(width: max(strong ? 52 : 28, ceil(w) + iconW + 18), height: 28)
    }
    var trackingActivity: NSTrackingArea.Options { .activeInKeyWindow }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let old = tracking { removeTrackingArea(old) }
        let t = NSTrackingArea(
            rect: .zero, options: [trackingActivity, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        tracking = t
        addTrackingArea(t)
    }
    override func mouseEntered(with event: NSEvent) {
        over = true
        style()
    }
    override func mouseExited(with event: NSEvent) {
        over = false
        style()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        style()
    }
    func style() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let pillActive {
            let ink: NSColor =
                isEnabled
                ? (pillActive ? .labelColor : (over ? .labelColor : .secondaryLabelColor))
                : .disabledControlTextColor
            contentTintColor = ink
            let fill: NSColor
            if pillActive {
                fill = adaptiveInk(0xffffff, 0x474a4d)
            } else if isEnabled && isHighlighted {
                fill = NSColor.labelColor.withAlphaComponent(0.10)
            } else if over && isEnabled {
                fill = NSColor.labelColor.withAlphaComponent(0.05)
            } else {
                fill = .clear
            }
            effectiveAppearance.performAsCurrentDrawingAppearance {
                layer?.cornerRadius = 5.5
                layer?.backgroundColor = fill.cgColor
                layer?.borderWidth = pillActive ? 0.5 : 0
                layer?.borderColor =
                    pillActive
                    ? (isDark ? NSColor.white.withAlphaComponent(0.10) : NSColor.black.withAlphaComponent(0.08))
                        .cgColor
                    : nil
                layer?.shadowColor = NSColor.black.cgColor
                layer?.shadowOpacity = pillActive ? (isDark ? 0.25 : 0.08) : 0
                layer?.shadowRadius = pillActive ? 1.5 : 0
                layer?.shadowOffset = CGSize(width: 0, height: -0.5)
                layer?.masksToBounds = false
            }
            if !title.isEmpty {
                let style = NSMutableParagraphStyle()
                style.alignment = alignment
                style.lineBreakMode = .byTruncatingTail
                attributedTitle = NSAttributedString(
                    string: title,
                    attributes: [
                        .foregroundColor: ink,
                        .font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
                        .paragraphStyle: style,
                    ])
            }
            return
        }
        let ink: NSColor =
            isEnabled
            ? (strong ? NSColor.white : tint ?? (chosen ? teal : glyphTone)) : .disabledControlTextColor
        contentTintColor = ink
        let fill: NSColor
        let borderWidth: CGFloat
        let borderColor: CGColor?
        if strong && isEnabled {
            let base =
                isDark
                ? NSColor(srgbRed: 0.290, green: 0.435, blue: 0.376, alpha: 1)
                : NSColor(srgbRed: 0.231, green: 0.349, blue: 0.306, alpha: 1)
            fill = base.withAlphaComponent(isHighlighted ? 0.78 : over ? 0.90 : 1)
            borderWidth = 0.6
            borderColor =
                (isDark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.10))
                .cgColor
        } else if isEnabled && isHighlighted {
            fill = teal.withAlphaComponent(0.21)
            borderWidth = 0
            borderColor = nil
        } else if chosen {
            fill = teal.withAlphaComponent(over ? 0.175 : 0.105)
            borderWidth = 0
            borderColor = nil
        } else {
            fill = over && isEnabled ? NSColor.labelColor.withAlphaComponent(0.063) : normal
            borderWidth = 0
            borderColor = nil
        }
        layer?.cornerRadius = strong ? 7 : 6
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let layer, let previous = layer.backgroundColor, previous != fill.cgColor, window != nil,
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            {
                let fade = CABasicAnimation(keyPath: "backgroundColor")
                fade.fromValue = layer.presentation()?.backgroundColor ?? previous
                fade.duration = isHighlighted ? 0.045 : 0.12
                layer.add(fade, forKey: "hover")
            }
            layer?.backgroundColor = fill.cgColor
            layer?.borderWidth = borderWidth
            layer?.borderColor = borderColor
        }
        if !title.isEmpty {
            let style = NSMutableParagraphStyle()
            style.alignment = alignment
            style.lineBreakMode = .byTruncatingTail
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .foregroundColor: ink,
                    .font: font ?? NSFont.systemFont(ofSize: 12.5, weight: strong ? .semibold : .medium),
                    .paragraphStyle: style,
                ])
        }
    }
}
/// A real button with its own hit area, independent of the action underneath it.
final class CloseButton: NSButton {
    var handler: (() -> Void)?
    private let circle: Bool
    private var tracking: NSTrackingArea?
    private var hovering = false
    override var isHighlighted: Bool { didSet { needsDisplay = true } }
    init(_ help: String, circle: Bool = false) {
        self.circle = circle
        super.init(frame: .zero)
        title = ""
        toolTip = help
        setAccessibilityLabel(help)
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(performCloseAction)
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func performCloseAction() { handler?() }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let a = NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(a)
        tracking = a
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
    override func draw(_ rect: NSRect) {
        let area = bounds.insetBy(dx: 2, dy: 2)
        let shape =
            circle ? NSBezierPath(ovalIn: area) : NSBezierPath(roundedRect: area, xRadius: 5, yRadius: 5)
        if circle {
            adaptiveInk(0xfafbf9, 0x3b403d).setFill()
            shape.fill()
            NSColor.labelColor.withAlphaComponent(0.18).setStroke()
            shape.lineWidth = 0.7
            shape.stroke()
        }
        if hovering || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.19 : 0.09).setFill()
            shape.fill()
        }
        (hovering || isHighlighted ? NSColor.labelColor : NSColor.secondaryLabelColor).setStroke()
        let cross = NSBezierPath()
        let r: CGFloat = circle ? 3.2 : 3.6
        for dy in [-r, r] {
            cross.move(to: NSPoint(x: bounds.midX - r, y: bounds.midY - dy))
            cross.line(to: NSPoint(x: bounds.midX + r, y: bounds.midY + dy))
        }
        cross.lineCapStyle = .round
        cross.lineWidth = 1.35
        cross.stroke()
    }
}
final class Segment: NSSegmentedControl {
    var actionBlock: ((Int) -> Void)?
    convenience init(_ titles: [String], _ n: Int?, action: @escaping (Int) -> Void) {
        self.init(labels: titles, trackingMode: n == nil ? .selectAny : .selectOne, target: nil, action: nil)
        if let n, titles.indices.contains(n) {
            selectedSegment = n
        } else {
            for i in titles.indices { setSelected(false, forSegment: i) }
        }
        target = self
        self.action = #selector(go)
        actionBlock = action
        segmentStyle = .rounded
        font = .systemFont(ofSize: 12, weight: .medium)
        for i in titles.indices { setWidth(46, forSegment: i) }
    }
    @objc func go() {
        guard selectedSegment >= 0 else { return }
        actionBlock?(selectedSegment)
    }
}
final class WritingModeGroup: NSView {
    let writeButton: Tool
    let layoutButton: Tool
    private let divider = NSView()
    init(write: Tool, layout: Tool) {
        self.writeButton = write
        self.layoutButton = layout
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        divider.wantsLayer = true
        write.font = .systemFont(ofSize: 12, weight: .medium)
        layout.font = .systemFont(ofSize: 12, weight: .medium)
        addSubview(write)
        addSubview(divider)
        addSubview(layout)
        applyAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }
    private func applyAppearance() {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = adaptiveInk(0xebebea, 0x303234).cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor =
                (isDark ? NSColor.white.withAlphaComponent(0.08) : NSColor.black.withAlphaComponent(0.08))
                .cgColor
            divider.layer?.backgroundColor =
                NSColor.labelColor.withAlphaComponent(isDark ? 0.16 : 0.12).cgColor
        }
        writeButton.style()
        layoutButton.style()
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }
    private func buttonWidth(_ b: Tool) -> CGFloat {
        let titleW =
            b.title.isEmpty
            ? 0
            : ceil(
                (b.title as NSString).size(withAttributes: [
                    .font: b.font ?? NSFont.systemFont(ofSize: 12, weight: .medium)
                ]).width)
        let iconW = b.image.map { ceil($0.size.width) } ?? 0
        if b.title.isEmpty { return max(24, iconW + 10) }
        return max(44, titleW + iconW + (iconW > 0 ? 15 : 14))
    }
    override var intrinsicContentSize: NSSize {
        let leftW = buttonWidth(writeButton)
        let rightW = buttonWidth(layoutButton)
        return NSSize(width: leftW + 1 + rightW + 4, height: 24)
    }
    override func layout() {
        super.layout()
        let leftW = buttonWidth(writeButton)
        let rightW = max(24, bounds.width - leftW - 5)
        let h = max(1, bounds.height - 4)
        writeButton.frame = NSRect(x: 2, y: 2, width: leftW, height: h)
        divider.frame = NSRect(x: 2 + leftW, y: max(2, floor((bounds.height - 12) / 2)), width: 1, height: 12)
        layoutButton.frame = NSRect(x: 3 + leftW, y: 2, width: rightW, height: h)
        divider.isHidden = writeButton.pillActive == true || layoutButton.pillActive == true
    }
}
final class Choice: NSMenuItem, NSMenuItemValidation {
    var available: (() -> Bool)?
    func validateMenuItem(_ item: NSMenuItem) -> Bool { available?() ?? true }
    func when(_ block: @escaping () -> Bool) -> Choice {
        available = block
        return self
    }
    var run: (() -> Void)?
    init(
        _ title: String, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command,
        _ action: @escaping () -> Void
    ) {
        super.init(title: title, action: nil, keyEquivalent: key)
        keyEquivalentModifierMask = mask
        run = action
        target = self
        self.action = #selector(fire)
    }
    required init(coder: NSCoder) { fatalError() }
    @objc func fire() { run?() }
}
extension NSMenu {
    func presentBelow(_ button: NSView, trailing: Bool = false) {
        let x = trailing ? button.bounds.maxX - size.width : button.bounds.minX
        let y = button.isFlipped ? button.bounds.maxY + 5 : button.bounds.minY - 5
        popUp(positioning: nil, at: NSPoint(x: x, y: y), in: button)
    }
}
func popup(_ button: NSView, _ choices: [(String, () -> Void)]) {
    let m = NSMenu()
    for (name, f) in choices { m.addItem(name.isEmpty ? .separator() : Choice(name, "", .command, f)) }
    m.presentBelow(button)
}
func more(
    _ symbol: String = "ellipsis.circle", _ title: String = "更多", items: @escaping () -> [(String, () -> Void)]
) -> Tool {
    let b = Tool(symbol, "", title) {}
    b.handler = { [weak b] in if let b { popup(b, items()) } }
    return b
}
enum WindowLayout {
    static var visible: CGRect {
        (NSApp.keyWindow?.screen ?? NSApp.mainWindow?.screen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1024, height: 720)
    }
    static func fitted(_ frame: CGRect, in screen: CGRect) -> CGRect {
        let w = min(frame.width, screen.width)
        let h = min(frame.height, screen.height)
        return CGRect(
            x: min(max(frame.minX, screen.minX), screen.maxX - w),
            y: min(max(frame.minY, screen.minY), screen.maxY - h), width: w, height: h)
    }

    static func details(_ value: String, width: CGFloat, height: CGFloat) -> NSScrollView {
        let scroll = NSScrollView(frame: CGRect(x: 0, y: 0, width: width, height: height))
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        let text = NSTextView(frame: CGRect(origin: .zero, size: scroll.contentSize))
        text.isEditable = false
        text.isSelectable = true
        text.isHorizontallyResizable = false
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        text.textContainer?.widthTracksTextView = true
        text.textContainerInset = NSSize(width: 6, height: 6)
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.string = value
        scroll.documentView = text
        text.sizeToFit()
        return scroll
    }

    static func dialog(_ title: String, _ message: String, buttons: [String], visible: CGRect = visible)
        -> PromptDialog
    {
        PromptDialog(title, message, buttons: buttons, visible: visible)
    }
}
func alert(_ title: String, _ message: String = "") {
    WindowLayout.dialog(title, message, buttons: ["好"]).runModal()
}
@discardableResult func confirm(_ title: String, _ message: String, buttons: [String]) -> Int {
    WindowLayout.dialog(title, message, buttons: buttons).runModal()
}
func ask(
    _ title: String, _ value: String = "", _ placeholder: String = "", secret: Bool = false,
    action: String = "确定",
    valid: @escaping (String) -> Bool = { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
) -> String? {
    let field: NSTextField = secret ? NSSecureTextField() : NSTextField()
    field.stringValue = value
    field.placeholderString = placeholder
    let dialog = PromptDialog(
        title, "", buttons: [action, "取消"], visible: WindowLayout.visible, field: field, valid: valid)
    return dialog.runModal() == 0 ? field.stringValue : nil
}
func chooseSave(_ name: String, folder: URL? = nil, pdfOnly: Bool = false) -> URL? {
    let p = NSSavePanel()
    if pdfOnly { p.allowedContentTypes = [.pdf] }
    p.nameFieldStringValue = name
    p.directoryURL = folder
    p.canCreateDirectories = true
    return p.runModal() == .OK ? p.url : nil
}
func later(_ delay: Double, _ body: @escaping () -> Void) {
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: body)
}
extension URL {
    var folder: URL { deletingLastPathComponent() }
    var ext: String { pathExtension.lowercased() }
    var name: String { lastPathComponent }
    var stem: String { deletingPathExtension().lastPathComponent }
    var modified: Date? { (try? fm.attributesOfItem(atPath: path)[.modificationDate]) as? Date }
    var normalized: URL { standardizedFileURL.resolvingSymlinksInPath() }
}
func json(_ v: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]) else {
        return "null"
    }
    return String(decoding: data, as: UTF8.self)
}
func pretty(_ e: Error) { alert("操作未完成", e.localizedDescription) }

final class EdgeHandle: NSView {
    enum Axis { case horizontal, vertical }
    let axis: Axis
    var onBegin: (() -> Void)?
    var onDrag: ((CGFloat) -> Void)?
    var onEnd: (() -> Void)?
    var cursor: NSCursor {
        switch axis {
        case .vertical: .resizeLeftRight
        case .horizontal: .resizeUpDown
        }
    }
    private var hovering = false
    private var startPoint: CGPoint?
    private var tracking: NSTrackingArea?

    override var isHidden: Bool {
        didSet {
            if isHidden {
                hovering = false
                if startPoint != nil {
                    startPoint = nil
                    NSCursor.pop()
                }
            }
        }
    }

    init(_ axis: Axis) {
        self.axis = axis
        super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp, .inVisibleRect],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    private func trackEdge() {
        if !hovering {
            hovering = true
            needsDisplay = true
        }
        cursor.set()
    }
    override func cursorUpdate(with event: NSEvent) { trackEdge() }
    override func mouseMoved(with event: NSEvent) { trackEdge() }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
        cursor.set()
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
    override func mouseDown(with event: NSEvent) {
        startPoint = event.locationInWindow
        cursor.push()
        needsDisplay = true
        onBegin?()
    }
    override func mouseDragged(with event: NSEvent) {
        guard let start = startPoint else { return }
        let now = event.locationInWindow
        let dx = now.x - start.x
        let dy = now.y - start.y
        cursor.set()
        onDrag?(axis == .vertical ? dx : dy)
    }
    override func mouseUp(with event: NSEvent) {
        if startPoint != nil {
            startPoint = nil
            NSCursor.pop()
        }
        hovering = bounds.contains(convert(event.locationInWindow, from: nil))
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        onEnd?()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard hovering || startPoint != nil else { return }
        irisInk.withAlphaComponent(startPoint != nil ? 0.94 : 0.76).set()
        switch axis {
        case .vertical:
            NSRect(x: floor(bounds.midX - 0.75), y: 0, width: 1.5, height: bounds.height).fill()
        case .horizontal:
            NSRect(x: 0, y: floor(bounds.midY - 0.75), width: bounds.width, height: 1.5).fill()
        }
    }
}
