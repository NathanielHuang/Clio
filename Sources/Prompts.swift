import AppKit

private let promptBackground = adaptiveInk(0xf9f9f8, 0x2b2b2e)

/// A native field editor inside a quiet outline. Password entry keeps the
/// secure AppKit field and never installs a custom text editor.
private final class FieldFrame: Surface {
    let field: NSTextField
    var invalid = false { didSet { needsDisplay = true } }
    init(_ input: NSTextField) {
        field = input
        super.init(adaptiveInk(0xffffff, 0x222225), 7)
        input.isBezeled = false
        input.isBordered = false
        input.drawsBackground = false
        input.focusRingType = .none
        input.cell?.isScrollable = true
        input.cell?.wraps = false
        addSubview(input)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        let h = ceil(field.intrinsicContentSize.height)
        field.frame = CGRect(
            x: 9, y: floor((bounds.height - h) / 2), width: max(1, bounds.width - 18), height: h)
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        (invalid ? amberInk : teal.withAlphaComponent(0.52)).setStroke()
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        path.lineWidth = 1
        path.stroke()
    }
    func focus() {
        window?.makeFirstResponder(field)
        field.selectText(nil)
        if let editor = field.currentEditor() as? NSTextView, !(field is NSSecureTextField) {
            editor.selectedTextAttributes = [
                .backgroundColor: teal.withAlphaComponent(0.18), .foregroundColor: NSColor.labelColor,
            ]
        }
    }
}

final class PageMoveChooser: NSViewController, NSTextFieldDelegate {
    let field = NSTextField()
    private lazy var box = FieldFrame(field)
    let submit = Tool("", "移动", "移动页面") {}
    let minus = Tool("minus", "", "向前一页") {}
    let plus = Tool("plus", "", "向后一页") {}
    private let range = label("", 11.5, .regular, quietInk)
    private let limit: Int
    private let pages: IndexSet
    private let finish: (Int?) -> Void
    private var value: Int? {
        guard let n = Int(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
            (1...limit).contains(n)
        else { return nil }
        return n
    }

    init(pages: IndexSet, count: Int, finish: @escaping (Int?) -> Void) {
        limit = count - pages.count + 1
        self.pages = pages
        self.finish = finish
        super.init(nibName: nil, bundle: nil)
        let first = (pages.first ?? 0) + 1
        let title = label(pages.count == 1 ? "移动第\(first)页" : "移动所选\(pages.count)页", 13, .semibold, primaryInk)
        view = Surface(promptBackground)
        view.frame = CGRect(x: 0, y: 0, width: 258, height: 94)
        let titleH = ceil(title.intrinsicContentSize.height)
        title.frame = CGRect(x: 16, y: 59, width: 119, height: titleH)
        range.alignment = .right
        let rangeH = ceil(range.intrinsicContentSize.height)
        range.frame = CGRect(x: 136, y: floor(59 + (titleH - rangeH) / 2), width: 106, height: rangeH)
        field.alignment = .center
        field.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        field.stringValue = String(first)
        field.setAccessibilityLabel("目标页码")
        field.delegate = self
        field.target = self
        field.action = #selector(commit)
        box.frame = CGRect(x: 50, y: 16, width: 78, height: 32)
        for (i, button) in [minus, plus].enumerated() {
            button.frame = CGRect(x: i == 0 ? 14 : 132, y: 17, width: 30, height: 30)
            button.image = systemIcon(i == 0 ? "minus" : "plus", 12)
            button.handler = { [weak self] in self?.step(i == 0 ? -1 : 1) }
        }
        submit.frame = CGRect(x: 176, y: 17, width: 66, height: 30)
        submit.strong = true
        submit.handler = { [weak self] in self?.commit() }
        for v in [title, range, box, minus, plus, submit] as [NSView] { view.addSubview(v) }
        update()
    }
    required init?(coder: NSCoder) { fatalError() }
    func focus() { box.focus() }
    private func step(_ by: Int) {
        let n = value ?? ((pages.first ?? 0) + 1)
        field.stringValue = String(min(limit, max(1, n + by)))
        update()
        focus()
    }
    private func update() {
        let n = value
        let valid = n != nil
        box.invalid = !valid
        range.stringValue = valid ? "目标页码1–\(limit)" : "请输入1–\(limit)"
        range.textColor = valid ? quietInk : amberInk
        minus.isEnabled = n.map { $0 > 1 } ?? true
        plus.isEnabled = n.map { $0 < limit } ?? true
        submit.isEnabled = valid && (pages.rangeView.count > 1 || n != (pages.first ?? 0) + 1)
    }
    func controlTextDidChange(_ obj: Notification) { update() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)): finish(nil)
        case #selector(NSResponder.moveUp(_:)): step(1)
        case #selector(NSResponder.moveDown(_:)): step(-1)
        default: return false
        }
        return true
    }
    @objc func commit() {
        update()
        guard let value, submit.isEnabled else {
            focus()
            return
        }
        finish(value - 1)
    }
}

/// Keep input, confirmation and long diagnostics consistent. Only the
/// details scroll, so the action row stays in view on short displays.
final class PromptDialog: NSObject, NSTextFieldDelegate {
    let window: NSPanel
    private(set) var accessoryView: NSView?
    private(set) var buttons = [Tool]()
    private let cancelIndex: Int
    private var box: FieldFrame?
    private var response: Int
    private var saveAnchor: CGRect?

    static func saveChanges(_ name: String, in parent: NSWindow?) -> PromptDialog {
        let area = parent?.screen?.visibleFrame ?? WindowLayout.visible
        let visible = (parent?.frame ?? area).intersection(area)
        let anchor = visible.isEmpty ? area : visible
        let dialog = PromptDialog(
            "保存对“\(name)”的更改？", "", buttons: ["保存", "取消", "不保存"],
            visible: area, save: true)
        let size = dialog.window.frame.size
        let rect = CGRect(
            x: (anchor.midX - size.width / 2).rounded(),
            y: (anchor.maxY - anchor.height * 0.38 - size.height / 2).rounded(), width: size.width,
            height: size.height)
        dialog.saveAnchor = WindowLayout.fitted(rect, in: area)
        dialog.window.setFrame(dialog.saveAnchor!, display: false)
        return dialog
    }
    private let valid: (String) -> Bool
    init(
        _ title: String, _ message: String, buttons names: [String], visible: CGRect,
        field: NSTextField? = nil, accessory: NSView? = nil, save: Bool = false,
        valid: @escaping (String) -> Bool = { _ in true }
    ) {
        let cancel = names.firstIndex(where: { ["取消", "关闭", "稍后", "返回查看"].contains($0) }) ?? 0
        cancelIndex = cancel
        response = cancel
        self.valid = valid
        let longTitle = !save && accessory == nil && field == nil && (title.count > 80 || title.contains("\n"))
        let detail = longTitle ? [title, message].filter { !$0.isEmpty }.joined(separator: "\n\n") : message
        let long = detail.count >= 220 || detail.filter { $0 == "\n" }.count >= 5
        let decision = names.count == 3 && cancel == 1 && field == nil && accessory == nil && !long
        let pad: CGFloat = decision ? 22 : 20
        let width = min(visible.width - 28, long ? 560 : decision ? 322 : field != nil ? 322 : 364)
        let inner = width - 2 * pad
        let head = NSTextField(wrappingLabelWithString: longTitle ? "Clio" : title)
        head.font = .systemFont(ofSize: decision ? 15 : 14, weight: .semibold)
        head.textColor = primaryInk
        head.lineBreakMode = save ? .byTruncatingMiddle : .byCharWrapping
        if save {
            head.alignment = .center
            head.maximumNumberOfLines = 1
            head.cell?.usesSingleLineMode = true
            head.toolTip = title
        }
        let headingHeight = max(
            19, ceil(head.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: inner, height: 1000)).height))
        let gap: CGFloat = 8
        let limit = max(36, visible.height - headingHeight - 140)
        if let field {
            field.font = .systemFont(ofSize: 13)
            field.setAccessibilityLabel(title)
            let frame = FieldFrame(field)
            frame.frame.size = CGSize(width: inner, height: 34)
            box = frame
            accessoryView = frame
        } else if let accessory {
            accessory.frame.size.width = inner
            accessoryView = accessory
        } else if !detail.isEmpty {
            let body = NSTextField(wrappingLabelWithString: detail)
            body.font = .systemFont(ofSize: 12.5)
            body.textColor = .secondaryLabelColor
            body.isSelectable = true
            body.lineBreakMode = .byCharWrapping
            let h = ceil(
                body.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: inner, height: limit + 100)).height)
            if long || h > limit {
                accessoryView = WindowLayout.details(detail, width: inner, height: min(limit, 274))
            } else {
                body.frame.size = CGSize(width: inner, height: max(18, h))
                accessoryView = body
            }
        }
        let bodyHeight = accessoryView.map { $0.frame.height + (field == nil ? 10 : 14) } ?? 0
        let footer: CGFloat = decision ? 22 : 16
        let buttonHeight: CGFloat = decision ? 32 : 30
        let bodyTop = footer + buttonHeight + (decision ? 25 : pad)
        let height = pad + headingHeight + bodyHeight + bodyTop + (decision ? 8 : 0)
        let source = NSApp.keyWindow?.frame ?? visible
        let frame = WindowLayout.fitted(
            CGRect(
                x: floor(source.midX - width / 2), y: floor(source.midY - height / 2), width: width,
                height: height), in: visible)
        let panel = PromptPanel(
            contentRect: frame, styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window = panel
        super.init()
        panel.onCancel = { [weak self] in
            guard let self else { return }
            self.complete(self.cancelIndex)
        }
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.titleVisibility = .hidden
        window.title = head.stringValue
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        window.isMovableByWindowBackground = true
        window.isFloatingPanel = true
        window.collectionBehavior = [.fullScreenAuxiliary]
        let surface = Surface(promptBackground)
        surface.frame = CGRect(origin: .zero, size: frame.size)
        window.contentView = surface
        head.frame = CGRect(
            x: pad, y: height - pad - headingHeight - (decision ? 4 : 0), width: inner, height: headingHeight)
        surface.addSubview(head)
        if let accessoryView {
            accessoryView.frame.origin = CGPoint(x: pad, y: bodyTop)
            surface.addSubview(accessoryView)
        }
        var right = width - pad
        for (index, name) in names.enumerated() {
            let button = Tool("", name, name) { [weak self] in self?.complete(index) }
            let w = decision ? floor((inner - 2 * gap) / 3) : max(72, button.intrinsicContentSize.width + 16)
            right -= w
            button.frame = CGRect(
                x: index == 2 && cancel == 1 ? pad : right, y: footer, width: w, height: buttonHeight)
            if decision {
                button.usesCustomFont = true
                button.font = .systemFont(ofSize: 12.5, weight: .medium)
            }
            right -= gap
            button.strong = index == 0
            if index != 0 {
                button.normal = NSColor.labelColor.withAlphaComponent(0.055)
                button.layer?.cornerRadius = 7
            }
            if index == 0 {
                button.keyEquivalent = "\r"
            } else if index == cancel {
                button.keyEquivalent = "\u{1b}"
            }
            if index == 2 && cancel == 1 { button.tint = adaptiveInk(0xa34338, 0xf5aea4) }
            buttons.append(button)
            surface.addSubview(button)
        }
        if let field {
            field.delegate = self
            field.target = self
            field.action = #selector(submit)
            window.initialFirstResponder = field
            validate()
        }
    }
    private func validate() {
        guard let box else { return }
        let ok = valid(box.field.stringValue)
        box.invalid = !ok && !box.field.stringValue.isEmpty
        buttons.first?.isEnabled = ok
    }
    func controlTextDidChange(_ obj: Notification) { validate() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            complete(cancelIndex)
            return true
        }
        return false
    }
    @objc private func submit() { complete(0) }
    private func complete(_ index: Int) {
        if index == 0, let box, !valid(box.field.stringValue) {
            box.focus()
            return
        }
        response = index
        if let parent = window.sheetParent {
            parent.endSheet(window)
        } else if NSApp.modalWindow === window {
            NSApp.stopModal()
        }
    }
    @discardableResult func runModal() -> Int {
        let parent = NSApp.keyWindow
        window.makeKeyAndOrderFront(nil)
        if let saveAnchor { window.setFrame(saveAnchor, display: true) }
        box?.focus()
        NSApp.runModal(for: window)
        window.orderOut(nil)
        if parent?.isVisible == true { parent?.makeKey() }
        return response
    }
}

private final class PromptPanel: NSPanel {
    var onCancel: (() -> Void)?
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}
