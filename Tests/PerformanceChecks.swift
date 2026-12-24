import AppKit
import PDFKit
import WebKit

// End-to-end timings, including the editor's scheduling delay. Do not impose
// device-specific thresholds. Check what actually made it to the preview.
@MainActor func checkPerformance(_ desk: Desk, _ qa: URL) {
    let folder = qa.appendingPathComponent("Throughput", isDirectory: true)
    try! fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent("notes.md")
    var notes = ""
    for i in 1...600 {
        notes +=
            "## 方法\(i)\n\n本节记录第\(i)组试验，比较不同流量和初始条件。$x_{\(i)} = y^2$。"
            + String(repeating: "记录数值变化。", count: 24) + "\n\n"
    }
    notes += "末段"
    try! notes.write(to: file, atomically: true, encoding: .utf8)
    guard let editor = desk.open(file)?.editor else { exit(3) }
    editor.setMode(1)
    @MainActor func measure(_ tries: Int) {
        if !editor.ready && tries > 0 {
            later(0.15) { measure(tries - 1) }
            return
        }
        let script = #"""
            const a=document.querySelector('article'), sleep=n=>new Promise(f=>setTimeout(f,n))
            await sleep(300)
            const first=a.querySelector('.katex'), count=a.querySelectorAll('.katex').length
            const times=[]
            for(let i=0;i<7;i++) {
              const t=performance.now()
              await new Promise((done,reject)=>{
                let timer=setTimeout(()=>reject('preview timeout'),5000)
                const watch=new MutationObserver(()=>{
                  if(!a.lastElementChild.textContent.endsWith('补充'+i)) return
                  watch.disconnect()
                  clearTimeout(timer)
                  times.push(performance.now()-t)
                  done()
                })
                watch.observe(a,{subtree:true,childList:true,characterData:true})
                clio.append('补充'+i)
              })
              await sleep(80)
            }
            const retained=first===a.querySelector('.katex'), length=clio.getText().length
            clio.replaceRangeText(3,5,'中文🌙e\u0301')
            clio.command('undo')
            clio.command('redo')
            await sleep(100)
            const patched=clio.getText()
            const tail='## 对照\n\n- 第一项\n- $b_2$\n\n|A|B|\n|---|---|\n|3|4|\n\n$$\nx+y\n$$'
            clio.create(tail,'md',1,-1)
            const math=a.querySelector('.katex'), table=a.querySelector('table'), row=table.querySelector('tbody tr')
            clio.create('新增首段\n\n'+tail,'md',1,-1)
            const reranged=math===a.querySelector('.katex') && table===a.querySelector('table')
              && +row.dataset.line===10 && +math.closest('li').dataset.line===6
              && +a.lastElementChild.dataset.line===12
            clio.create(tail,'md',1,-1)
            const restored=math===a.querySelector('.katex') && +row.dataset.line===8 && +a.lastElementChild.dataset.line===10
            clio.mode(0)
            clio.append('\n\n仅源码输入')
            await sleep(80)
            const deferred=!a.textContent.includes('仅源码输入')
            clio.mode(1)
            const caughtUp=a.textContent.includes('仅源码输入')
            clio.mode(0)
            clio.append('并立即导出')
            await clio.preparePrint()
            const printed=a.textContent.includes('仅源码输入并立即导出')
            // Shift every widget, then interact with the live DOM. A correct
            // visual layout can still retain callbacks to obsolete offsets.
            const section=s=>'<details>\n<summary>'+s+'</summary>\n\n正文\n\n</details>\n\n'
            const sample='原段落\n\n'+section('甲')+section('乙')+'$$\nx^2\n$$\n\n| A | B |\n|---|---|\n| 1 | 2 |'
            clio.create(sample,'md',0,-3,'md',true)
            await sleep(180)
            clio.replaceRangeText(1,1,'较长的中文输入')
            await sleep(50)
            const buttons=()=>[...document.querySelectorAll('.cm-md-summary-bar')]
            const click=e=>e.dispatchEvent(new MouseEvent('mousedown',{button:0,bubbles:true,cancelable:true}))
            click(buttons()[1])
            await sleep(50)
            const shifted=sample.replace('原','原较长的中文输入')
            const targets=buttons().map(el=>el.getAttribute('aria-expanded')).join(',')==='false,true'
              && Number(document.querySelector('.cm-md-table-wrap').dataset.tableFrom)===shifted.indexOf('| A')
            click(document.querySelector('.cm-md-display-math'))
            await sleep(60)
            const field=document.querySelector('.cm-md-tex-input')
            field.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}))
            field.value='y'
            field.dispatchEvent(new InputEvent('input',{isComposing:true,bubbles:true}))
            let finished=false
            const pending=clio.flushWhenReady(-3,false).then(result=>{finished=true;return result})
            await sleep(40)
            const waiting=!finished
            field.value='y^2'
            field.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true}))
            const exact=waiting && (await pending)?.text===shifted.replace('x^2','y^2')
            const stress='段首测试。\n\n'+'<details>\n<summary>测试</summary>\n\n段内正文。\n\n</details>\n\n'.repeat(2000)
            clio.create(stress,'md',0,-2,'md',true)
            await sleep(280)
            const keys=[]
            for(let n=0;n<24;n++) {
              const t=performance.now()
              clio.replaceRangeText(1,n%2?2:1,n%2?'':'测')
              if(n>=4) keys.push(performance.now()-t)
              await sleep(20)
            }
            return {times,count,retained,length,reranged,restored,deferred,caughtUp,printed,patched,keys,
              stable:clio.getText()===stress,targets,exact}
            """#
        editor.web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            guard case .success(let info as [String: Any]) = result, let times = info["times"] as? [Double]
            else {
                trace("Markdown measurement: \(result)")
                exit(9)
            }
            test(
                times.count == 7 && (info["count"] as? Int) == 600 && info["retained"] as? Bool == true,
                "long Markdown preserves unchanged typeset equations during edits")
            trace(
                "Markdown \(info["length"] ?? "") UTF16, 600 formulas, input→preview ms \(times), median \(times.sorted()[3])"
            )
            test(
                info["reranged"] as? Bool == true && info["restored"] as? Bool == true,
                "inserting and removing lines preserves equations and updates nested source anchors")
            test(
                info["deferred"] as? Bool == true && info["caughtUp"] as? Bool == true
                    && info["printed"] as? Bool == true,
                "source-only mode defers rendering and catches up before preview and print")
            let prefix = notes.replacingCharacters(in: notes.index(notes.startIndex, offsetBy: 3)..<notes.index(notes.startIndex, offsetBy: 5), with: "中文🌙e\u{301}")
            let expected = prefix + (0..<7).map { "补充\($0)" }.joined()
            test(SourceFile.same(info["patched"] as? String, expected) && SourceFile.same(editor.text, expected),
                "large WebKit edits, undo and redo reach Swift with precise UTF-16 offsets")
            test(info["targets"] as? Bool == true, "shifted disclosure and table keep their own targets")
            test(info["exact"] as? Bool == true, "saving a shifted formula waits for the final IME candidate")
            if let keys = info["keys"] as? [Double], keys.count == 20 {
                trace("Writing 2000 disclosures, edit median \(keys.sorted()[10]) ms, p90 \(keys.sorted()[18]) ms")
            }
            test(info["stable"] as? Bool == true, "writing mode keeps exact text through repeated edits in a long document")
            measureProject(desk, folder)
        }
    }
    measure(50)
}

@MainActor private func measureProject(_ desk: Desk, _ folder: URL) {
    let url = folder.appendingPathComponent("speed.tex")
    var text = "\\documentclass{article}\n\\begin{document}\n"
    for i in 1...90 {
        let part = folder.appendingPathComponent("part\(i).tex")
        try! ("Page \(i). " + String(repeating: "A test paragraph. ", count: 70))
            .write(to: part, atomically: true, encoding: .utf8)
        text += "\\input{part\(i).tex}\\newpage\n"
    }
    text += "\\end{document}\n"
    try! text.write(to: url, atomically: true, encoding: .utf8)
    guard let e = desk.open(url)?.editor else { exit(4) }
    e.compiler = .pdf
    let clock = { ProcessInfo.processInfo.systemUptime }
    @MainActor func run(_ index: Int) {
        let previous = e.reader?.current
        let start = clock()
        e.build()
        @MainActor func poll(_ tries: Int) {
            if e.busy && tries > 0 {
                later(0.01) { poll(tries - 1) }
                return
            }
            guard let product = e.product, let r = e.reader, let pdf = r.current, e.exportReady else {
                trace("TeX measurement: \(e.issue)")
                exit(5)
            }
            let ms = Int((clock() - start) * 1000)
            trace("TeX #\(index) preview \(ms) ms, reused PDF \(previous === pdf)")
            test(
                pdf.pageCount == 90 && product.inputs.submissionFiles.count == 91,
                "TeX 90-page project #\(index)")
            if index == 0 {
                let start = clock()
                for _ in 0..<20 { e.pollProject() }
                trace("20 project polls: \((clock() - start) * 1000) ms on main thread")
                let changed = e.text + "% revised"
                let t = clock()
                for _ in 0..<100 {
                    _ = product.inputs.matches(
                        source: url, text: changed, compiler: .pdf, main: nil, others: [:])
                }
                trace("100 dirty checks: \((clock() - t) * 1000) ms")
                run(1)
            } else if index == 1 {
                test(previous === pdf, "identical build preserves current PDF document and page tiles")
                e.text = text.replacingOccurrences(
                    of: "\\begin{document}", with: "\\begin{document}\nUpdated. ")
                run(2)
            } else {
                test(
                    previous !== pdf && pdf.page(at: 0)?.string?.contains("Updated") == true,
                    "TeX edit updates live preview")
                let part = folder.appendingPathComponent("part33.tex")
                try! "Externally replaced chapter.".write(to: part, atomically: true, encoding: .utf8)
                test(!e.exportReady, "changed dependency blocks export before the next background poll")
                e.live = true
                e.pollProject()
                @MainActor func verifyExternal(_ left: Int) {
                    if left > 0 && (e.busy || e.product?.snapshot === product.snapshot) {
                        later(0.08) { verifyExternal(left - 1) }
                        return
                    }
                    test(
                        e.exportReady && r.current?.page(at: 32)?.string?.contains("Externally") == true,
                        "background checks discover dependencies and recompile changed chapters")
                    if let data = e.product?.data {
                        measurePDF(desk, folder, data)
                    } else {
                        test(false, "PDF timing fixture")
                    }
                    measureIndex(folder)
                    endChecks()
                }
                verifyExternal(125)
            }
        }
        poll(2500)
    }
    run(0)
}

// Measure the synchronous work that blocks input. Tile preservation is a
// separate assertion: short timings alone can hide visual flashing.
@MainActor private func measurePDF(_ desk: Desk, _ folder: URL, _ data: Data) {
    let url = folder.appendingPathComponent("timing.pdf")
    do {
        try data.write(to: url, options: .atomic)
        let start = ProcessInfo.processInfo.systemUptime
        guard let tab = desk.open(url), let r = tab.reader, let original = r.current,
            let page = original.page(at: 0), original.pageCount == 90
        else { throw TeXFailure("90页PDF未打开") }
        let opened = ProcessInfo.processInfo.systemUptime - start
        let count = page.annotations.count
        r.toggleEditing()
        r.editSession.selectTool("square")
        for i in 0..<10 {
            let rect = CGRect(x: 60 + i * 22, y: 405, width: 16, height: 16)
            r.editSession.commitNewAnnotation(
                PDFAnnotation(bounds: rect, forType: .square, withProperties: nil), on: page)
        }
        let t = ProcessInfo.processInfo.systemUptime
        var replacements = 0
        for redo in [false, true] {
            for _ in 0..<10 {
                let prior = r.current
                r.undo(redo)
                if r.current !== prior { replacements += 1 }
            }
            test(
                r.current?.page(at: 0)?.annotations.count == count + (redo ? 10 : 0),
                redo ? "90-page PDF redo restores all shapes" : "90-page PDF undo removes only the new shapes")
        }
        let ms = (ProcessInfo.processInfo.systemUptime - t) * 1000
        trace(
            "PDF 90 pages: open \(opened * 1000) ms, 10 undo + 10 redo \(ms) ms, document replacements \(replacements)"
        )
        test(
            replacements == 0 && r.current === original && original.page(at: 0) === page,
            "drawing history preserves live PDF and page tiles")
        r.editSession.selectTool("erase")
        let canvas = r.pdf.documentView
        let startErase = CACurrentMediaTime()
        for i in [4, 0, 8, 1, 7, 5, 2, 9, 3, 6] {
            let pt = r.pdf.convert(CGPoint(x: 60 + i * 22, y: 413), from: page)
            r.updateEditHover(at: pt)
            r.start(pt, 1)
            r.end()
        }
        let eraseMS = (CACurrentMediaTime() - startErase) * 1000
        let removed = r.drawing.marks.isEmpty && r.liveMarks.isEmpty && page.annotations.count == count
        for _ in 0..<10 { r.undo() }
        trace("PDF 90 pages: ten erasures in \(eraseMS) ms")
        test(removed && r.liveMarks.count == 10 && r.current === original
            && r.pdf.documentView === canvas && r.drawing.marks.count == 10
            && r.liveMarks.map(\.bounds.minX) == (0..<10).map { CGFloat(60 + $0 * 22) },
            "ten nonsequential erasures and undos preserve the PDF, drawing order and tiles")
        let snapshot = r.drawing
        let merged = try r.completePDF()
        r.undo()
        test(
            r.current?.page(at: 0)?.annotations.count == count + 9 && r.liveMarks.count == 9,
            "undo across a merged PDF restores pending strokes")
        r.undo(true)
        test(
            r.bytes == merged && r.liveMarks.isEmpty && (try? snapshot.encoded()) == merged,
            "redo across a merged PDF preserves saved contents")
        r.undo()
        guard let previous = r.current?.page(at: 0) else { throw TeXFailure("页面恢复失败") }
        let next = PDFAnnotation(
            bounds: CGRect(x: 120, y: 80, width: 25, height: 20),
            forType: .circle, withProperties: nil)
        r.editSession.commitNewAnnotation(next, on: previous)
        r.undo()
        r.undo(true)
        test(
            r.future.isEmpty && previous.annotations.last?.type == "Circle"
                && previous.annotations.count == count + 10,
            "branching drawing history restores the new shape without resurrecting a discarded stroke")
        tab.clearDraft()
    } catch { test(false, "PDF measurement: \(error)") }
}

@MainActor private func measureIndex(_ folder: URL) {
    let root = folder.appendingPathComponent("completions-" + UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    do {
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for i in 0..<40 {
            let lines = (0..<25).map { "\\section{章节 \($0)}\\label{ch:\(i):\($0)}" }
            try lines.joined(separator: "\n").write(
                to: root.appendingPathComponent("\(i).tex"), atomically: true, encoding: .utf8)
        }
        let bib = root.appendingPathComponent("library.bib")
        try (0..<1000).map { "@article{k\($0),title={Title \($0)},author={Sample, A},year={2026}}" }
            .joined(separator: "\n").write(to: bib, atomically: true, encoding: .utf8)
        let main = root.appendingPathComponent("main.tex")
        let clock = { ProcessInfo.processInfo.systemUptime }
        var times = [Double]()
        let index = TeXCompletions()
        for i in 0..<5 {
            let start = clock()
            let result = index.scan(rootFolder: root, buffers: [main: "\\label{draft:\(i)}"])
            times.append((clock() - start) * 1000)
            guard let labels = result["labels"] as? [[String: Any]], labels.count == 1001,
                labels.last?["key"] as? String == "draft:\(i)",
                (result["cites"] as? [[String: Any]])?.count == 1000
            else { throw TeXFailure("补全结果不完整") }
        }
        trace("TeX index 40 chapters, 1000 citations: first \(times[0]) ms, updates \(times.dropFirst()) ms")
        test(true, "completion list includes all chapters and the latest buffer")
        try "@article{replacement,title={Replaced}}".write(to: bib, atomically: true, encoding: .utf8)
        let changed = index.scan(rootFolder: root, buffers: [:])
        let citations = changed["cites"] as? [[String: Any]]
        test(
            citations?.count == 1 && citations?.first?["key"] as? String == "replacement",
            "completion index sees an externally replaced bibliography")
        let draft = index.scan(rootFolder: root, buffers: [bib: "@article{draft,title={Working}}"])
        try fm.removeItem(at: root.appendingPathComponent("0.tex"))
        let restored = index.scan(rootFolder: root, buffers: [:])
        test(
            (draft["cites"] as? [[String: Any]])?.first?["key"] as? String == "draft"
                && (restored["cites"] as? [[String: Any]])?.first?["key"] as? String == "replacement"
                && (restored["labels"] as? [[String: Any]])?.count == 975,
            "discarded draft and removed chapter invalidate their cached completions")
    } catch { test(false, "completion index: \(error)") }
}
