import AppKit
import PDFKit
import WebKit

// One source line wrapping across two pages, a deferred float, then a
// breakable amsmath display whose rows share the closing tag in SyncTeX.
@MainActor func checkTeXCenters(_ desk: Desk, _ qa: URL) async throws {
    let file = qa.appendingPathComponent("center.tex")
    var lines = [
        "\\documentclass{article}", "\\usepackage{amsmath}", "\\allowdisplaybreaks[4]",
        "\\begin{document}", "\\section*{Center}",
    ]
    for n in 1...19 { lines.append("Line \(n) ordinary body.\\par") }
    let paragraph = lines.count + 1
    lines.append("TestLong " + String(repeating: "A quiet stream flows from the left to the right. ", count: 78) + "\\par")
    let figure = lines.count + 3
    lines += ["\\begin{figure}[htbp]", "\\centering", "\\rule{.75\\linewidth}{275pt}",
        "\\caption{Tall shape}", "\\end{figure}"]
    for n in 1...27 { lines.append("After \(n) ordinary body.\\par") }
    lines.append("\\begin{align}")
    let first = lines.count + 1
    for n in 1...63 { lines.append("X_{\(n)} &= 1 + \(n)" + (n < 63 ? " \\\\" : "")) }
    let end = lines.count + 1
    lines.append("\\end{align}")
    for n in 1...31 { lines.append("End \(n) ordinary body.\\par") }
    lines.append("\\end{document}")
    try lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    guard let doc = desk.open(file), let editor = doc.editor, let r = editor.reader else {
        return test(false, "open TeX center fixture")
    }
    defer { desk.close(doc) }
    if !editor.linked { editor.toggleLink() }
    editor.compiler = .pdf
    editor.build()
    func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    for _ in 0..<150 where editor.busy || !editor.ready { await pause(100) }
    guard let product = editor.product, let pdf = r.current else {
        return test(false, "compile center fixture \(editor.issue)")
    }
    await pause(180)
    let table = TeXScrollIndex(product)
    guard let early = table.forward(paragraph, fraction: 0.22),
        let late = table.forward(paragraph, fraction: 0.8),
        let image = table.forward(figure, fraction: 0.5),
        let sheet = pdf.page(at: late.0)
    else { return test(false, "tall figure and multi-page paragraph have geometry") }
    test(early.0 < late.0 && image.0 > late.0 && image.1.height > 260,
        "long source line reaches both pages and the delayed figure retains its full height")
    let equations = (first..<end).compactMap { table.forward($0, fraction: 0.5) }
    test(equations.count == 63 && Set(equations.map(\.0)).count >= 2 &&
        equations.enumerated().allSatisfy { i, row in
            table.backward(end, page: row.0, y: row.1.minY - row.1.height / 2).line == first + i
        }, "all 63 rows of a split equation map back across the page break")
    func offset(_ page: PDFPage, _ point: CGPoint) -> CGFloat {
        guard let clip = r.clip else { return .infinity }
        let seen = clip.convert(r.pdf.convert(point, from: page), from: r.pdf)
        return seen.y - clip.bounds.midY
    }
    // Center the 80% point of the wrapped CodeMirror block by a real DOM scroll.
    editor.jump(paragraph, fraction: 0.8)
    await pause(150)
    let geometry = """
        const s=document.querySelector('.cm-scroller')
        const block=[...s.querySelectorAll('.cm-line')].find(l=>l.textContent.startsWith('TestLong'))
        if(!block)return -1
        const box=block.getBoundingClientRect()
        const middle=s.getBoundingClientRect().top+s.clientHeight/2
        """
    _ = try await editor.web.evaluateJavaScript("""
        (()=>{ \(geometry)
          s.dispatchEvent(new WheelEvent('wheel',{deltaY:10}))
          s.scrollTop+=box.top+box.height*.8-middle
          s.dispatchEvent(new Event('scroll'))
          return box.height
        })()
        """)
    await pause(200)
    let error = offset(sheet, CGPoint(x: late.1.midX, y: sheet.bounds(for: .mediaBox).maxY - late.1.minY + late.1.height / 2))
    trace("TeX source center → PDF error \(error) pt")
    test(abs(error) < 40, "center follows the wrapped part of a long paragraph")
    guard let anchor = table.points.first(where: { Int($0[0]) == paragraph && $0[2] > 0.22 }),
        let ratio = r.viewport?.ratio, ratio < 1
    else { return test(false, "visible paragraph anchor for reverse scroll") }
    r.suppression = .distantPast
    r.scrollPreview(to: (anchor[1] - ratio / 2) / (1 - ratio))
    await pause(220)
    let fraction = try await editor.web.evaluateJavaScript(
        "(()=>{ \(geometry) \nreturn (middle-box.top)/box.height })()") as? Double ?? -1
    trace("TeX PDF center → source \(fraction) expected \(anchor[2])")
    test(abs(fraction - anchor[2]) < 0.05, "reverse sync centers the correct part of a wrapped paragraph")
    r.reverse?(late.0, CGPoint(x: late.1.midX, y: sheet.bounds(for: .mediaBox).maxY - late.1.minY + late.1.height / 2))
    await pause(300)
    let jumped = try await editor.web.evaluateJavaScript(
        "(()=>{ \(geometry) \nreturn (middle-box.top)/box.height })()") as? Double ?? -1
    test(abs(jumped - 0.8) < 0.06, "SyncTeX reverse jump centers the clicked part of the paragraph")
    if equations.count == 63, let sheet = pdf.page(at: equations[52].0) {
        let (number, box) = equations[52]
        r.reverse?(number, CGPoint(x: box.midX, y: sheet.bounds(for: .mediaBox).maxY - box.minY + box.height / 2))
        await pause(300)
        let selection = try await editor.web.evaluateJavaScript("String(window.getSelection())") as? String
        test(selection?.contains("X_{53}") == true, "SyncTeX returns to the clicked equation on the later page")
    }
    editor.receive(["type": "jump", "line": figure, "column": 2])
    await pause(200)
    if let (page, rect) = r.focusRect {
        test(page === pdf.page(at: image.0) && rect.height > 260
            && abs(offset(page, CGPoint(x: rect.midX, y: rect.midY))) < 2,
            "a direct jump centers the actual floating figure")
    } else { test(false, "direct jump to a floating figure") }
}
