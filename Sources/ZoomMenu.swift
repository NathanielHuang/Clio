import AppKit
import PDFKit
import WebKit

/// The percentage is also the anchor. Keep it outside the popover, including
/// when the reader is the right half of a TeX document.
final class ZoomButton: Tool {
    weak var reader: Reader?
    weak var editor: Editor?
    weak var stage: ImageStage?
    let minusButton = Tool("minus", "", "缩小  ⌘-") {}
    let plusButton = Tool("plus", "", "放大  ⌘+") {}
    let popup = NSPopover()

    init() {
        super.init("", "100%", "缩放比例") {}
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        usesCustomFont = true
        handler = { [weak self] in self?.open() }
        minusButton.image = systemIcon("minus", 10.5)
        plusButton.image = systemIcon("plus", 10.5)
        minusButton.handler = { [weak self] in self?.step(-1) }
        plusButton.handler = { [weak self] in self?.step(1) }
        popup.behavior = .transient
        popup.animates = false
    }
    required init?(coder: NSCoder) { fatalError() }
    var splitEditor: Editor? {
        guard let e = reader?.editor ?? editor, e.mode == 1,
            e.kind == "md" || (e.kind == "tex" && reader != nil)
        else { return nil }
        return e
    }
    private var activeSource: Editor? {
        guard let e = splitEditor, !e.previewHasFocus else { return nil }
        return e
    }
    var factor: CGFloat {
        activeSource?.sourceZoom ?? reader?.pdf.scaleFactor ?? editor?.activeZoom ?? stage?.scroll.magnification
            ?? 1
    }
    var limits: ClosedRange<CGFloat> {
        if activeSource != nil { return 0.5...3 }
        if let reader { return reader.pdf.minScaleFactor...reader.pdf.maxScaleFactor }
        return editor == nil ? 0.1...12 : 0.5...3
    }
    var percent: String {
        let p = (factor * 1000).rounded() / 10
        return String(format: p == p.rounded() ? "%.0f%%" : "%.1f%%", Double(p))
    }
    func sync() {
        let value = factor
        guard value.isFinite, value > 0 else { return }
        let hint = splitEditor != nil ? "分别缩放源码和预览" : reader != nil ? "PDF缩放与页面排布" : "缩放比例"
        if toolTip != hint { toolTip = hint }
        let range = limits
        let less = value > range.lowerBound + 0.001
        let more = value < range.upperBound - 0.001
        if minusButton.isEnabled != less { minusButton.isEnabled = less }
        if plusButton.isEnabled != more { plusButton.isEnabled = more }
        let newTitle = percent
        if title != newTitle {
            title = newTitle
            style()
        }
    }
    func setFactor(_ value: CGFloat) {
        guard limits.contains(value) else { return }
        if let activeSource {
            activeSource.setSourceZoom(value)
        } else if let reader {
            reader.zoom(value, absolute: true)
        } else if let editor {
            editor.setActiveZoom(value)
        } else {
            stage?.scroll.magnification = value
        }
        sync()
    }
    func step(_ direction: Int) {
        if let activeSource {
            activeSource.stepSourceZoom(direction)
            return
        }
        stepPreview(direction)
    }
    func stepPreview(_ direction: Int) {
        if let r = reader {
            if direction == 0 {
                r.zoom(1, absolute: true)
                return
            }
            var stops: [CGFloat] = [
                0.25, 0.33, 0.5, 0.67, 0.75, 0.85, 1.0, 1.15, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 5.0,
                6.0, 8.0, 10.0, 12.0,
            ]
            let range = r.pdf.minScaleFactor...r.pdf.maxScaleFactor
            let fitPage = r.fitScale(for: "page").map { max(range.lowerBound, min(range.upperBound, $0)) }
            let fitWidth = r.fitScale(for: "width").map { max(range.lowerBound, min(range.upperBound, $0)) }
            stops = stops.filter { s in
                if let fitPage, abs(s - fitPage) < max(0.025, fitPage * 0.06) { return false }
                if let fitWidth, abs(s - fitWidth) < max(0.025, fitWidth * 0.06) { return false }
                return true
            }
            if let fitPage { stops.append(fitPage) }
            if let fitWidth, fitPage.map({ abs($0 - fitWidth) > max(0.008, fitWidth * 0.015) }) ?? true {
                stops.append(fitWidth)
            }
            stops.sort()
            let cur = r.pdf.scaleFactor
            let tol = max(0.004, cur * 0.008)
            let next: CGFloat? =
                direction > 0
                ? stops.first(where: { $0 > cur + tol })
                : stops.last(where: { $0 < cur - tol })
            let chosen = next ?? (direction > 0 ? range.upperBound : range.lowerBound)
            if let fitPage, abs(chosen - fitPage) < 0.0005 {
                r.fit("page")
            } else if let fitWidth, abs(chosen - fitWidth) < 0.0005 {
                r.fit("width")
            } else {
                r.zoom(chosen, absolute: true)
            }
            return
        }
        if let editor {
            if direction == 0 {
                editor.setActiveZoom(1)
            } else if editor.kind == "md" && editor.previewHasFocus {
                editor.stepPreviewZoom(direction)
            } else {
                editor.stepSourceZoom(direction)
            }
            return
        }
        let stops: [CGFloat] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 2.0, 3.0, 4.0, 6.0, 8.0, 12.0]
        if direction == 0 {
            setFactor(1)
            return
        }
        let cur = factor
        let tol = max(0.005, cur * 0.01)
        let next =
            direction > 0
            ? stops.first(where: { $0 > cur + tol })
            : stops.last(where: { $0 < cur - tol })
        setFactor(next ?? (direction > 0 ? limits.upperBound : limits.lowerBound))
    }
    func open() {
        if popup.isShown {
            popup.close()
            return
        }
        guard let parent = superview, window != nil else { return }
        let controller = ZoomMenu(self)
        popup.contentViewController = controller
        popup.contentSize = controller.view.frame.size
        let anchor = CGRect(x: frame.midX - 1, y: frame.minY - 5, width: 2, height: 1)
        popup.show(relativeTo: anchor, of: parent, preferredEdge: .minY)
        controller.selectValue()
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { popup.close() }
        super.viewWillMove(toWindow: newWindow)
    }
}

final class ZoomMenu: NSViewController, NSTextFieldDelegate {
    private weak var owner: ZoomButton?
    let field = NSTextField()
    private let minus = Tool("minus", "", "缩小") {}
    private let plus = Tool("plus", "", "放大") {}
    private var refreshSecondary: (() -> Void)?
    private(set) var rows = [(Tool, () -> Bool)]()
    private(set) var layoutButtons = [(PDFDisplayMode, Tool)]()
    private(set) var fitToggleButton: Tool?
    private(set) var wholeButton: Tool?
    private static func fitIcon(_ style: String) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { _ in
            NSColor.black.setStroke()
            let line = NSBezierPath()
            line.lineCapStyle = .round
            line.lineJoinStyle = .round
            line.lineWidth = 1.25
            func path(_ points: [CGPoint]) {
                line.move(to: points[0])
                for p in points.dropFirst() { line.line(to: p) }
            }
            if style == "width" {
                for x: CGFloat in [1, 15] { path([CGPoint(x: x, y: 2), CGPoint(x: x, y: 14)]) }
                path([CGPoint(x: 6, y: 5.5), CGPoint(x: 3.5, y: 8), CGPoint(x: 6, y: 10.5)])
                path([CGPoint(x: 10, y: 5.5), CGPoint(x: 12.5, y: 8), CGPoint(x: 10, y: 10.5)])
                path([CGPoint(x: 3.5, y: 8), CGPoint(x: 12.5, y: 8)])
            } else {
                for x: CGFloat in [1, -1] {
                    for y: CGFloat in [1, -1] {
                        path([
                            CGPoint(x: 8 + 3 * x, y: 8 + 6.5 * y), CGPoint(x: 8 + 6.5 * x, y: 8 + 6.5 * y),
                            CGPoint(x: 8 + 6.5 * x, y: 8 + 3 * y),
                        ])
                    }
                }
                let w: CGFloat = style == "page" ? 5 : 6
                line.appendRoundedRect(
                    CGRect(x: 8 - w / 2, y: style == "page" ? 4 : 5, width: w, height: style == "page" ? 8 : 6),
                    xRadius: 0.7, yRadius: 0.7)
            }
            line.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
    private(set) var splitRows = [(title: String, minus: Tool, value: Tool, plus: Tool)]()

    private static func percentText(_ factor: CGFloat) -> String {
        let p = (factor * 1000).rounded() / 10
        return String(format: p == p.rounded() ? "%.0f%%" : "%.1f%%", Double(p))
    }

    static func pageLayoutIcon(for mode: PDFDisplayMode) -> NSImage {
        let image = NSImage(size: NSSize(width: 24, height: 20), flipped: false) { _ in
            NSColor.black.setStroke()
            func strokePage(_ rect: CGRect, radius: CGFloat, lines: [CGFloat]) {
                let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
                path.lineWidth = 1.3
                path.lineJoinStyle = .round
                path.stroke()
                for y in lines {
                    let rule = NSBezierPath()
                    rule.lineWidth = lines.count > 1 ? 0.95 : 1.0
                    rule.lineCapStyle = .round
                    rule.move(to: CGPoint(x: rect.minX + 2.2, y: y))
                    rule.line(to: CGPoint(x: rect.maxX - 2.2, y: y))
                    rule.stroke()
                }
            }
            func strokePeek(_ rect: CGRect, openTop: Bool, radius: CGFloat) {
                let path = NSBezierPath()
                path.lineWidth = 1.25
                path.lineJoinStyle = .round
                path.lineCapStyle = .round
                let edgeY = openTop ? rect.minY : rect.maxY
                let openY = openTop ? rect.maxY : rect.minY
                path.move(to: CGPoint(x: rect.minX, y: openY))
                path.appendArc(
                    from: CGPoint(x: rect.minX, y: edgeY), to: CGPoint(x: rect.maxX, y: edgeY), radius: radius)
                path.appendArc(
                    from: CGPoint(x: rect.maxX, y: edgeY), to: CGPoint(x: rect.maxX, y: openY), radius: radius)
                path.line(to: CGPoint(x: rect.maxX, y: openY))
                path.stroke()
            }
            switch mode {
            case .singlePage:
                strokePage(CGRect(x: 6.5, y: 2.5, width: 11, height: 15), radius: 1.5, lines: [12.2, 9.2])
            case .twoUp:
                strokePage(CGRect(x: 2.0, y: 3.0, width: 9.0, height: 14.0), radius: 1.4, lines: [11.8, 8.8])
                strokePage(CGRect(x: 13.0, y: 3.0, width: 9.0, height: 14.0), radius: 1.4, lines: [11.8, 8.8])
            case .singlePageContinuous:
                strokePeek(CGRect(x: 6.5, y: 17.0, width: 11.0, height: 2.6), openTop: true, radius: 1.1)
                strokePage(CGRect(x: 6.5, y: 5.2, width: 11.0, height: 9.6), radius: 1.3, lines: [10.0])
                strokePeek(CGRect(x: 6.5, y: 0.4, width: 11.0, height: 2.6), openTop: false, radius: 1.1)
            case .twoUpContinuous:
                for x in [2.0, 13.0] as [CGFloat] {
                    strokePeek(CGRect(x: x, y: 17.0, width: 9.0, height: 2.6), openTop: true, radius: 1.0)
                    strokePage(CGRect(x: x, y: 5.2, width: 9.0, height: 9.6), radius: 1.2, lines: [10.0])
                    strokePeek(CGRect(x: x, y: 0.4, width: 9.0, height: 2.6), openTop: false, radius: 1.0)
                }
            @unknown default:
                break
            }
            return true
        }
        image.isTemplate = true
        return image
    }

    init(_ owner: ZoomButton) {
        self.owner = owner
        super.init(nibName: nil, bundle: nil)
        let host = NSView()

        let isPDF = owner.reader != nil
        let width: CGFloat = isPDF ? 200 : 192
        if let ed = owner.splitEditor {
            let height: CGFloat = isPDF ? 150 : 74
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            view = host
            var updates = [() -> Void]()
            for (i, title) in ["源码", "预览"].enumerated() {
                let preview = i == 1
                let get: () -> CGFloat = { [weak ed, weak owner] in
                    if preview { return owner?.reader?.pdf.scaleFactor ?? ed?.previewZoom ?? 1 }
                    return ed?.sourceZoom ?? 1
                }
                let limits: ClosedRange<CGFloat>
                if preview, let r = owner.reader {
                    limits = r.pdf.minScaleFactor...r.pdf.maxScaleFactor
                } else {
                    limits = 0.5...3
                }
                let y = height - 34 - CGFloat(i) * 30
                let name = label(title, 12, .medium, .secondaryLabelColor)
                let nameH = ceil(name.intrinsicContentSize.height)
                name.frame = NSRect(x: 12, y: floor(y + 12 - nameH / 2), width: 38, height: nameH)
                let less = Tool("minus", "", "缩小" + title) {}
                let more = Tool("plus", "", "放大" + title) {}
                let value = Tool("", Self.percentText(get()), "输入" + title + "缩放比例") {}
                value.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                less.frame = NSRect(x: 52, y: y, width: 26, height: 24)
                value.frame = NSRect(x: 81, y: y, width: width - 122, height: 24)
                more.frame = NSRect(x: width - 38, y: y, width: 26, height: 24)
                for (button, delta) in [(less, -1), (more, 1)] {
                    button.image = systemIcon(delta < 0 ? "minus" : "plus", 10.5)
                    button.handler = { [weak self, weak ed, weak owner] in
                        self?.dismissRow()
                        if !preview {
                            ed?.stepSourceZoom(delta)
                        } else if isPDF {
                            owner?.stepPreview(delta)
                        } else {
                            ed?.stepPreviewZoom(delta)
                        }
                        self?.refresh()
                    }
                }
                value.handler = { [weak self, weak value, weak ed, weak owner] in
                    guard let self, let value else { return }
                    self.editRow(value, current: get(), limits: limits) { [weak ed, weak owner] factor in
                        if !preview {
                            ed?.setSourceZoom(factor)
                        } else if let r = owner?.reader {
                            r.zoom(factor, absolute: true)
                        } else {
                            ed?.setPreviewZoom(factor)
                        }
                    }
                }
                updates.append { [weak ed] in
                    let f = get()
                    value.title = Self.percentText(f)
                    value.style()
                    less.isEnabled = f > limits.lowerBound + 0.0001
                    more.isEnabled = f < limits.upperBound - 0.0001
                    let active = ed?.previewHasFocus == preview
                    name.font = .systemFont(ofSize: 12, weight: active ? .semibold : .medium)
                    name.textColor = active ? primaryInk : .secondaryLabelColor
                }
                splitRows.append((title, less, value, more))
                for v in [name, less, value, more] as [NSView] { host.addSubview(v) }
            }
            refreshSecondary = { updates.forEach { $0() } }
            if !isPDF {
                refresh()
                return
            }
        }

        var choices: [NSView] = []
        func add(_ icon: String, _ name: String, selected: @escaping () -> Bool, action: @escaping () -> Void) {
            let item = Tool(icon, "  " + name, name) { [weak owner] in
                owner?.popup.close()
                action()
            }
            item.alignment = .left
            item.imageHugsTitle = true
            item.image = systemIcon(icon, 13)
            let check = NSImageView()
            check.image = systemIcon("checkmark", 11)
            check.contentTintColor = adaptiveInk(0x426154, 0xb4cdbf)
            check.frame = NSRect(x: width - 44, y: 6, width: 16, height: 16)
            item.addSubview(check)
            rows.append((item, selected))
            choices.append(item)
        }
        if owner.reader == nil {
            if let stage = owner.stage {
                add(
                    "arrow.up.left.and.down.right.and.arrow.up.right.and.down.left", "适应窗口",
                    selected: { [weak stage] in abs((stage?.scroll.magnification ?? 1) - 1) < 0.005 }
                ) { [weak stage] in stage?.fitWindow() }
                add(
                    "1.magnifyingglass", "实际大小",
                    selected: { [weak stage] in
                        guard let stage else { return false }
                        return abs(stage.scroll.magnification - stage.actualSizeFactor) < 0.005
                    }
                ) { [weak owner, weak stage] in
                    if let stage { owner?.setFactor(stage.actualSizeFactor) }
                }
            } else {
                add(
                    "1.magnifyingglass", "恢复默认（100%）",
                    selected: { [weak owner] in abs((owner?.factor ?? 1) - 1) < 0.005 }
                ) { [weak owner] in owner?.setFactor(1) }
            }
        }

        if splitRows.isEmpty {
            let height: CGFloat =
                isPDF ? 124 : CGFloat(64 + rows.count * 29 + (choices.count - rows.count) * 11)
            host.frame = CGRect(x: 0, y: 0, width: width, height: height)
            view = host
            let top = height - 40
            field.frame = NSRect(x: 46, y: top, width: width - 92, height: 26)
            field.alignment = .center
            field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
            field.bezelStyle = .roundedBezel
            field.setAccessibilityLabel("自定义缩放百分比")
            field.toolTip = "输入\(Int(owner.limits.lowerBound*100))%至\(Int(owner.limits.upperBound*100))%，按回车应用"
            field.target = self
            field.action = #selector(apply)
            field.delegate = self
            minus.frame = NSRect(x: 10, y: top - 1, width: 30, height: 28)
            plus.frame = NSRect(x: width - 40, y: top - 1, width: 30, height: 28)
            minus.handler = { [weak self] in self?.adjust(-1) }
            plus.handler = { [weak self] in self?.adjust(1) }
            for v in [minus, field, plus] as [NSView] { host.addSubview(v) }

        }
        if let r = owner.reader {
            let toggle = Tool("", "适合宽度", "适合宽度") {}
            toggle.alignment = .center
            toggle.font = .systemFont(ofSize: 12.5, weight: .medium)
            toggle.normal = NSColor.labelColor.withAlphaComponent(0.045)
            toggle.frame = NSRect(x: 10, y: 50, width: 88, height: 30)
            let whole = Tool("", "整页显示", "整页显示  ⌥⌘0") { [weak r, weak self] in
                self?.dismissRow()
                r?.fit("page")
                self?.refresh()
            }
            whole.frame = NSRect(x: 102, y: 50, width: 88, height: 30)
            wholeButton = whole
            for (button, key) in [(toggle, "width"), (whole, "page")] {
                button.font = .systemFont(ofSize: 12, weight: .medium)
                button.alignment = .center
                button.image = Self.fitIcon(key)
                button.imagePosition = .imageLeading
                button.imageHugsTitle = true
            }
            whole.normal = NSColor.labelColor.withAlphaComponent(0.045)
            host.addSubview(whole)
            let updateRows = refreshSecondary
            refreshSecondary = { [weak r, weak whole] in
                updateRows?()
                whole?.chosen = r?.fitting == "page"
            }
            toggle.handler = { [weak r, weak self] in
                guard let r else { return }
                self?.dismissRow()
                if r.fitting == "width" {
                    r.zoom(1, absolute: true)
                } else {
                    r.fit("width")
                }
                self?.refresh()
            }
            fitToggleButton = toggle
            host.addSubview(toggle)

            let sep = Surface(.separatorColor)
            sep.frame = NSRect(x: 13, y: 44, width: width - 26, height: 1)
            host.addSubview(sep)
            let layouts: [(PDFDisplayMode, String)] = [
                (.singlePage, "单页"),
                (.twoUp, "双页"),
                (.singlePageContinuous, "单页连续"),
                (.twoUpContinuous, "双页连续"),
            ]
            for (i, (mode, labelText)) in layouts.enumerated() {
                let btn = Tool("", "", labelText) { [weak r, weak self] in
                    self?.dismissRow()
                    r?.setPageLayout(mode)
                    self?.refresh()
                }
                btn.image = Self.pageLayoutIcon(for: mode)
                btn.imagePosition = .imageOnly
                btn.frame = NSRect(x: 10 + CGFloat(i) * 46, y: 10, width: 42, height: 30)
                layoutButtons.append((mode, btn))
                host.addSubview(btn)
            }
        } else {
            var y = host.bounds.height - 45
            for v in [Surface(.separatorColor)] + choices {
                if v is Surface {
                    v.frame = NSRect(x: 13, y: y - 6, width: width - 26, height: 1)
                    y -= 11
                } else {
                    v.frame = NSRect(x: 9, y: y - 28, width: width - 18, height: 28)
                    y -= 29
                }
                host.addSubview(v)
            }
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    private var rowSetter: ((CGFloat) -> Void)?
    private var rowLimits: ClosedRange<CGFloat>?
    private func dismissRow() {
        guard rowSetter != nil else { return }
        rowSetter = nil
        rowLimits = nil
        field.removeFromSuperview()
    }
    private func editRow(
        _ button: Tool, current: CGFloat, limits: ClosedRange<CGFloat>, applyValue: @escaping (CGFloat) -> Void
    ) {
        dismissRow()
        rowLimits = limits
        rowSetter = applyValue
        field.textColor = .labelColor
        field.frame = button.frame.insetBy(dx: -2, dy: 0)
        field.bezelStyle = .roundedBezel
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        field.alignment = .center
        field.target = self
        field.delegate = self
        field.action = #selector(apply)
        field.stringValue = Self.percentText(current)
        field.setAccessibilityLabel(button.toolTip ?? "缩放")
        view.addSubview(field)
        selectValue()
    }
    private func refresh() {
        guard let owner else { return }
        if field.superview != nil && rowSetter == nil {
            field.stringValue = owner.percent
            field.textColor = .labelColor
            for (row, selected) in rows { row.subviews.first?.isHidden = !selected() }
            minus.isEnabled = owner.factor > owner.limits.lowerBound
            plus.isEnabled = owner.factor < owner.limits.upperBound
        }
        if let r = owner.reader {
            if let toggle = fitToggleButton {
                let isWidth = r.fitting == "width"
                toggle.title = isWidth ? "实际大小" : "适合宽度"
                toggle.toolTip = isWidth ? "实际大小（100%）" : "适合宽度"
                toggle.image = Self.fitIcon(isWidth ? "actual" : "width")
                toggle.setAccessibilityLabel(toggle.toolTip ?? toggle.title)
                toggle.style()
            }
            for (mode, btn) in layoutButtons { btn.chosen = r.pdf.displayMode == mode }
        }
        refreshSecondary?()
    }
    func selectValue() {
        guard field.superview != nil else { return }
        view.window?.makeFirstResponder(field)
        field.selectText(nil)
    }
    private var candidate: CGFloat? {
        var text = field.stringValue.folding(options: .widthInsensitive, locale: nil).trimmingCharacters(
            in: .whitespacesAndNewlines)
        if text.last == "%" { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let n = Double(text), n.isFinite, (rowLimits ?? owner?.limits)?.contains(CGFloat(n / 100)) == true
        else {
            return nil
        }
        return CGFloat(n / 100)
    }
    private func adjust(_ by: Int) {
        owner?.step(by)
        refresh()
        selectValue()
    }
    func controlTextDidChange(_ obj: Notification) {
        field.textColor = candidate == nil ? .systemRed : .labelColor
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            owner?.popup.close()
            return true
        }
        return false
    }
    @objc func apply() {
        guard let value = candidate else {
            field.textColor = .systemRed
            selectValue()
            return
        }
        if let rowSetter {
            rowSetter(value)
            dismissRow()
            refresh()
        } else {
            owner?.setFactor(value)
            owner?.popup.close()
        }
    }
}
