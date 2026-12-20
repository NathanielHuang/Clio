import AppKit
import PDFKit

/// PDFView.currentDestination can point at the *preceding* sheet's bottom
/// when the visible page starts just below a page break. Save a known point
/// on the actual reading page, independent of the document instance.
struct ReadingPosition: Codable {
    let page: Int
    let point: CGPoint
    let relativeY: CGFloat

    init?(_ reader: Reader, relativeY: CGFloat = 0.5) {
        let canvas = reader.pdf
        guard let p = reader.visiblePage, p.document === reader.current,
            canvas.bounds.height > 1, canvas.bounds.width > 1
        else { return nil }
        let pos = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.height * relativeY)
        point = canvas.convert(pos, to: p)
        guard point.x.isFinite, point.y.isFinite else { return nil }
        self.relativeY = relativeY
        page = reader.index(p)
    }

    func near(_ next: ReadingPosition) -> Bool {
        page == next.page && abs(point.y - next.point.y) < 1 && abs(point.x - next.point.x) < 1
    }

    func restore(in reader: Reader) {
        guard let current = reader.current, page >= 0, page < current.pageCount,
            let p = current.page(at: page), let clip = reader.clip
        else { return }
        let pdf = reader.pdf
        if pdf.currentPage !== p { pdf.go(to: p) }
        let target = CGPoint(x: pdf.bounds.midX, y: pdf.bounds.height * relativeY)
        let seen = clip.convert(pdf.convert(point, from: p), from: pdf)
        let desired = clip.convert(target, from: pdf)
        var frame = clip.bounds
        frame.origin.x += seen.x - desired.x
        frame.origin.y += seen.y - desired.y
        guard frame.minX.isFinite, frame.minY.isFinite else { return }
        let origin = clip.constrainBoundsRect(frame).origin
        clip.scroll(to: origin)
        clip.enclosingScrollView?.reflectScrolledClipView(clip)
    }
}

final class ReadingTrail {
    var back = [ReadingPosition]()
    var forward = [ReadingPosition]()
    var busy = false

    func reset() {
        back.removeAll()
        forward.removeAll()
    }

    /// Suppress nested PDFKit calls (go(to:selection) may also call
    /// go(to:rect,on:)) and programmatic relayouts.
    func silent(_ operation: () -> Void) {
        let old = busy
        busy = true
        defer { busy = old }
        operation()
    }

    func visit(_ reader: Reader, _ operation: () -> Void) {
        guard !busy, !reader.preview, let before = ReadingPosition(reader) else {
            operation()
            return
        }
        silent(operation)
        guard let after = ReadingPosition(reader), !before.near(after) else { return }
        back.append(before)
        if back.count > 100 { back.removeFirst() }
        forward.removeAll()
        reader.historyChanged()
    }

    func step(_ reader: Reader, backwards: Bool) {
        guard let before = ReadingPosition(reader) else { return }
        while let target = backwards ? back.popLast() : forward.popLast() {
            guard let d = reader.current, target.page < d.pageCount, !target.near(before) else { continue }
            if backwards { forward.append(before) } else { back.append(before) }
            silent { target.restore(in: reader) }
            break
        }
        reader.metrics()
        reader.historyChanged()
    }
}

/// Page entry belongs to the page counter. Keep the rest of the document
/// available while typing and report invalid numbers in place.
final class ReadingPageChooser: NSViewController, NSTextFieldDelegate {
    private weak var reader: Reader?
    private let field = NSTextField()
    private let submit = Tool("arrow.right", "", "跳转") {}
    private var candidate: Int? {
        let input = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = Int(input), let document = reader?.current, page > 0, page <= document.pageCount else {
            return nil
        }
        return page - 1
    }
    init(_ reader: Reader) {
        self.reader = reader
        super.init(nibName: nil, bundle: nil)
        view = NSView(frame: NSRect(x: 0, y: 0, width: 215, height: 54))
        field.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        field.alignment = .center
        field.bezelStyle = .roundedBezel
        field.stringValue = String(reader.number + 1)
        field.setAccessibilityLabel("页码")
        field.target = self
        field.action = #selector(confirmJump)
        field.delegate = self
        field.frame = NSRect(x: 12, y: 14, width: 80, height: 26)
        let total = label("/ \(reader.current?.pageCount ?? 0) 页", 13, .regular, .secondaryLabelColor)
        let totalH = ceil(total.intrinsicContentSize.height)
        total.frame = NSRect(x: 99, y: floor(27 - totalH / 2), width: 74, height: totalH)
        submit.strong = true
        submit.frame = NSRect(x: 175, y: 13, width: 28, height: 28)
        submit.handler = { [weak self] in self?.confirmJump() }
        view.addSubview(field)
        view.addSubview(total)
        view.addSubview(submit)
    }
    required init?(coder: NSCoder) { fatalError() }

    func selectPageNumber() {
        view.window?.makeFirstResponder(field)
        field.selectText(nil)
    }

    func controlTextDidChange(_ obj: Notification) {
        let valid = candidate != nil
        submit.isEnabled = valid
        field.textColor = valid ? .labelColor : .systemRed
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            reader?.pagePopup.close()
            return true
        }
        return false
    }
    @objc private func confirmJump() {
        guard let index = candidate, let reader else {
            selectPageNumber()
            return
        }
        reader.pagePopup.close()
        reader.go(index)
        reader.window?.makeFirstResponder(reader.pdf)
    }
}
