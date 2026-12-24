import AppKit
import PDFKit

// Keep just the page under the pointer. Bucketing in PDF coordinates means
// resizing or zooming does not invalidate the index.
struct HoverLinks {
    private weak var page: PDFPage?
    private var bands = [[PDFAnnotation]]()
    private var origin: CGFloat = 0
    private var step: CGFloat = 1

    private func band(_ y: CGFloat) -> Int {
        Int(max(0, min(31, floor((y - origin) / step))))
    }

    mutating func link(at point: CGPoint, on next: PDFPage) -> PDFAnnotation? {
        guard point.x.isFinite, point.y.isFinite else { return nil }
        if page !== next {
            page = next
            let box = next.bounds(for: .cropBox)
            origin = box.minY.isFinite ? box.minY : 0
            step = box.height.isFinite ? max(1, box.height / 32) : 1
            bands = Array(repeating: [], count: 32)
            for link in next.annotations.reversed() where link.type == "Link" {
                let rect = link.bounds
                guard !rect.isEmpty, rect.minY.isFinite, rect.maxY.isFinite else { continue }
                for row in band(rect.minY)...band(rect.maxY) { bands[row].append(link) }
            }
        }
        return bands[band(point.y)].first { $0.bounds.contains(point) }
    }
}

struct ReadingReference {
    let title: String
    let rect: CGRect
    // The preview includes context. The jump should only mark the actual target.
    var highlight: CGRect? = nil

    /// TeX usually links to the *caption*. For figures the useful pixels
    /// are above it; for tables they are typically below it. A link to a
    /// section or a bibliography entry instead needs its following context.
    static func region(on page: PDFPage, at point: CGPoint, link: String) -> Self {
        let box = page.bounds(for: .cropBox)
        let anchor = box.minY...box.maxY
        let y = anchor.contains(point.y) ? point.y : box.maxY
        let lines = (page.selection(for: box)?.selectionsByLine() ?? []).compactMap {
            selection -> (String, CGRect)? in
            let text = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if text.isEmpty { return nil }
            return (text, selection.bounds(for: page))
        }
        let reference =
            #"^\s*(?:\d{1,5}\s+)?(?:图|圖|表|\bfig(?:ure)?\.?|\btable)\s*[A-Z]?\s*[\dIVX一二三四五六七八九十]+(?:[.-]\d+)*[a-z]?"#
        func key(_ s: String) -> String? {
            guard let range = s.range(of: reference, options: [.caseInsensitive, .regularExpression]) else {
                return nil
            }
            let label = s[range].lowercased().drop(while: { $0.isWhitespace || $0.isNumber })
            return label.replacingOccurrences(
                of: #"^(fig(?:ure)?)\.?"#, with: "fig", options: .regularExpression
            )
            .filter { !$0.isWhitespace }
        }
        let id = key(link)
        let captions = lines.filter { line in
            guard let caption = key(line.0) else { return false }
            if let id { return id == caption }
            return abs(line.1.midY - y) < 26
        }
        if let caption = captions.min(by: { abs($0.1.midY - y) < abs($1.1.midY - y) }) {
            let label = String(caption.0.prefix(64))
            let identity = key(caption.0) ?? ""
            let topCaption = identity.hasPrefix("表") || identity.hasPrefix("table")
            let prose = lines.filter { $0.0.count > 16 && $0.1.width > box.width * 0.48 && key($0.0) == nil }
            let smallInset = box.width * 0.045
            let minX = min(box.minX + smallInset, caption.1.minX - 7)
            let maxX = max(box.maxX - smallInset, caption.1.maxX + 7)
            var top: CGFloat
            var bottom: CGFloat
            if topCaption {
                top = caption.1.maxY + 14
                let boundary = prose.filter { $0.1.maxY < caption.1.minY - 48 }.map { $0.1.maxY }.max()
                bottom = max(top - box.width * 0.94, (boundary ?? box.minY) + 2)
            } else {
                bottom = caption.1.minY - 16
                let boundary = prose.filter { $0.1.minY > caption.1.maxY + 35 }.map { $0.1.minY }.min()
                top = min(bottom + box.width * 0.96, (boundary ?? box.maxY) - 2)
            }
            let area = CGRect(x: minX, y: bottom, width: maxX - minX, height: top - bottom).intersection(box)
            if area.width > 20, area.height > 55 { return Self(title: label, rect: area) }
        }
        let height = min(box.height, box.width * 0.62)
        let top = min(box.maxY, y + max(28, height * 0.13))
        let crop = CGRect(x: box.minX, y: max(box.minY, top - height), width: box.width, height: height)
        let focus = ReadingTarget.line(on: page, near: point, title: link)
        return Self(title: link, rect: crop, highlight: focus)
    }
}

final class SelectionBar: Surface {
    private let copyText = Tool("doc.on.doc", "", "复制文字  ⌘C") {}
    private var swatches = [ColorSwatchButton]()
    private let underline = Tool("underline", "", "下划线") {}
    private let strike = Tool("strikethrough", "", "删除线") {}
    private let note = Tool("text.bubble", "", "添加便签") {}
    // SelectionBar measures and places every item itself.
    private let rule = Surface(dividerTone)
    let pin = Tool("pin", "", "固定选区  ⇧⌘P") {}
    let excerpt = Tool("quote.opening", "", "摘录到笔记  ⇧⌘M") {}

    init() {
        super.init(.controlBackgroundColor, 9)
        for i in AnnotationPalette.swatches.indices {
            let swatch = ColorSwatchButton(index: i, tooltip: AnnotationPalette.swatches[i].name) { _ in }
            swatches.append(swatch)
            addSubview(swatch)
        }
        underline.image = systemIcon("underline", 13)
        strike.image = systemIcon("strikethrough", 13)
        note.image = systemIcon("text.bubble", 13)
        copyText.image = systemIcon("doc.on.doc", 13)
        pin.image = systemIcon("pin", 13)
        pin.tint = adaptiveInk(0x65587f, 0xd2c3ed)
        excerpt.image = systemIcon("quote.opening", 13)
        for tool in [underline, strike, note, rule, copyText, excerpt, pin] { addSubview(tool) }
    }
    required init?(coder: NSCoder) { fatalError() }
    func connect(_ reader: Reader) {
        for (i, swatch) in swatches.enumerated() {
            swatch.handler = { [weak reader] _ in
                AnnotationPalette.lastHighlightIndex = i
                reader?.highlight(.highlight, color: AnnotationPalette.swatches[i].fill)
            }
        }
        underline.handler = { [weak reader] in
            reader?.highlight(.underline, color: AnnotationPalette.defaultColor(for: .underline))
        }
        strike.handler = { [weak reader] in
            reader?.highlight(.strikeOut, color: AnnotationPalette.defaultColor(for: .strikeOut))
        }
        note.handler = { [weak reader] in reader?.comment() }
        copyText.handler = { [weak reader] in reader?.pdf.copy(nil) }
        pin.handler = { [weak reader] in reader?.pin() }
        excerpt.handler = { [weak reader] in reader?.quote() }
    }
    func connect(_ md: MarkdownReading) {
        copyText.handler = { [weak md] in md?.selection(.copy) }
        excerpt.handler = { [weak md] in md?.selection(.note) }
        pin.handler = { [weak md] in md?.selection(.pin) }
    }

    // Keep the controls attached even when the TeX preview hides annotation tools.
    func arrange(allowed: Bool, canMark: Bool, width: CGFloat, inMargin: Bool = false) -> CGFloat {
        pin.isHidden = false
        excerpt.isHidden = !allowed
        for swatch in swatches { swatch.isHidden = !canMark }
        underline.isHidden = !canMark
        strike.isHidden = !canMark
        note.isHidden = !canMark
        copyText.isHidden = !allowed
        rule.isHidden = !canMark
        var items: [NSView] = []
        if canMark {
            items += swatches
            items += [underline, strike, note]
        }
        if !rule.isHidden { items.append(rule) }
        items += [copyText, excerpt, pin]
        func widthOf(_ v: NSView) -> CGFloat {
            if v is ColorSwatchButton { return 22 }
            if v === rule { return 1 }
            return v.intrinsicContentSize.width
        }
        func requiredWidth() -> CGFloat {
            items.filter { !$0.isHidden }.reduce(CGFloat(12)) { $0 + widthOf($1) + 2 }
        }
        if inMargin && requiredWidth() > width {
            // Keep Copy accessible even in a gutter too narrow for the annotation palette.
            for item in swatches { item.isHidden = true }
            for item in [strike, underline, note, rule] as [NSView] { item.isHidden = true }
            if allowed && requiredWidth() > width { pin.isHidden = true }
            if requiredWidth() > width { excerpt.isHidden = true }
        } else if !inMargin {
            for tool in [strike, underline, note, copyText, excerpt] as [NSView] where requiredWidth() > width {
                tool.isHidden = true
            }
            for swatch in swatches.dropFirst(2).reversed() where requiredWidth() > width {
                swatch.isHidden = true
            }
        }
        var x: CGFloat = 6
        for item in items where !item.isHidden {
            let w = widthOf(item)
            let h: CGFloat = item is ColorSwatchButton ? 22 : item === rule ? 15 : 28
            let gap: CGFloat = item === rule ? 5 : item is ColorSwatchButton ? 1 : 2
            if item === rule { x += 3 }
            item.frame = CGRect(x: x, y: floor((36 - h) / 2), width: w, height: h)
            x += w + gap
        }
        return x + 5
    }
}

extension Reader {
    func configureSelectionTools() {
        floatBar.connect(self)
        floatBar.isHidden = true
        floatBar.wantsLayer = true
        floatBar.layer?.cornerRadius = floatBar.radius
        floatBar.layer?.borderWidth = 0.7
        floatBar.layer?.shadowColor = NSColor.black.cgColor
        floatBar.layer?.shadowOffset = CGSize(width: 0, height: -2)
        floatBar.layer?.shadowRadius = 6
        floatBar.layer?.shadowOpacity = 0.18
        floatBar.layer?.masksToBounds = false
        scrollHost.addSubview(floatBar)
    }

    @objc func selectText() {
        floatBar.isHidden = true
        let activePages = pdf.currentSelection?.pages ?? []
        let activeIDs = Set(activePages.map(ObjectIdentifier.init))
        let dropped = lastSelectionPages.filter { !activeIDs.contains(ObjectIdentifier($0)) }
        lastSelectionPages = activePages
        if !dropped.isEmpty { pdf.flushSelectionVisuals(for: dropped) }
        // The mouse button mask is system-wide, even while selecting in another app.
        if window?.isKeyWindow == true, window?.ignoresMouseEvents != true,
            (NSEvent.pressedMouseButtons & 1) != 0
        {
            return
        }
        guard !editing, !cropMode, !pdf.selectingNumbers, findBar.isHidden, let selection = pdf.currentSelection,
            selection.string?.isEmpty == false
        else { return }
        let room = scrollHost.bounds.insetBy(dx: 4, dy: 5)
        guard room.width >= 90, room.height >= 53 else { return }
        guard let rect = selection.pages.reversed().compactMap({ page -> CGRect? in
            guard page.document === current else { return nil }
            let box = scrollHost.convert(pdf.convert(selection.bounds(for: page), from: page), from: pdf)
            return room.intersects(box) ? box : nil
        }).first
        else { return }
        let numbers = (selection as? PaperSelection)?.onlyNumbers == true
        let left = max(0, rect.minX - room.minX - 8)
        let width = floatBar.arrange(allowed: current?.allowsCopying == true, canMark: permission,
            width: numbers ? left : room.width, inMargin: numbers)
        let height: CGFloat = 36
        let under = rect.minY - height - 6
        let beside = numbers && (left >= width || (under < room.minY && rect.maxY + height + 6 > room.maxY))
        let preferred = numbers
            ? (left >= width ? rect.minX - width - 8 : rect.maxX + 8)
            : rect.midX - width / 2
        let x = max(room.minX, min(room.maxX - width, preferred))
        let y = beside
            ? max(room.minY, min(room.maxY - height, rect.midY - height / 2))
            : (under >= room.minY ? under : min(room.maxY - height, rect.maxY + 6))
        floatBar.frame = CGRect(x: x, y: y, width: width, height: height).integral
        effectiveAppearance.performAsCurrentDrawingAppearance {
            floatBar.layer?.borderColor = NSColor.separatorColor.cgColor
        }
        floatBar.isHidden = false
    }

    func quote() {
        if let s = pdf.currentSelection, let text = s.string, let p = s.pages.first, p.document === current {
            guard current?.allowsCopying == true else {
                NSSound.beep()
                return
            }
            let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = index(p)
            clearPDFSelection()
            excerpt?(normalized, source)
        } else {
            excerpt?("", number)
        }
    }

    func pin() {
        guard let selection = pdf.currentSelection, !selection.pages.isEmpty else { return }
        for page in selection.pages.reversed() where page.document === current {
            let region = selection.bounds(for: page)
                .intersection(page.bounds(for: .cropBox))
            guard !region.isEmpty && !region.isInfinite else { continue }
            pins.add(snapshot(page, region, padding: 2), page: index(page), title: "选中文字", rect: region)
        }
        didPin()
    }

    func didPin() {
        dismissFloatingNavigator()
        clearPDFSelection()
        stage.place()
    }
    func snapshot(_ page: PDFPage, _ rect: CGRect, padding: CGFloat = 0, scale: CGFloat? = nil) -> NSImage {
        let transform = page.transform(for: .cropBox)
        let clip = rect.applying(transform)
        let paper = clip.insetBy(dx: -padding, dy: -padding)
        let logical = NSSize(width: max(1, paper.width), height: max(1, paper.height))
        let baseScale = scale ?? max(2, window?.backingScaleFactor ?? 2)
        let pixelScale = min(baseScale, 4096 / max(logical.width, logical.height, 1))
        let width = max(1, Int((logical.width * pixelScale).rounded()))
        let height = max(1, Int((logical.height * pixelScale).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let cg = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return NSImage(size: logical) }
        cg.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        cg.scaleBy(x: CGFloat(width) / logical.width, y: CGFloat(height) / logical.height)
        cg.translateBy(x: -paper.minX, y: -paper.minY)
        cg.clip(to: clip)
        page.draw(with: .cropBox, to: cg)
        guard let image = cg.makeImage() else { return NSImage(size: logical) }
        return NSImage(cgImage: image, size: logical)
    }

    func endHover() {
        hoverID &+= 1
        peekTask?.cancel()
        peekTask = nil
        peekLink = nil
        if peek.isShown { peek.close() }
    }

    func hover(_ point: CGPoint) {
        if peek.isShown {
            guard !hitBox.insetBy(dx: -13, dy: -19).contains(point) else { return }
            if let window = peek.contentViewController?.view.window,
                window.frame.insetBy(dx: -14, dy: -14).contains(NSEvent.mouseLocation)
            {
                return
            }
            endHover()
        }
        if !pins.isHidden, pins.frame.contains(stage.convert(point, from: pdf)) {
            endHover()
            return
        }
        guard findBar.isHidden, !stage.railFloats, !editing, !cropMode, floatBar.isHidden,
            pdf.bounds.contains(point), let p = pdf.page(for: point, nearest: false)
        else {
            endHover()
            return
        }
        let pagePoint = pdf.convert(point, to: p)
        guard
            let link = hoverLinks.link(at: pagePoint, on: p),
            let dest = (link.action as? PDFActionGoTo)?.destination ?? link.destination,
            let target = dest.page
        else {
            localHover(point, page: p)
            return
        }
        if link === peekLink && peekTask != nil { return }
        endHover()
        peekLink = link
        hitBox = pdf.convert(link.bounds, from: p)
        let task = DispatchWorkItem { [weak self, weak link, weak target] in
            guard let self, let l = link, l === self.peekLink, let target,
                self.pdf.window != nil, let parent = l.page
            else { return }
            self.peekTask = nil
            let label =
                parent.selection(for: l.bounds)?.string?.split(whereSeparator: { $0.isWhitespace }).joined(
                    separator: " ") ?? ""
            let ref = ReadingReference.region(on: target, at: dest.point, link: label)
            self.showReference(ref, target: target)
        }
        peekTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.33, execute: task)
    }

    func showReference(_ ref: ReadingReference, target: PDFPage) {
        guard !cropMode, floatBar.isHidden, !annotationPopover.isShown, !stage.railFloats, !editing,
            findBar.isHidden, pdf.bounds.intersects(hitBox)
        else { return }
        let n = index(target)
        let img = snapshot(target, ref.rect)
        let controller = NSViewController()
        let photo = NSImageView()
        photo.image = img
        photo.imageScaling = .scaleProportionallyUpOrDown
        let jump = Tool("arrow.up.right", "第\(n+1)页", "前往引用位置") { [weak self, weak target] in
            guard let self, let target else { return }
            self.endHover()
            self.show(target, ref.highlight ?? ref.rect)
        }
        jump.tint = teal
        let pin = Tool("pin", "固定", "固定选区") { [weak self] in
            self?.endHover()
            self?.pins.add(img, page: n, title: ref.title.isEmpty ? "引用" : ref.title, rect: ref.rect)
            self?.didPin()
        }
        let name = label(ref.title, 12, .medium)
        name.toolTip = ref.title
        name.setContentHuggingPriority(.init(170), for: .horizontal)
        let close = Tool("xmark", "", "关闭预览") { [weak self] in self?.endHover() }
        close.image = systemIcon("xmark", 11)
        let bar = row([name, jump, pin, close], gap: 3)
        let width: CGFloat = min(432, max(325, pdf.bounds.width * 0.62))
        let height = min(405, max(200, (width - 18) * img.size.height / max(1, img.size.width) + 56))
        let size = NSSize(width: width, height: height)
        let v = NSView(frame: NSRect(origin: .zero, size: size))
        bar.frame = NSRect(x: 9, y: height - 36, width: width - 18, height: 28)
        photo.frame = NSRect(x: 9, y: 9, width: width - 18, height: height - 51)
        v.addSubview(bar)
        v.addSubview(photo)
        controller.view = v
        peek.contentViewController = controller
        peek.contentSize = size
        peek.behavior = .transient
        peek.animates = false
        peek.show(relativeTo: hitBox, of: pdf, preferredEdge: .minY)
    }
}
