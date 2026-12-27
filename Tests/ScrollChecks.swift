import AppKit
import PDFKit
import WebKit

@MainActor func checkLongTeX(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    let file = qa.appendingPathComponent("continuous.tex")
    var document = "\\documentclass{article}\n\\begin{document}\n"
    for page in 1...120 {
        document += "\\section*{Page \(page)}\n"
        for line in 1...21 {
            document += "Paragraph \(line) on page \(page). Measured force and flow velocity.\\par\n"
        }
        document += "\\newpage\n"
    }
    document += "\\end{document}\n"
    try! document.write(to: file, atomically: true, encoding: .utf8)
    guard let doc = desk.open(file), let editor = doc.editor else { exit(5) }
    // The fixture has a stable path, so a previous run can restore its view preferences.
    if !editor.linked { editor.toggleLink() }
    editor.compiler = .pdf
    editor.build()
    @MainActor func checkReady(_ attempts: Int) {
        if attempts > 0 && (editor.busy || !editor.ready) {
            later(0.2) { checkReady(attempts - 1) }
            return
        }
        test(editor.reader?.current?.pageCount == 120 && editor.exportReady, "120-page pdfLaTeX project")
        checkContinuousScroll(editor, long: true) {
            checkTeXRefresh(editor) {
                desk.close(doc)
                Task { @MainActor in
                    do { try await checkTeXCenters(desk, qa) }
                    catch { test(false, "TeX center checks \(error)") }
                    do { try await checkTeXSave(desk, qa) }
                    catch { test(false, "TeX save checks \(error)") }
                    done()
                }
            }
        }
    }
    checkReady(100)
}

// Edit the visible chapter through CodeMirror, including the debounce and
// SyncTeX handoff. Restore the original wording with a second live build.
@MainActor private func checkTeXRefresh(_ editor: Editor, then done: @escaping () -> Void) {
    guard let reader = editor.reader else { return done() }
    let original = editor.text
    let page = reader.number
    let range = (original as NSString).range(of: "Paragraph 10 on page \(page + 1).")
    guard range.location != NSNotFound else {
        test(false, "live preview fixture")
        return done()
    }
    editor.live = true
    func edit(_ word: String, then next: @escaping () -> Void) {
        let old = reader.pdf
        var position = ReadingPosition(reader)
        let scale = old.scaleFactor
        let mode = old.displayMode
        editor.web.evaluateJavaScript(
            "clio.replaceRangeText(\(range.location),\(range.location + 9),'\(word)')")
        func poll(_ remaining: Int) {
            if reader.pdf === old && remaining > 0 {
                if editor.linked { position = ReadingPosition(reader) }
                later(0.01) { poll(remaining - 1) }
                return
            }
            let canvas = reader.pdf
            let stack = reader.scrollHost.subviews.compactMap { $0 as? PageCanvas }
            test(stack.count == 2 && stack.first === canvas && stack.last === old && old.host == nil
                && old.hitTest(CGPoint(x: 50, y: 50)) == nil && canvas.host === reader,
                "TeX preview keeps the old paper above the incoming tiles without intercepting input")
            test(editor.exportReady && reader.current?.page(at: page)?.string?.contains("\(word) 10") == true,
                "TeX preview receives the new text after an automatic rebuild")
            let started = CACurrentMediaTime()
            func settled(_ attempts: Int) {
                if old.superview != nil && attempts > 0 {
                    later(0.02) { settled(attempts - 1) }
                    return
                }
                trace("TeX preview handoff \(Int((CACurrentMediaTime() - started) * 1000)) ms")
                test(old.superview == nil && old.document == nil && canvas.superview === reader.scrollHost
                    && canvas === reader.pdf, "TeX preview retires the old PDF after visible tiles draw")
                test(abs(scale - canvas.scaleFactor) < 0.001 && mode == canvas.displayMode && !editor.previewHasFocus,
                    "TeX preview preserves zoom, layout and source focus")
                test(ReadingPosition(reader).map { position?.near($0) == true } == true,
                    editor.linked ? "linked TeX preview stays put across a live rebuild"
                        : "unlinked TeX preview preserves a cross-page reading position")
                next()
            }
            settled(60)
        }
        poll(1000)
    }
    edit("Rewritten") {
        editor.toggleLink()
        reader.zoom(1.18, absolute: true)
        if let sheet = reader.visiblePage {
            reader.scrollTo(page: sheet, rect: CGRect(x: 260, y: 1, width: 12, height: 4),
                flash: false, recordTrail: false)
        }
        later(0.25) {
            test(reader.pdf.visiblePages.count >= 2, "TeX preview straddles a page break")
            edit("Paragraph") {
                editor.live = false
                editor.toggleLink()
                reader.fit("reading")
                test(editor.text == original, "live source edits round trip through WebKit")
                editor.text = original
                done()
            }
        }
    }
}

@MainActor func checkContinuousScroll(_ editor: Editor, long: Bool = false, then done: @escaping () -> Void) {
    guard let reader = editor.reader, let product = editor.product, let clip = reader.clip else {
        test(false, "preview available for scroll tests")
        done()
        return
    }
    let start = ProcessInfo.processInfo.systemUptime
    let index = TeXScrollIndex(product)
    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
    trace("SyncTeX: \(index.points.count) anchors in \(String(format: "%.1f", elapsed))ms")
    if long {
        test(
            (512...1024).contains(index.points.count) && index.points.last![1] > 0.99,
            "long project uses bounded mapping through final page")
    } else {
        test(
            index.points.count > 10 && index.points.contains { $0[0] == 41 && (0.34...0.55).contains($0[1]) },
            "continuous mapping uses source baselines on page two")
    }
    let getSource =
        "(()=>{const s=document.querySelector('.cm-scroller');return s.scrollTop/(s.scrollHeight-s.clientHeight)})()"
    func scrollSource(_ progress: Double) {
        editor.web.evaluateJavaScript(
            """
            (() => {
                const s = document.querySelector('.cm-scroller')
                const target = \(progress)*(s.scrollHeight-s.clientHeight)
                s.dispatchEvent(new WheelEvent('wheel', {deltaY: target-s.scrollTop}))
                s.scrollTop = target
            })()
            """
        )
    }
    func readSource(_ result: @escaping (Double) -> Void) {
        editor.web.evaluateJavaScript(getSource) { val, _ in result(val as? Double ?? -1) }
    }
    let steps = 16
    func verify(_ samples: [Double], forward: Bool) {
        let moves = zip(samples, samples.dropFirst()).map { ($1 - $0) * (forward ? 1 : -1) }
        let name = forward ? "source → PDF" : "PDF → source"
        trace("TeX \(name) \(samples.map { String(format: "%.3f", $0) }.joined(separator: " "))")
        test(
            moves.filter { $0 > 0.001 }.count >= steps * 3 / 4 && moves.allSatisfy { $0 >= -0.002 },
            "TeX \(name) follows during continuous input without reversing")
        test(moves.allSatisfy { $0 < 3.0 / Double(steps) }, "TeX \(name) avoids page-break spikes")
        test(abs((samples.last ?? -1) - (forward ? 1 : 0)) < 0.004, "TeX \(name) reaches document edge")
        let visible = reader.pdf.visiblePages.map(reader.index)
        let expected = forward ? (reader.current?.pageCount ?? 0) - 1 : 0
        test(visible.contains(expected), "TeX \(name) reaches the intended PDF page")
    }
    func finish() {
        editor.toggleLink()
        scrollSource(0.7)
        later(0.15) {
            test((reader.viewport?.progress ?? 1) < 0.004, "unlinking stops automatic PDF scrolling")
            editor.toggleLink()
            scrollSource(0.45)
            later(0.16) {
                let before = reader.viewport?.progress ?? -1
                editor.web.evaluateJavaScript(
                    """
                    (() => {
                        const s = document.querySelector('.cm-scroller')
                        s.dispatchEvent(new WheelEvent('wheel', {deltaY: 6}))
                        s.scrollTop += 6
                    })()
                    """)
                later(0.11) {
                    let after = reader.viewport?.progress ?? -1
                    trace("TeX sub-line PDF progress \(before) -> \(after)")
                    test(before > 0 && after > before && after - before < 0.04, "TeX follows sub-line movement")
                    done()
                }
            }
        }
    }
    func run(_ forward: Bool, _ samples: [Double]) {
        let n = samples.count
        guard n <= steps else {
            verify(samples, forward: forward)
            if forward { run(false, []) } else { finish() }
            return
        }
        let fraction = Double(n) / Double(steps)
        if forward {
            scrollSource(fraction)
        } else {
            let rect = clip.documentRect
            let y = rect.minY + (clip.isFlipped ? 1 - fraction : fraction) * (rect.height - clip.bounds.height)
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: y))
        }
        // Send events faster than either old pause threshold. Allow a final frame to settle.
        later(n == steps ? 0.12 : 0.038) {
            if forward {
                run(true, samples + [reader.viewport?.progress ?? -1])
            } else {
                readSource { value in run(false, samples + [value]) }
            }
        }
    }
    later(0.2) { run(true, []) }
}
