import AppKit
import CoreText
import PDFKit

// TeX can paint its small left-margin numbers after the whole body row.
private func numberedPaper(leading: Bool = false, labels: Bool = true, delimiter: Bool = false) -> Data {
    let data = NSMutableData()
    var box = CGRect(x: 0, y: 0, width: 440, height: 360)
    let context = CGContext(consumer: CGDataConsumer(data: data)!, mediaBox: &box, nil)!
    func write(_ string: String, font: String, size: CGFloat, x: CGFloat, y: CGFloat) {
        let font = CTFontCreateWithName(font as CFString, size, nil)
        let text = NSAttributedString(string: string, attributes: [.font: font])
        context.textPosition = CGPoint(x: x, y: y)
        CTLineDraw(CTLineCreateWithAttributedString(text), context)
    }
    for page in 0...1 {
        context.beginPDFPage(nil)
        for j in 0...2 {
            let y = 280 - CGFloat(j) * 28
            let body = ["正文标题运动规律", "试验中保留数字2024", "第六次测量，速度为零"][j]
            func label() { write("\(429 + 3 * page + j)", font: "TimesNewRomanPSMT", size: 7, x: 42, y: y) }
            if labels && leading { label() }
            write(body, font: "PingFangSC-Regular", size: 14, x: j == 1 ? 90 : 70, y: y)
            if delimiter && j == 0 { write("|", font: "Courier", size: 14, x: 182, y: y) }
            if labels && !leading { label() }
        }
        context.endPDFPage()
    }
    context.closePDF()
    return data as Data
}

// Give only the delimiter font a math extension font's very deep descent.
// Keep the stream, printed glyphs and cross-reference offsets intact.
private func mathPaper(labels: Bool, leading: Bool) -> Data? {
    var pdf = numberedPaper(leading: leading, labels: labels, delimiter: true)
    guard let font = pdf.range(of: Data("+Courier /Flags".utf8)),
        let field = pdf.range(of: Data("/Descent ".utf8), in: font.upperBound..<pdf.endIndex),
        let end = pdf[field.upperBound...].firstIndex(of: UInt8(ascii: "/"))
    else { return nil }
    let span = field.upperBound..<end
    guard (5...10).contains(span.count) else { return nil }
    pdf.replaceSubrange(span, with: "-3009".padding(toLength: span.count, withPad: " ", startingAt: 0).utf8)
    return pdf
}

@MainActor private func checkMathSelection(_ reader: Reader, labels: Bool, leading: Bool) {
    let mode = !labels ? "plain" : (leading ? "leading labels" : "trailing labels")
    guard let data = mathPaper(labels: labels, leading: leading), reader.load(data),
        let page = reader.current?.page(at: 0), let text = page.string as NSString?
    else { return test(false, "math font fixture (\(mode))") }
    let view = reader.pdf
    let next = text.range(of: "试验中")
    guard next.location != NSNotFound, let other = page.selection(for: next) else {
        return test(false, "math font neighboring row")
    }
    let neighbor = other.bounds(for: page)
    for phrase in ["正", "正文标题", "标题运动"] + (labels ? [] : ["|"]) {
        let range = text.range(of: phrase)
        guard range.location != NSNotFound, let raw = page.selection(for: range) else {
            return test(false, "math font substring")
        }
        let box = raw.bounds(for: page)
        view.currentSelection = raw
        guard let selected = view.currentSelection else { return test(false, "math font selection") }
        let fixed = selected.bounds(for: page)
        test(box.minY < neighbor.maxY && fixed.minY > neighbor.maxY && fixed.minY < 280
            && fixed.maxY > 290 && fixed.height < 25 && fixed.minX == box.minX && fixed.maxX == box.maxX,
            "delimiter on the same row does not extend \(phrase) into the next line (\(mode))")
        // PDFKit can include a line feed in the last character's native
        // range even though the selected string excludes it.
        test(selected.string == phrase && selected.attributedString?.string == phrase
            && selected.range(at: 0, on: page) == raw.range(at: 0, on: page)
            && (selected.copy() as? PDFSelection)?.bounds(for: page) == fixed,
            "height correction preserves \(phrase) text and range (\(mode))")
    }
    let interior = text.range(of: "标题")
    let range = NSRange(location: interior.location, length: NSMaxRange(next) - interior.location)
    let both = page.selection(for: range)
    view.currentSelection = both
    let rows = view.currentSelection?.selectionsByLine().map { $0.bounds(for: page) } ?? []
    test(rows.count == 2 && rows[0].minY > rows[1].maxY && rows[1] == neighbor,
        "an intentional two-line selection keeps both lines distinct (\(mode))")
    if !labels {
        test(view.currentSelection?.string == both?.string
            && view.currentSelection?.attributedString?.string == both?.attributedString?.string,
            "correcting unnumbered lines preserves native line breaks and text")
        view.currentSelection = page.selection(for: interior)
        let fixed = view.currentSelection?.bounds(for: page)
        reader.pin()
        test(fixed != nil && reader.pins.cards.first?.rect == fixed, "a pin excludes the neighboring line")
        reader.pins.cards.first?.close.handler?()
        view.currentSelection = page.selection(for: interior)
        reader.highlight()
        let mark = page.annotations.first { $0.type == "Highlight" }
        test(mark?.bounds == fixed && mark?.quadrilateralPoints?.count == 4,
            "a PDF highlight uses the corrected math line height")
    }
}

@MainActor private func checkMarginNumbers(_ reader: Reader, _ page: PDFPage, postDrag: Bool = false) {
    let view = reader.pdf
    let index = ReadingSelectionIndex()
    let top = CGPoint(x: 47, y: 282)
    let bottom = CGPoint(x: 47, y: 226)
    guard let window = view.window, let next = page.document?.page(at: 1),
        let anchor = index.beginNumbers(on: page, at: bottom, in: reader),
        index.beginNumbers(on: page, at: top, in: reader) != nil
    else {
        test(false, "detect both ends of a numbered margin")
        return
    }
    test(
        index.beginNumbers(on: page, at: CGPoint(x: 71, y: 282), in: reader) == nil
            && index.beginNumbers(on: page, at: CGPoint(x: 47, y: 268), in: reader) == nil,
        "a body letter or the space between numbers does not start a margin selection")
    let middle = CGPoint(x: 47, y: 254)
    let span = index.numbers(anchor, through: next, at: middle, in: reader)
    let reverse = index.beginNumbers(on: next, at: middle, in: reader).flatMap {
        index.numbers($0, through: page, at: bottom, in: reader)
    }
    test(
        span?.string == "431\n432\n433" && reverse?.string == span?.string && span?.pages.count == 2,
        "margin selections flow in reading order in either direction across pages")
    func event(_ type: NSEvent.EventType, _ point: CGPoint, _ count: Int = 1) -> NSEvent {
        let position = view.convert(view.convert(point, from: page), to: nil)
        return NSEvent.mouseEvent(
            with: type, location: position, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: count, pressure: 1)!
    }
    view.mouseDown(with: event(.leftMouseDown, top, 2))
    view.mouseUp(with: event(.leftMouseUp, top, 2))
    let box = view.currentSelection?.bounds(for: page) ?? .zero
    test(
        view.currentSelection?.string == "429" && abs(box.minX - 42) < 1
            && abs(box.width - 10.5) < 1 && box.height < 9 && box.contains(top),
        "a double click selects one small printed number with its own bounds")
    if let label = (page.string as NSString?)?.range(of: "429"), label.location != NSNotFound {
        view.currentSelection = page.selection(for: NSRange(location: label.location + 1, length: 1))
        let digit = view.currentSelection?.bounds(for: page) ?? .zero
        test(
            view.currentSelection?.string == "2" && abs(digit.width - 3.5) < 1 && digit.contains(top),
            "a native partial selection uses just the selected digit's cell")
    }
    view.mouseDown(with: event(.leftMouseDown, top))
    if let escape = NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 1,
        windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
        charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)
    {
        view.keyDown(with: escape)
        test(
            !view.selectingNumbers && view.currentSelection == nil && reader.floatBar.isHidden,
            "Escape cancels a number drag before release")
    }
    for (start, finish) in [(top, bottom), (bottom, top)] {
        view.mouseDown(with: event(.leftMouseDown, start))
        view.mouseDragged(with: event(.leftMouseDragged, CGPoint(x: 104, y: finish.y)))
        test(
            view.selectingNumbers && reader.floatBar.isHidden
                && view.currentSelection?.string == "429\n430\n431",
            "a margin drag stays in the column even when the pointer strays into body text")
        view.mouseUp(with: event(.leftMouseUp, finish))
        guard let selection = view.currentSelection as? PaperSelection else {
            test(false, "keep the number selection on mouse up")
            return
        }
        let rect = reader.scrollHost.convert(view.convert(selection.bounds(for: page), from: page), from: view)
        test(
            !view.selectingNumbers && selection.onlyNumbers && selection.selectionsByLine().count == 3
                && !reader.floatBar.isHidden && reader.floatBar.frame.maxX < rect.minX,
            "the toolbar leaves the selected numbers visible on release")
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        test(
            selection.write(to: board) && board.string(forType: .string) == "429\n430\n431",
            "copying a margin selection keeps only the printed numbers and line breaks")
    }
    reader.clearPDFSelection()
    if postDrag {
        // The PDFKit page subview must not take the gesture before the canvas sees it.
        for mouse in [
            event(.leftMouseDown, top), event(.leftMouseDragged, bottom), event(.leftMouseUp, bottom),
        ] {
            NSApp.postEvent(mouse, atStart: false)
        }
    }
}

@MainActor func checkReadingSelection(_ desk: Desk, then done: @escaping () -> Void) {
    let reader = Reader()
    let responder = desk.window.firstResponder
    reader.frame = desk.split.bounds
    desk.root.addSubview(reader)
    checkMathSelection(reader, labels: true, leading: false)
    checkMathSelection(reader, labels: true, leading: true)
    checkMathSelection(reader, labels: false, leading: false)
    checkNumberedText(reader)
    if reader.load(numberedPaper(leading: true)), let first = reader.current?.page(at: 0),
        let raw = first.selection(for: NSRange(location: 0, length: first.numberOfCharacters))
    {
        reader.fit("page")
        reader.pdf.currentSelection = raw
        test(
            reader.pdf.currentSelection?.string == "正文标题运动规律\n试验中保留数字2024\n第六次测量，速度为零",
            "a PDF with labels stored before body text also keeps the body clean")
        checkMarginNumbers(reader, first, postDrag: true)
    } else {
        test(false, "load a fixture with numbers before body text")
    }
    later(0.12) {
        test(
            reader.pdf.currentSelection?.string == "429\n430\n431" && !reader.pdf.selectingNumbers,
            "the window delivers an entire margin drag to the canvas")
        reader.removeFromSuperview()
        desk.window.makeFirstResponder(responder)
        done()
    }
}

@MainActor private func checkNumberedText(_ reader: Reader) {
    let view = reader.pdf
    guard reader.load(numberedPaper()), let document = reader.current, let page = document.page(at: 0),
        let text = page.string as NSString?
    else {
        test(false, "load numbered paper fixture")
        return
    }
    reader.layoutSubtreeIfNeeded()
    reader.fit("page")
    let end = text.range(of: "第六次")
    guard end.location != NSNotFound,
        let raw = page.selection(for: NSRange(location: 0, length: NSMaxRange(end)))
    else {
        test(false, "select across three lines in numbered paper")
        return
    }
    let expected = "正文标题运动规律\n试验中保留数字2024\n第六次"
    view.currentSelection = raw
    guard let selected = view.currentSelection, selected.pages.first === page else {
        test(false, "numbered PDF text can be selected")
        return
    }
    let rects = selected.selectionsByLine().map { $0.bounds(for: page) }
    test(
        selected.string == expected && selected.attributedString?.string == expected,
        "a numeric body suffix, partial last line and two newlines survive stripping the margin labels")
    test(
        rects.count == 3 && abs(rects[0].minX - 70) < 1 && abs(rects[0].maxX - 182) < 1
            && abs(rects[1].minX - 90) < 1 && rects[1].maxX > 219 && abs(rects[2].maxX - 112) < 1,
        "selection follows the indent, final glyph and partial last line")
    if let corrected = selected as? PaperSelection {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        test(
            corrected.write(to: board) && board.string(forType: .string) == expected,
            "pasteboard includes line breaks without the small numbers")
        let copy = corrected.copy() as? PDFSelection
        test(
            copy?.string == expected && copy?.bounds(for: page) == selected.bounds(for: page),
            "native selection copies retain corrected text and geometry")
    }
    var quote = ""
    reader.excerpt = { text, _ in quote = text }
    reader.quote()
    test(
        quote == expected && view.currentSelection == nil && reader.overlay.layer?.compositingFilter == nil,
        "excerpt uses the same text, then clears the corrected ink")

    let last = text.range(of: "律")
    view.currentSelection = page.selection(for: last)
    let cell = view.currentSelection?.bounds(for: page) ?? .zero
    test(
        abs(cell.minX - 168) < 1 && abs(cell.width - 14) < 1,
        "selecting the trailing letter alone highlights only that cell")
    let index = ReadingSelectionIndex()
    let a = CGPoint(x: 169, y: 286)
    let b = CGPoint(x: 182, y: 286)
    test(
        index.lastLetter(on: page, from: a, to: b, in: reader)?.string == "律"
            && index.lastLetter(on: page, from: b, to: a, in: reader)?.string == "律"
            && index.lastLetter(on: page, from: a, to: a, in: reader) == nil,
        "both drag directions can reach a cell PDFKit misses, without selecting on click")
    if let ordinary = page.selection(for: text.range(of: "2024")) {
        view.currentSelection = ordinary
        test(view.currentSelection?.string == "2024", "selecting a year excludes the adjacent margin label")
    }
    if let next = document.page(at: 1),
        let first = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters)),
        let second = next.selection(for: NSRange(location: 0, length: NSMaxRange(end)))
    {
        let both = PDFSelection(document: document)
        both.add([first, second])
        view.currentSelection = both
        test(
            view.currentSelection?.string == expected + "测量，速度为零\n" + expected
                && view.currentSelection?.pages.count == 2
                && view.currentSelection?.bounds(for: next) == selected.bounds(for: page),
            "each page keeps its own geometry and text during a cross-page selection")
    }
    checkMarginNumbers(reader, page)
    view.selectAll(nil)
    test(
        view.currentSelection?.pages.count == 2 && !(view.currentSelection is PaperSelection),
        "explicit Select All keeps native whole-document semantics")
    let interior = page.selection(for: text.range(of: "中保留"))
    view.currentSelection = interior
    test(
        interior != nil && view.currentSelection === interior && reader.overlay.layer?.compositingFilter == nil,
        "ordinary selections keep PDFKit tracking and drawing")
    view.currentSelection = raw
    reader.pin()
    test(
        reader.pins.cards.first?.rect == selected.bounds(for: page),
        "a text pin captures the same body column as the selection")
    view.currentSelection = raw
    reader.highlight()
    let mark = page.annotations.first { $0.type == "Highlight" }
    test(
        mark?.bounds == selected.bounds(for: page) && mark?.quadrilateralPoints?.count == rects.count * 4,
        "persistent highlights use the same corrected line rectangles")
}
