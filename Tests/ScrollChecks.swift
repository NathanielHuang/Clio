import AppKit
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
    editor.compiler = .pdf
    editor.build()
    @MainActor func checkReady(_ attempts: Int) {
        if attempts > 0 && (editor.busy || !editor.ready) {
            later(0.2) { checkReady(attempts - 1) }
            return
        }
        test(editor.reader?.current?.pageCount == 120 && editor.exportReady, "120-page pdfLaTeX project")
        checkContinuousScroll(editor, long: true) {
            desk.close(doc)
            done()
        }
    }
    checkReady(100)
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
