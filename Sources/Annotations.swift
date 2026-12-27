import AppKit
import PDFKit

enum AnnotationPalette {
    struct Swatch {
        let name: String
        let fill: NSColor
        let chip: NSColor
        let ink: NSColor
        let border: NSColor
    }

    static let swatches: [Swatch] = [
        Swatch(
            name: "暖砂",
            fill: NSColor(srgbRed: 0xF6 / 255.0, green: 0xED / 255.0, blue: 0xBD / 255.0, alpha: 1),
            chip: NSColor(srgbRed: 0xEF / 255.0, green: 0xE2 / 255.0, blue: 0xA3 / 255.0, alpha: 1),
            ink: NSColor(srgbRed: 0xA6 / 255.0, green: 0x8B / 255.0, blue: 0x46 / 255.0, alpha: 1),
            border: NSColor(srgbRed: 0xD4 / 255.0, green: 0xC3 / 255.0, blue: 0x7A / 255.0, alpha: 1)),
        Swatch(
            name: "雾苔",
            fill: NSColor(srgbRed: 0xD7 / 255.0, green: 0xEB / 255.0, blue: 0xDD / 255.0, alpha: 1),
            chip: NSColor(srgbRed: 0xC1 / 255.0, green: 0xDF / 255.0, blue: 0xCA / 255.0, alpha: 1),
            ink: NSColor(srgbRed: 0x56 / 255.0, green: 0x7D / 255.0, blue: 0x64 / 255.0, alpha: 1),
            border: NSColor(srgbRed: 0x9A / 255.0, green: 0xC0 / 255.0, blue: 0xA6 / 255.0, alpha: 1)),
        Swatch(
            name: "岚蓝",
            fill: NSColor(srgbRed: 0xD7 / 255.0, green: 0xE7 / 255.0, blue: 0xF4 / 255.0, alpha: 1),
            chip: NSColor(srgbRed: 0xC0 / 255.0, green: 0xD8 / 255.0, blue: 0xEC / 255.0, alpha: 1),
            ink: NSColor(srgbRed: 0x52 / 255.0, green: 0x76 / 255.0, blue: 0x94 / 255.0, alpha: 1),
            border: NSColor(srgbRed: 0x98 / 255.0, green: 0xB7 / 255.0, blue: 0xD1 / 255.0, alpha: 1)),
        Swatch(
            name: "淡紫",
            fill: NSColor(srgbRed: 0xE5 / 255.0, green: 0xDD / 255.0, blue: 0xF2 / 255.0, alpha: 1),
            chip: NSColor(srgbRed: 0xD4 / 255.0, green: 0xC7 / 255.0, blue: 0xEA / 255.0, alpha: 1),
            ink: NSColor(srgbRed: 0x75 / 255.0, green: 0x64 / 255.0, blue: 0x94 / 255.0, alpha: 1),
            border: NSColor(srgbRed: 0xB0 / 255.0, green: 0xA0 / 255.0, blue: 0xCB / 255.0, alpha: 1)),
        Swatch(
            name: "浅桃",
            fill: NSColor(srgbRed: 0xF4 / 255.0, green: 0xDD / 255.0, blue: 0xD9 / 255.0, alpha: 1),
            chip: NSColor(srgbRed: 0xEA / 255.0, green: 0xC7 / 255.0, blue: 0xC1 / 255.0, alpha: 1),
            ink: NSColor(srgbRed: 0xB0 / 255.0, green: 0x66 / 255.0, blue: 0x5D / 255.0, alpha: 1),
            border: NSColor(srgbRed: 0xCE / 255.0, green: 0xA1 / 255.0, blue: 0x99 / 255.0, alpha: 1)),
    ]

    static var lastHighlightIndex = 0
    static var lastLineIndex = 4
    static var lastNoteIndex = 0

    static func color(for subtype: PDFAnnotationSubtype, index: Int) -> NSColor {
        let clamped = max(0, min(swatches.count - 1, index))
        return subtype == .highlight ? swatches[clamped].fill : swatches[clamped].ink
    }

    static func defaultColor(for subtype: PDFAnnotationSubtype) -> NSColor {
        switch subtype {
        case .highlight: return swatches[lastHighlightIndex].fill
        case .text: return swatches[lastNoteIndex].ink
        default: return swatches[lastLineIndex].ink
        }
    }

    static func swatch(for color: NSColor) -> Swatch {
        swatches[closestIndex(for: color)]
    }

    static func closestIndex(for color: NSColor) -> Int {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        var best = 0
        var bestDist = CGFloat.greatestFiniteMagnitude
        for (i, swatch) in swatches.enumerated() {
            for candidate in [swatch.fill, swatch.chip, swatch.ink] {
                guard let s = candidate.usingColorSpace(.sRGB) else { continue }
                let dr = c.redComponent - s.redComponent
                let dg = c.greenComponent - s.greenComponent
                let db = c.blueComponent - s.blueComponent
                let dist = dr * dr + dg * dg + db * db
                if dist < bestDist {
                    bestDist = dist
                    best = i
                }
            }
        }
        return best
    }

    static func isMarkupType(_ raw: String?) -> Bool {
        let clean = (raw ?? "").replacingOccurrences(of: "/", with: "")
        return ["Highlight", "Underline", "StrikeOut", "Squiggly"].contains(clean)
    }

    static func isEditableType(_ raw: String?) -> Bool {
        let clean = (raw ?? "").replacingOccurrences(of: "/", with: "")
        return isMarkupType(clean) || clean == "Text"
    }

    static func hitTestAnnotation(on page: PDFPage, at point: CGPoint) -> PDFAnnotation? {
        for mark in page.annotations.reversed() {
            let type = (mark.type ?? "").replacingOccurrences(of: "/", with: "")
            guard isEditableType(type) else { continue }
            if type == "Text" {
                if mark.bounds.insetBy(dx: -4, dy: -4).contains(point) { return mark }
                continue
            }
            if let quads = mark.quadrilateralPoints, quads.count >= 4 {
                let origin = mark.bounds.origin
                var idx = 0
                while idx + 3 < quads.count {
                    let pts = (0..<4).map {
                        CGPoint(
                            x: origin.x + quads[idx + $0].pointValue.x,
                            y: origin.y + quads[idx + $0].pointValue.y)
                    }
                    let xs = pts.map(\.x)
                    let ys = pts.map(\.y)
                    if let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max(),
                        CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                            .insetBy(dx: -2, dy: -2).contains(point)
                    {
                        return mark
                    }
                    idx += 4
                }
            } else if mark.bounds.insetBy(dx: -2, dy: -2).contains(point) {
                return mark
            }
        }
        return nil
    }
}

final class ColorSwatchButton: NSButton {
    let swatchIndex: Int
    var handler: ((Int) -> Void)?
    var chosen = false { didSet { needsDisplay = true } }
    private var hovering = false
    private var tracking: NSTrackingArea?

    init(index: Int, tooltip: String = "", action: @escaping (Int) -> Void) {
        self.swatchIndex = max(0, min(AnnotationPalette.swatches.count - 1, index))
        self.handler = action
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        toolTip = tooltip.isEmpty ? AnnotationPalette.swatches[swatchIndex].name : tooltip
        setAccessibilityLabel(toolTip ?? "")
        target = self
        self.action = #selector(fire)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc private func fire() { handler?(swatchIndex) }
    override var intrinsicContentSize: NSSize { NSSize(width: 22, height: 22) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect], owner: self,
            userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) {
        hovering = true
        needsDisplay = true
    }
    override func mouseExited(with event: NSEvent) {
        hovering = false
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        let swatch = AnnotationPalette.swatches[swatchIndex]
        if chosen || hovering {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1.5, dy: 1.5))
            (chosen ? swatch.ink.withAlphaComponent(0.75) : NSColor.labelColor.withAlphaComponent(0.22))
                .setStroke()
            ring.lineWidth = chosen ? 1.4 : 1.0
            ring.stroke()
        }
        let dot = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
        swatch.chip.setFill()
        dot.fill()
        swatch.border.withAlphaComponent(0.85).setStroke()
        dot.lineWidth = 0.75
        dot.stroke()
    }
}

/// Minimal margin badge replacing PDFKit's default yellow sticky-note icon/popup.
final class ClioNoteAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        if let page { context.concatenate(page.transform(for: box)) }
        let side = min(14, max(10, min(bounds.width, bounds.height)))
        let badge = CGRect(
            x: bounds.midX - side / 2,
            y: bounds.midY - side / 2,
            width: side,
            height: side)
        let accent = color.usingColorSpace(.sRGB) ?? AnnotationPalette.swatches[0].ink
        let fill = accent.blended(withFraction: 0.72, of: .white) ?? accent.withAlphaComponent(0.25)
        let path = CGPath(roundedRect: badge, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
        context.setFillColor(fill.cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(accent.withAlphaComponent(0.85).cgColor)
        context.setLineWidth(0.95)
        context.addPath(path)
        context.strokePath()

        context.setStrokeColor(accent.withAlphaComponent(0.72).cgColor)
        context.setLineWidth(0.9)
        context.setLineCap(.round)
        let lineInset = side * 0.25
        let yTop = badge.midY + side * 0.14
        let yBot = badge.midY - side * 0.14
        context.move(to: CGPoint(x: badge.minX + lineInset, y: yTop))
        context.addLine(to: CGPoint(x: badge.maxX - lineInset, y: yTop))
        context.move(to: CGPoint(x: badge.minX + lineInset, y: yBot))
        context.addLine(to: CGPoint(x: badge.maxX - lineInset * 1.4, y: yBot))
        context.strokePath()
        context.restoreGState()
    }
}

private final class NoteEditorTextView: NSTextView {
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?
    var placeholder = "添加批注…"

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font ?? .systemFont(ofSize: 12.5),
                .foregroundColor: NSColor.placeholderTextColor,
            ]
            (placeholder as NSString).draw(
                at: NSPoint(x: textContainerInset.width + 2, y: textContainerInset.height), withAttributes: attrs)
        }
    }
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText() {
            if event.keyCode == 53 {
                onCancel?()
                return
            }
            if (event.keyCode == 36 || event.keyCode == 76) && event.modifierFlags.contains(.command) {
                onCommit?()
                return
            }
        }
        super.keyDown(with: event)
    }
}

final class AnnotationEditor: Surface, NSTextViewDelegate {
    let handle = CardDragHandle()
    private let textUndo = UndoManager()
    private var dragStart = CGPoint.zero
    private let isMarkup: Bool
    private var swatches = [ColorSwatchButton]()
    private var styleButtons = [(PDFAnnotationSubtype, Tool)]()
    private let noteView = NoteEditorTextView()
    private var lastSentContents: String
    private var currentColor: NSColor
    private var currentSubtype: PDFAnnotationSubtype
    private var deleted = false
    var hasPendingChanges: Bool { !deleted && !SourceFile.same(lastSentContents, noteView.string) }
    var pendingText: String? { hasPendingChanges ? noteView.string : nil }
    var onDraft: (() -> Void)?
    var onUpdate: ((NSColor, PDFAnnotationSubtype, String) -> Void)?
    var onDelete: (() -> Void)?
    var onClose: (() -> Void)?

    init(_ mark: PDFAnnotation) {
        let rawType = (mark.type ?? "").replacingOccurrences(of: "/", with: "")
        self.isMarkup = AnnotationPalette.isMarkupType(rawType)
        self.currentSubtype =
            rawType == "Underline"
            ? .underline
            : rawType == "StrikeOut"
                ? .strikeOut
                : rawType == "Squiggly"
                    ? PDFAnnotationSubtype(rawValue: "/Squiggly")
                    : rawType == "Text" ? .text : .highlight
        self.currentColor = mark.color
        self.lastSentContents = mark.contents ?? ""
        super.init(adaptiveInk(0xfafaf9, 0x2c2c2f), 12)

        let width: CGFloat = isMarkup ? 296 : 244
        let height: CGFloat = 132
        frame = NSRect(x: 0, y: 0, width: width, height: height)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowRadius = 12
        layer?.shadowOpacity = 0.18
        layer?.shadowOffset = CGSize(width: 0, height: -3)
        handle.frame = CGRect(x: 0, y: height - 40, width: width, height: 40)
        handle.toolTip = "拖动批注小窗"
        handle.onBeginDrag = { [weak self] in
            guard let self else { return }
            self.dragStart = self.frame.origin
        }
        handle.onDrag = { [weak self] dx, dy in
            guard let self else { return }
            self.move(to: CGPoint(x: self.dragStart.x + dx, y: self.dragStart.y + dy))
            (self.superview as? Reader)?.annotationOrigin = self.frame.origin
        }
        addSubview(handle)

        let selectedIdx = AnnotationPalette.closestIndex(for: currentColor)
        var x: CGFloat = 29
        for i in AnnotationPalette.swatches.indices {
            let btn = ColorSwatchButton(index: i) { [weak self] idx in
                self?.chooseSwatch(idx)
            }
            btn.chosen = i == selectedIdx
            btn.frame = NSRect(x: x, y: height - 31, width: 22, height: 22)
            addSubview(btn)
            swatches.append(btn)
            x += 23
        }

        if isMarkup {
            let rule = Surface(dividerTone)
            rule.frame = NSRect(x: x + 3, y: height - 28, width: 1, height: 16)
            addSubview(rule)
            x += 9
            let modes: [(PDFAnnotationSubtype, String, String)] = [
                (.highlight, "highlighter", "高亮"),
                (.underline, "underline", "下划线"),
                (.strikeOut, "strikethrough", "删除线"),
            ]
            for (subtype, symbol, title) in modes {
                let tool = Tool(symbol, "", title, selected: currentSubtype == subtype) { [weak self] in
                    self?.chooseSubtype(subtype)
                }
                tool.image = systemIcon(symbol, 12.5)
                tool.frame = NSRect(x: x, y: height - 33, width: 26, height: 26)
                addSubview(tool)
                styleButtons.append((subtype, tool))
                x += 27
            }
        }

        let trash = Tool("trash", "", "删除批注") { [weak self] in
            guard let self else { return }
            self.deleted = true
            self.onDelete?()
            self.onClose?()
        }
        trash.image = systemIcon("trash", 12.5)
        trash.tint = adaptiveInk(0xa34338, 0xe89b91)
        trash.frame = NSRect(x: width - 59, y: height - 33, width: 26, height: 26)
        addSubview(trash)
        let close = CloseButton("完成批注")
        close.frame = CGRect(x: width - 31, y: height - 31, width: 22, height: 22)
        close.handler = { [weak self] in self?.onClose?() }
        addSubview(close)

        let line = Surface(dividerTone)
        line.frame = NSRect(x: 10, y: height - 40, width: width - 20, height: 1)
        addSubview(line)

        let fieldHost = Surface(adaptiveInk(0xffffff, 0x222225), 7)
        fieldHost.wantsLayer = true
        fieldHost.layer?.cornerRadius = 7
        fieldHost.layer?.borderWidth = 0.75
        fieldHost.layer?.borderColor = dividerTone.cgColor
        fieldHost.frame = NSRect(x: 10, y: 10, width: width - 20, height: height - 58)

        let scroll = NSScrollView(frame: fieldHost.bounds.insetBy(dx: 1, dy: 1))
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        noteView.frame = CGRect(origin: .zero, size: scroll.contentSize)
        noteView.isEditable = true
        noteView.allowsUndo = true
        noteView.isSelectable = true
        noteView.isRichText = false
        noteView.drawsBackground = false
        noteView.font = .systemFont(ofSize: 12.5)
        noteView.textColor = .labelColor
        noteView.insertionPointColor = teal
        noteView.textContainerInset = NSSize(width: 6, height: 6)
        noteView.textContainer?.widthTracksTextView = true
        noteView.textContainer?.lineFragmentPadding = 0
        noteView.isHorizontallyResizable = false
        noteView.isVerticallyResizable = true
        noteView.autoresizingMask = [.width]
        noteView.string = lastSentContents
        noteView.delegate = self
        noteView.setAccessibilityLabel("批注内容")
        noteView.onCommit = { [weak self] in
            self?.commitContents()
            self?.onClose?()
        }
        noteView.onCancel = { [weak self] in
            self?.onClose?()
        }
        scroll.documentView = noteView
        fieldHost.addSubview(scroll)
        addSubview(fieldHost)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let edge = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        NSColor.labelColor.withAlphaComponent(0.13).setStroke()
        edge.stroke()
        quietInk.withAlphaComponent(0.55).setFill()
        for x in [13, 18] {
            for y in [14, 19, 24] {
                NSBezierPath(ovalIn: CGRect(x: CGFloat(x), y: bounds.maxY - CGFloat(y) - 2, width: 2, height: 2)).fill()
            }
        }
    }

    // Keep the note's editing history separate from the PDF's revisions.
    func undoManager(for view: NSTextView) -> UndoManager? { textUndo }

    private func move(to point: CGPoint) {
        guard let host = superview else { return }
        let area = host.bounds.insetBy(dx: 6, dy: 6)
        let next = WindowLayout.fitted(CGRect(origin: point, size: frame.size), in: area).origin
        if next != frame.origin { setFrameOrigin(next) }
    }
    func constrainPosition() { move(to: frame.origin) }

    func place(in reader: Reader, near anchor: CGRect, paper: CGRect) {
        let area = reader.convert(reader.pdf.bounds, from: reader.pdf).insetBy(dx: 6, dy: 6)
        let pins = reader.pins.isHidden ? CGRect.null : reader.convert(reader.pins.bounds, from: reader.pins)
        let w = bounds.width, h = bounds.height
        let x = anchor.midX - w / 2, y = anchor.midY - h / 2
        let below = anchor.minY - h - 12, above = anchor.maxY + 12
        var options = [CGRect]()
        func candidate(_ x: CGFloat, _ y: CGFloat) {
            options.append(WindowLayout.fitted(CGRect(x: x.rounded(), y: y.rounded(), width: w, height: h), in: area))
        }
        if let last = reader.annotationOrigin { candidate(last.x, last.y) }
        // Prefer unused page margins. Otherwise leave the annotated line
        // readable, especially for a note on the right edge of the sheet.
        if area.maxX - paper.maxX >= w + 10 { candidate(paper.maxX + 10, y) }
        if paper.minX - area.minX >= w + 10 { candidate(paper.minX - w - 10, y) }
        candidate(x, below)
        candidate(x, above)
        candidate(anchor.minX - w - 12, y)
        candidate(anchor.maxX + 12, y)
        let target = options.first { !$0.intersects(anchor) && !$0.intersects(pins) }
            ?? options.first { !$0.intersects(anchor) } ?? options[0]
        move(to: target.origin)
    }

    func focusNote() {
        window?.makeFirstResponder(noteView)
        let end = (noteView.string as NSString).length
        noteView.setSelectedRange(NSRange(location: end, length: 0))
    }

    func textDidChange(_ notification: Notification) {
        noteView.needsDisplay = true
        onDraft?()
    }

    private func chooseSwatch(_ index: Int) {
        for (i, btn) in swatches.enumerated() { btn.chosen = i == index }
        let color = AnnotationPalette.color(for: currentSubtype, index: index)
        if currentSubtype == .highlight {
            AnnotationPalette.lastHighlightIndex = index
        } else if currentSubtype == .text {
            AnnotationPalette.lastNoteIndex = index
        } else {
            AnnotationPalette.lastLineIndex = index
        }
        currentColor = color
        lastSentContents = noteView.string
        onUpdate?(currentColor, currentSubtype, lastSentContents)
    }

    private func chooseSubtype(_ subtype: PDFAnnotationSubtype) {
        guard currentSubtype != subtype else { return }
        let idx = AnnotationPalette.closestIndex(for: currentColor)
        currentSubtype = subtype
        currentColor = AnnotationPalette.color(for: subtype, index: idx)
        for (kind, btn) in styleButtons { btn.chosen = kind == subtype }
        lastSentContents = noteView.string
        onUpdate?(currentColor, currentSubtype, lastSentContents)
    }

    func commitContents() {
        guard !deleted else { return }
        let text = noteView.string
        guard !SourceFile.same(lastSentContents, text) else { return }
        lastSentContents = text
        onUpdate?(currentColor, currentSubtype, text)
    }
}
