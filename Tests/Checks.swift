import AppKit
import PDFKit
import WebKit

func trace(_ str: String) { FileHandle.standardError.write(Data((str + "\n").utf8)) }
var failures = 0
func test(_ ok: Bool, _ name: String) {
    if !ok { failures += 1 }
    trace("\(ok ? "PASS":"FAIL")  " + name)
}
@MainActor func runChecks(_ desk: Desk) {
    if let hist = UserDefaults.standard.stringArray(forKey: "clioRecent"),
        hist.contains(where: { $0.contains("/.build/Checks/") })
    {
        UserDefaults.standard.set(hist.filter { !$0.contains("/.build/Checks/") }, forKey: "clioRecent")
    }
    // Use the same path spelling as opened documents even under /private/tmp.
    let qa = URL(fileURLWithPath: fm.currentDirectoryPath).normalized.appendingPathComponent(
        ".build/Checks", isDirectory: true)
    try! fm.createDirectory(at: qa, withIntermediateDirectories: true)
    let group = ProcessInfo.processInfo.environment["CLIO_CHECK_GROUP"]
    if group == "memory" {
        later(0.25) { checkMemory(desk, qa) { later(0.3) { endChecks() } } }
        return
    }
    if group == "folders" {
        later(0.25) { checkFolders(desk, qa) { later(0.5) { endChecks() } } }
        return
    }
    if group == "performance" {
        checkPerformance(desk, qa)
        return
    }
    if group == "fullscreen" {
        test(
            desk.isWindowChrome(CGPoint(x: 252, y: desk.root.bounds.maxY - 12)),
            "home has a title-bar gesture area")
        desk.sample("pdf")
        later(0.45) { checkFullScreen(desk) }
        return
    }
    if group == "scrolling" {
        desk.sample("md")
        test(desk.active?.editor?.isWriting == true, "Markdown sample opens in Writing mode by default")
        desk.active?.editor?.setMode(1)
        later(0.2) { waitForEditor(40) }
        return
    }
    if group == "files" {
        later(0.2) { checkRefresh(desk, qa) { endChecks() } }
        return
    }
    if group == "reading" {
        desk.sample("pdf")
        later(0.35) {
            guard let r = desk.active?.reader else { exit(7) }
            checkReadingTools(desk, qa, r) {
                readingChecks(r) { endChecks() }
            }
        }
        return
    }
    if group == "drops" || ProcessInfo.processInfo.environment["CLIO_DROP_CHECKS"] == "1" {
        later(0.3) {
            checkFileDrops(desk, qa) { endChecks() }
        }
        return
    }
    if group == "editing" || ProcessInfo.processInfo.environment["CLIO_EDIT_CHECKS"] == "1" {
        desk.sample("pdf")
        later(0.5) {
            guard let r = desk.active?.reader else { exit(6) }
            r.fit("reading")
            if let doc = desk.active { checkStickyNote(doc, r, qa) }
            r.go(1)
            r.toggleEditing()
            editGestureChecks(r, qa: qa)
            trace("Failures: \(failures)")
            exit(failures == 0 ? 0 : 8)
        }
        return
    }
    if group == "workspace" || ProcessInfo.processInfo.environment["CLIO_FOCUSED"] == "1" {
        desk.sample("pdf")
        later(0.5) {
            guard let r = desk.active?.reader else { exit(7) }
            checkWorkspace(desk, qa, r)
            endChecks()
        }
        return
    }
    later(0.2) {
        test(desk.split.arrangedSubviews.first!.frame.width > 600, "welcome")
        checkLibrary(desk, qa) {
            checkRecentGestures(desk, qa) {
                if group == "library" || ProcessInfo.processInfo.environment["CLIO_LIBRARY_CHECKS"] == "1" {
                    trace("Failures: \(failures)")
                    exit(failures == 0 ? 0 : 8)
                }
                checkFileDrops(desk, qa) {
                    checkFolders(desk, qa) {
                        checkMemory(desk,qa) {
                            checkRefresh(desk, qa) {
                                desk.help()
                                waitForGuide(40)
                            }
                        }
                    }
                }
            }
        }
    }
    @MainActor func waitForGuide(_ tries: Int) {
        guard let doc = desk.active, let e = doc.editor else { exit(3) }
        if !e.ready && tries > 0 {
            later(0.1) { waitForGuide(tries - 1) }
            return
        }
        test(e.mode == 2 && doc.sample && !doc.dirty, "guide opens in preview mode from the application bundle")
        e.web.evaluateJavaScript("Array.from(document.querySelectorAll('article a'),a=>a.getAttribute('href'))")
        { value, _ in
            let links = (value as? [String]) ?? []
            test(
                links.count == 3
                    && links.allSatisfy { link in
                        guard let url = URL(string: link, relativeTo: doc.file?.folder) else { return false }
                        return fm.fileExists(atPath: url.path)
                    }, "all three guide links lead to bundled samples")
            desk.close(doc)
            desk.sample("md")
            test(desk.active?.editor?.isWriting == true, "Markdown sample opens in Writing mode by default")
            desk.active?.editor?.setMode(1)
            waitForEditor(40)
        }
    }
    @MainActor func waitForEditor(_ tries: Int) {
        guard let e = desk.active?.editor else { exit(3) }
        if !e.ready && tries > 0 {
            later(0.1) { waitForEditor(tries - 1) }
            return
        }
        test(e.ready, "editor boot")
        checkSourcePalette(e)
        e.web.evaluateJavaScript("document.querySelectorAll('article .katex').length") { r, _ in
            test((r as? Int ?? 0) == 2, "KaTeX inline & display")
        }
        e.append("\n\n## 编辑测试\n\n中文段落。")
        later(0.45) { checkMarkdown() }
    }
    @MainActor func checkMarkdown() {
        guard let d = desk.active, let e = d.editor else { exit(4) }
        test(d.dirty && e.text.contains("中文段落"), "UTF-8 editing")
        e.web.evaluateJavaScript("document.querySelector('article').innerText.includes('中文段落')") { r, _ in
            test(r as? Bool == true, "live Markdown render")
        }
        let saved = qa.appendingPathComponent("test.md")
        try? d.savedText.write(to: saved, atomically: true, encoding: .utf8)
        d.file = saved
        d.stamp = saved.modified
        test(
            d.save() && !d.dirty && (try? String(contentsOf: saved, encoding: .utf8)) == e.text,
            "save Markdown to disk")
        e.append(String(repeating: "\n\n段落内容和对应的预览，足够长的笔记用于验证滚动联动。", count: 70))
        let sampleImage = qa.appendingPathComponent("small-figure.png")
        if let bitmap = NSApp.applicationIconImage.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) }),
            let bytes = bitmap.representation(using: .png, properties: [:])
        {
            try? bytes.write(to: sampleImage)
            e.append("\n\n![图](small-figure.png)\n\n![缺失图](absent-figure.png)")
            later(0.25) {
                e.preparePrint { missing in
                    test(missing == 1, "Markdown print loads offscreen local image and reports missing image")
                }
            }
        } else {
            test(false, "Markdown image fixture")
        }
        later(0.34) {
            let positions =
                "[document.querySelector('.cm-scroller').scrollTop, document.getElementById('preview').scrollTop]"
            @MainActor func verifySync(_ name: String, _ matches: @escaping (Double, Double) -> Bool) {
                e.web.evaluateJavaScript(positions) { result, _ in
                    let offsets = result as? [Double] ?? []
                    trace("Markdown offsets \(offsets)")
                    test(offsets.count == 2 && matches(offsets[0], offsets[1]), name)
                }
            }
            e.web.evaluateJavaScript(
                """
                (() => {
                    const s = document.querySelector('.cm-scroller')
                    s.dispatchEvent(new WheelEvent('wheel', {deltaY: 510 - s.scrollTop}))
                    s.scrollTop = 510
                })()
                """)
            later(0.24) {
                verifySync("Markdown source → preview scroll") { source, preview in
                    abs(source - 510) < 8 && preview > 150 && preview < 950
                }
                e.web.evaluateJavaScript(
                    """
                    (() => {
                        const p = document.getElementById('preview')
                        p.dispatchEvent(new WheelEvent('wheel', {deltaY: 75 - p.scrollTop}))
                        p.scrollTop = 75
                    })()
                    """)
                later(0.28) {
                    verifySync("Markdown preview → source scroll") { source, preview in
                        source > 5 && source < 400 && abs(preview - 75) < 8
                    }
                    let external = "改动保留在磁盘"
                    try? external.write(to: saved, atomically: true, encoding: .utf8)
                    d.reloadIfChanged()
                    test(
                        d.external && e.text.contains("编辑测试")
                            && (try? String(contentsOf: saved, encoding: .utf8)) == external,
                        "detect external edits and keep unsaved buffer")
                    e.web.evaluateJavaScript(
                        """
                        (() => {
                          const d = document.getElementById('drag')
                          const main = document.querySelector('main')
                          main.style.setProperty('--split', '38%')
                          const editor = document.getElementById('editor')
                          const before = editor.offsetWidth
                          d.dispatchEvent(new MouseEvent('dblclick'))
                          const left = editor.getBoundingClientRect()
                          const gap = d.getBoundingClientRect()
                          const right = document.getElementById('previewDock').getBoundingClientRect()
                          return [getComputedStyle(d).cursor, gap.width, document.elementFromPoint(gap.left+9,100)===d &&
                            document.elementFromPoint(gap.left-1,100)!==d && before < left.width &&
                            left.right<=gap.left && gap.right<=right.left && Math.abs(left.width-right.width)<1]
                        })()
                        """
                    ) { value, _ in
                        let pair = value as? [Any]
                        let cursor = pair?.first as? String
                        let width = pair?[1] as? Double ?? 0
                        test(
                            cursor == "col-resize" && width == 3,
                            "Markdown uses a slim divider with resize cursor")
                        test(
                            pair?.last as? Bool == true,
                            "Markdown double click centers both panes without overlapping the editor")
                    }
                    e.setMode(2)
                    desk.find()
                    e.web.evaluateJavaScript(
                        "document.querySelector('#preview-query')===document.activeElement && document.querySelector('#editor').offsetWidth===0"
                    ) { x, _ in
                        test(x as? Bool == true && e.mode == 2, "find in Markdown preview leaves source hidden")
                        e.command("closeFind")
                        e.setMode(1)
                        e.setSourceZoom(1.25)
                        e.setPreviewZoom(1.5)
                        later(0.06) {
                            e.web.evaluateJavaScript(
                                "(() => { const s = document.querySelector('main').style; return [s.getPropertyValue('--source-zoom'), s.getPropertyValue('--preview-zoom')] })()"
                            ) { vals, _ in
                                let arr = vals as? [String] ?? []
                                test(
                                    arr == ["1.25", "1.5"] && e.sourceZoom == 1.25 && e.previewZoom == 1.5,
                                    "Markdown source and preview zoom independently")
                                e.setSourceZoom(1)
                                e.setPreviewZoom(1)
                                e.scale.open()
                                if let mdMenu = e.scale.popup.contentViewController as? ZoomMenu {
                                    test(
                                        mdMenu.view.frame.height <= 82 && mdMenu.field.superview == nil
                                            && mdMenu.splitRows.count == 2,
                                        "Markdown split zoom popover is compact with source and preview rows only"
                                    )
                                    mdMenu.splitRows[0].plus.performClick(nil)
                                    mdMenu.splitRows[1].plus.performClick(nil)
                                    test(
                                        abs(e.sourceZoom - 1.15) < 0.001 && abs(e.previewZoom - 1.15) < 0.001,
                                        "Markdown compact zoom controls adjust source and preview directly")
                                    capture(mdMenu.view, "MD-zoom", qa)
                                    mdMenu.splitRows[0].value.performClick(nil)
                                    mdMenu.field.stringValue = "137.5%"
                                    mdMenu.apply()
                                    mdMenu.splitRows[1].value.performClick(nil)
                                    mdMenu.field.stringValue = "121%"
                                    mdMenu.apply()
                                    test(
                                        e.sourceZoom == 1.375 && e.previewZoom == 1.21,
                                        "typed source and preview zoom are independent")
                                } else {
                                    test(false, "Markdown opens simplified zoom menu")
                                }
                                e.scale.popup.close()
                                e.setSourceZoom(1)
                                e.setPreviewZoom(1)
                                desk.sample("tex")
                                later(0.4) { waitForTeX(50) }
                            }
                        }
                    }
                }
            }
        }
    }
    @MainActor func waitForTeX(_ attempts: Int) {
        guard let t = desk.active?.editor else { exit(5) }
        if (t.busy || !t.ready) && attempts > 0 {
            later(0.5) { waitForTeX(attempts - 1) }
            return
        }
        test(t.ready && t.reader?.current?.pageCount == 3, "XeLaTeX project")
        checkSourcePalette(t)
        test(t.exportReady, "export is enabled for matching compiled version")
        let original = t.text
        t.text = original + "\n% content changed"
        test(!t.exportReady, "changed source cannot export stale PDF")
        t.text = original
        if let file = t.file {
            t.issue = "./\(file.name):42: Undefined control sequence."
            test(
                t.issueLocation?.0 == file.normalized && t.issueLocation?.1 == 42,
                "TeX error opens the exact source line")
            t.issue = "! LaTeX Error\nl.37 \\test"
            test(t.issueLocation?.1 == 37, "TeX fallback line number")
            t.issue = "../hidden.tex:2: invalid"
            test(t.issueLocation == nil, "error location stays in the current project")
        }
        t.issue = "fixture"
        test(!t.exportReady, "failed compile cannot export old PDF")
        t.issue = ""
        t.busy = true
        test(!t.exportReady, "busy compiler cannot export stale PDF")
        t.busy = false
        trace("layout: \(t.split.frame),\(t.web.frame),\(t.right.frame)")
        test(t.web.frame.width > 150 && t.right.frame.width > 150, "source/PDF split")
        let a = t.product?.forward(42)
        test(a?.0 == 1, "SyncTeX source → PDF")
        let b = t.product?.backward(1, 135, 118)
        test(b?.0 == t.file?.normalized && abs((b?.1 ?? 0) - 42) < 5, "SyncTeX PDF → source")
        checkContinuousScroll(t) {
            if group == "scrolling" {
                checkLongTeX(desk, qa) { endChecks() }
                return
            }
            checkPreviewTools(desk, qa, t) {
                checkLongTeX(desk, qa) { checkTeXPanes(t) }
            }
        }
    }
    @MainActor func checkTeXPanes(_ t: Editor) {
        t.setMode(2)
        desk.root.layoutSubtreeIfNeeded()
        test(t.right.frame.width > t.bounds.width * 0.88, "TeX preview mode")
        desk.find()
        test(
            t.mode == 2 && t.reader?.findBar.isHidden == false,
            "TeX preview opens PDF search without switching views")
        t.reader?.hideSearch()
        t.setMode(0)
        desk.root.layoutSubtreeIfNeeded()
        test(t.web.frame.width > t.bounds.width * 0.88, "TeX source mode")
        t.setMode(1)
        desk.root.layoutSubtreeIfNeeded()
        let split = t.split
        split.setPosition(split.bounds.width * 0.39, ofDividerAt: 0)
        let oldWidth = t.web.frame.width
        let point = CGPoint(x: t.web.frame.maxX + 9, y: split.bounds.midY)
        test(
            split.hitTest(split.convert(point, to: split.superview)) === split
                && split.hitTest(
                    split.convert(CGPoint(x: t.web.frame.maxX - 1, y: point.y), to: split.superview)) !== split,
            "TeX extends the divider hit zone toward preview only")
        if let click = NSEvent.mouseEvent(
            with: .leftMouseDown, location: split.convert(point, to: nil), modifierFlags: [], timestamp: 1,
            windowNumber: desk.window.windowNumber, context: nil, eventNumber: 1, clickCount: 2, pressure: 1),
            !t.web.isHidden, !t.right.isHidden, split.bounds.contains(point)
        {
            split.mouseDown(with: click)
        }
        test(
            split.dividerThickness == 3 && abs(t.web.frame.width - t.right.frame.width) <= 1
                && t.web.frame.width > oldWidth + 1 && abs(t.right.frame.minX - t.web.frame.maxX - 3) < 0.5,
            "TeX double click centers both panes with a separate divider")
        if let md = desk.tabs.first(where: { $0.kind == "md" }), let tex = desk.active {
            test(
                desk.header.first.compareButton != nil,
                "single-pane bar exposes dedicated split comparison button")
            let compMenu = desk.header.comparisonMenu()
            test(
                compMenu?.items.map(\.title) == ["向右拆分", "向下拆分"]
                    && compMenu?.items.allSatisfy { $0.submenu?.items.contains { $0.title == "新建笔记" } == true }
                        == true,
                "split menu lets each direction choose a file or a new note")
            let tabMenus = desk.header.first.subviews
                .flatMap(\.subviews)
                .compactMap { $0 as? NSButton }
                .filter { !($0 is CloseButton) && $0.menu != nil }
                .compactMap(\.menu)
            test(
                tabMenus.count >= 2
                    && tabMenus.allSatisfy { $0.items.prefix(2).map(\.title) == ["向右拆分", "向下拆分"] },
                "both active and inactive single-pane tabs expose split comparison context item")
            desk.add("txt")
            let tmpDoc = desk.active!
            desk.activate(tex)
            desk.splitWith(tmpDoc)
            desk.root.layoutSubtreeIfNeeded()
            let rightClose =
                desk.header.second.subviews.flatMap(\.subviews).first(where: { $0 is CloseButton })
                as? CloseButton
            test(rightClose != nil, "split pane title exposes direct one-click close button")
            rightClose?.performClick(nil)
            test(
                desk.right == nil && desk.active === tex && !desk.tabs.contains(where: { $0 === tmpDoc }),
                "one-click close on split pane tab closes document immediately")
            desk.splitWith(md)
            desk.root.layoutSubtreeIfNeeded()
            test(
                desk.header.second.exitCompareButton != nil
                    && desk.header.second.exitCompareButton?.chosen == true
                    && desk.header.second.optionsButton != nil
                    && (desk.header.second.exitCompareButton?.frame.maxX ?? 0)
                        < (desk.header.second.optionsButton?.frame.minX ?? 0),
                "comparison bar places exit comparison immediately left of more menu")
            capture(desk.header, "Split-bar", qa)
            desk.header.second.exitCompareButton?.performClick(nil)
            test(
                desk.right == nil && desk.active === tex && desk.tabs.contains { $0 === md },
                "clicking exit comparison keeps active left document and preserves tabs")
            desk.splitWith(md)
            desk.root.layoutSubtreeIfNeeded()
            test(
                t.mode != 1 && md.editor?.mode != 1 && desk.split.arrangedSubviews.count == 2,
                "comparison starts on one face per document")
            checkNestedEditors(desk, t, md, qa)
            test(desk.header.first.doc === tex && desk.header.second.doc === md, "pane titles follow content")
            let size = desk.root.bounds.size
            desk.window.setContentSize(NSSize(width: 720, height: 520))
            desk.root.layoutSubtreeIfNeeded()
            let bars = [desk.header.first, desk.header.second]
            test(
                desk.visible.allSatisfy { $0.body.frame.width >= 306 }
                    && abs(bars[0].frame.width - tex.body.frame.width) < 1
                    && abs(bars[1].frame.width - md.body.frame.width) < 1,
                "narrow headers line up with both panes")
            test(
                bars.allSatisfy { bar in
                    let ctrls = bar.subviews.filter { !$0.isHidden }
                    return ctrls.allSatisfy { ctrl in
                        ctrl.frame.minX >= 0 && ctrl.frame.maxX <= bar.bounds.width
                            && !ctrls.contains { $0 !== ctrl && $0.frame.intersects(ctrl.frame) }
                    }
                }, "no clipping or overlapping controls at minimum width")
            desk.window.setContentSize(size)
            desk.root.layoutSubtreeIfNeeded()
            desk.swapPanes()
            test(
                desk.left === md && desk.header.first.doc === md && desk.header.second.doc === tex,
                "swap keeps titles attached")
            desk.focus(md)
            test(
                desk.window.title == md.title && desk.window.isDocumentEdited == md.dirty,
                "pane focus updates window metadata")
            desk.endComparison(keeping: tex)
            test(t.mode == 1 && md.editor?.mode == 1, "restore both editors' preferences")
            desk.splitWith(md)
            desk.root.layoutSubtreeIfNeeded()
            t.reader?.fit("reading")
            later(0.35) {
                guard let editor = md.editor else { exit(8) }
                editor.web.evaluateJavaScript(
                    """
                    document.querySelector('main').dataset.mode==='1' &&
                    document.getElementById('editor').clientWidth>110 &&
                    document.getElementById('previewDock').clientWidth>110
                    """
                ) { value, _ in
                    test(
                        value as? Bool == true && t.mode == 1 && t.web.frame.width > 110
                            && t.right.frame.width > 110,
                        "reopening a comparison restores both split editors after WebKit layout")
                    capture(desk.root, "Nested-editors", qa)
                    desk.endComparison(keeping: tex)
                    openPDF()
                }
            }
            return
        }
        openPDF()
    }
    @MainActor func openPDF() {
        desk.sample("pdf")
        later(0.4) {
            guard let r = desk.active?.reader else { exit(7) }
            checkWorkspace(desk, qa, r)
            checkReadingTools(desk, qa, r) {
                readingChecks(r) { pdfChecks(desk, qa) }
            }
        }
    }

}
@MainActor private func checkStickyNote(_ doc: Document, _ r: Reader, _ qa: URL) {
    guard let selection = r.current?.findString("圆柱", withOptions: []).first else {
        return test(false, "note selection fixture")
    }
    let before = r.current
    r.pdf.setCurrentSelection(selection, animate: false)
    r.comment()
    let addedNote = selection.pages.first?.annotations.last(where: {
        ($0.type ?? "").replacingOccurrences(of: "/", with: "") == "Text"
    })
    test(addedNote is ClioNoteAnnotation && r.annotationEditor != nil && r.current === before,
        "sticky note uses minimal margin badge and opens the editor without replacing the PDF")
    checkNoteRecovery(doc, r, addedNote, qa)
    r.closeAnnotation()
    r.undo()
}

@MainActor private func checkNoteRecovery(_ doc: Document, _ r: Reader, _ note: PDFAnnotation?, _ qa: URL) {
    func field(_ v: NSView) -> NSTextView? {
        if let text = v as? NSTextView { return text }
        for child in v.subviews { if let found = field(child) { return found } }
        return nil
    }
    guard let window = r.window, let panel = r.annotationEditor, let input = field(panel),
        let note, let page = note.page else { return test(false, "annotation recovery fixture") }
    let original = input.string, history = r.history.count
    input.string = "尚未确认的批注 🌙"
    input.didChangeText()
    capture(r, "Annotation-placement", qa)
    r.scrolled()
    test(r.annotationEditor === panel && panel.hasPendingChanges && history == r.history.count,
        "PDF viewport layout keeps a visible annotation draft open")
    let badge = note.bounds, initial = panel.frame
    let anchor = r.convert(r.pdf.convert(badge, from: page), from: r.pdf)
    let handle = panel.handle
    let start = handle.convert(CGPoint(x: 15, y: 20), to: nil)
    test(r.bounds.contains(initial) && !initial.intersects(anchor) && window.contentView?.hitTest(start) === handle,
        "annotation card opens clear of the badge with a reachable grip")
    func mouse(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 1,
            windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
    }
    handle.mouseDown(with: mouse(.leftMouseDown, start))
    handle.mouseDragged(with: mouse(.leftMouseDragged, CGPoint(x: -10000, y: -10000)))
    test(r.bounds.contains(panel.frame) && panel.frame.minX <= 6 && panel.frame.minY <= 6,
        "dragging beyond the window keeps the annotation card in its own pane")
    let target = CGPoint(x: anchor.midX > r.bounds.midX ? 20 : r.bounds.maxX - initial.width - 20,
        y: anchor.midY > r.bounds.midY ? 20 : r.bounds.maxY - initial.height - 20)
    let end = CGPoint(x: start.x + target.x - initial.minX, y: start.y + target.y - initial.minY)
    handle.mouseDragged(with: mouse(.leftMouseDragged, end))
    handle.mouseUp(with: mouse(.leftMouseUp, end))
    test(panel.frame.origin == target && note.bounds == badge && window.firstResponder === input
        && panel.pendingText == input.string && !input.string.isEmpty && history == r.history.count,
        "dragging the annotation card preserves the note, draft, keyboard focus and PDF history")
    capture(panel, "Annotation-card", qa)
    doc.checkpoint()
    Draft.queue.sync {}
    do {
        let draft = try PropertyListDecoder().decode(Draft.self, from: Data(contentsOf: doc.draftURL))
        let recovered = try PDFDocument(data: draft.restoredContent())
        let restored = recovered?.page(at: r.index(page))?.annotations.contains { $0.contents == input.string }
        test(restored == true && (note.contents ?? "") == original && history == r.history.count && r.annotationEditor != nil,
            "an open annotation survives recovery without committing or modifying live history")
        if let pending = draft.annotation, let copy = PDFDocument(data: draft.content),
            let p = copy.page(at: pending.page) {
            let neighbor = PDFAnnotation(bounds: pending.box.offsetBy(dx: -2, dy: 0), forType: .text, withProperties: nil)
            p.addAnnotation(neighbor)
            let result = try pending.restoring(in: copy.dataRepresentation() ?? Data())
            let notes = PDFDocument(data: result)?.page(at: pending.page)?.annotations.filter { $0.type == "Text" }
            test(notes?.filter { $0.contents == input.string }.count == 1
                && notes?.contains(where: { abs($0.bounds.minX - neighbor.bounds.minX) < 0.1 && ($0.contents ?? "").isEmpty }) == true,
                "annotation recovery does not overwrite an adjacent empty note")
            p.addAnnotation(PDFAnnotation(bounds: pending.box, forType: .text, withProperties: nil))
            test((try? pending.restoring(in: copy.dataRepresentation() ?? Data())) == nil,
                "ambiguous coincident notes retain the draft instead of guessing a target")
        }
    } catch { test(false, "annotation recovery \(error)") }
    panel.subviews.compactMap { $0 as? CloseButton }.first?.performClick(nil)
    let saved = PDFDocument(data: r.bytes)?.page(at: r.index(page))?.annotations.contains { $0.contents == input.string }
    test(saved == true && r.annotationEditor == nil && history + 1 == r.history.count,
        "closing a moved note commits its text once to the PDF")
    r.editAnnotation(note, on: page)
    test(r.annotationEditor?.frame.origin == target && r.annotationEditor.flatMap(field)?.string == input.string,
        "reopening a note remembers the chosen position and committed text")
    r.closeAnnotation()
    r.annotationOrigin = CGPoint(x: anchor.midX - initial.width / 2, y: anchor.midY - initial.height / 2)
    r.editAnnotation(note, on: page)
    test(r.annotationEditor?.frame.intersects(anchor) == false,
        "a remembered position never takes priority over the active note")
    r.closeAnnotation()
    r.annotationOrigin = nil
    if r.history.count > history { r.undo() }
}

@MainActor func pdfChecks(_ d: Desk, _ qa: URL) {
    guard let doc = d.active, let r = doc.reader, let p = r.current?.page(at: 1) else { exit(6) }
    let base = r.bytes
    test(r.number == 1 && r.pdf.bounds.width > 600, "PDF open + navigate")
    trace("PDF view \(r.pdf.frame), magnification \(r.pdf.scaleFactor)")
    r.fit("page")
    let full = r.pdf.convert(p.bounds(for: r.pdf.displayBox), from: p)
    test(
        full.width <= r.pdf.frame.width && full.height <= r.pdf.frame.height,
        "fit entire page in continuous reading mode")
    r.fit("reading")
    r.go(1)
    r.toggleEditing()
    func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint { r.pdf.convert(CGPoint(x: x, y: y), from: p) }
    r.start(point(112, 416), 1)
    r.end()
    test(r.selected == nil, "empty space inside a curve's bounding box stays empty")
    r.start(point(100, 404.3), 1)
    r.end()
    test(
        r.editSession.items.count == 1 && r.selected?.item?.kind == 2,
        "click visible curve selects a single path")
    r.clearSelection()
    r.start(point(100, 404.3), 1, flags: .option)
    r.end()
    test(r.editSession.items.count > 20, "option-click selects whole figure")
    r.clearSelection()
    r.start(point(110, 230), 2)
    r.end()
    test(
        r.editSession.editor?.string.contains("逐渐恢复到来流方向") == true
            && r.editSession.editor?.string.contains("圆柱前方") == true && r.editSession.draft?.runs.count == 2
            && d.window.firstResponder === r.editSession.editor,
        "double-click edits the paragraph and excludes following text")
    _ = r.editSession.escape()
    test(!r.dirty && r.bytes == base && r.editSession.editor == nil, "escape leaves PDF unchanged")
    guard let e = r.pageEngine(1),
        let title = r.objects.first(where: { $0.kind == 1 && e.text($0).contains("附近") }),
        let shape = r.objects.first(where: { $0.kind == 2 && $0.rect.height > 40 })
    else {
        trace(
            "unavailable: "
                + String(describing: r.objects.filter({ $0.kind == 1 }).prefix(8).map({ r.engine?.text($0) })))
        exit(7)
    }
    let translated = title.rect.offsetBy(dx: 29, dy: 12)
    let a = point(title.rect.midX, title.rect.midY)
    let b = point(title.rect.midX + 29, title.rect.midY + 12)
    r.start(a, 1)
    r.drag(b, flags: .option)
    r.end()
    let check = r.pageEngine(1)
    test(
        check != nil && r.dirty
            && r.objects.contains {
                $0.kind == 1 && abs($0.rect.midX - translated.midX) < 0.3
                    && abs($0.rect.midY - translated.midY) < 0.3
            }, "native text drag + reopen")
    try? r.bytes.write(to: qa.appendingPathComponent("Move.pdf"))
    r.undo()
    test(!r.dirty && base == r.bytes, "rollback exact bytes")
    r.undo(true)
    test(r.dirty && base != r.bytes, "redo")
    r.undo()
    r.objectChange(1) { $0.transform(shape, to: shape.rect.offsetBy(dx: 40, dy: 10)) }
    _ = r.pageEngine(1)
    test(r.objects.contains { $0.kind == 2 && abs($0.rect.minX - shape.rect.minX - 40) < 1 }, "vector move")
    r.undo()
    if let p = r.current?.page(at: 1) {
        r.replaceText(title, on: p, with: "编辑后的中文")
        test(
            r.current?.page(at: 1)?.string?.contains("编辑后的中文") == true,
            "replace Chinese text")
        let editedPDF = qa.appendingPathComponent("Text.pdf")
        try? r.bytes.write(to: editedPDF)
        let poppler = "/opt/homebrew/bin/pdftotext"
        if fm.isExecutableFile(atPath: poppler) {
            let plain = try? ProjectArchive.run(poppler, ["-f", "2", "-l", "2", editedPDF.path, "-"], in: qa)
            test(
                plain.map { String(decoding: $0, as: UTF8.self).contains("编辑后的中文") } == true,
                "independent PDF reader keeps all six Chinese characters on one line")
        }
        r.undo()
    }
    let icon = NSApp.applicationIconImage.cgImage(forProposedRect: nil, context: nil, hints: nil)!
    r.objectChange(1) { $0.insert(icon, at: CGRect(x: 100, y: 70, width: 70, height: 70)) }
    _ = r.pageEngine(1)
    if let image = r.objects.last(where: { $0.kind == 3 }) {
        r.objectChange(1) { $0.transform(image, to: CGRect(x: 212, y: 72, width: 82, height: 82)) }
        _ = r.pageEngine(1)
        let out = qa.appendingPathComponent("Image.pdf")
        try? r.bytes.write(to: out)
        test(
            r.objects.contains(where: {
                $0.kind == 3 && abs($0.rect.width - 82) < 1 && abs($0.rect.minX - 212) < 1
            }) && PDFDocument(url: out)?.pageCount == 3, "insert, move and resize raster image")
        r.undo()
        r.undo()
    } else {
        test(false, "image insert")
    }
    editGestureChecks(r, qa: qa)
    r.toggleEditing()
    if let match = r.current?.findString("压力系数", withOptions: []).first {
        let beforeHighlightDoc = r.current
        r.pdf.setCurrentSelection(match, animate: false)
        r.highlight()
        let has = (0..<3).contains {
            r.current?.page(at: $0)?.annotations.contains(where: { $0.type?.contains("Highlight") == true })
                == true
        }
        test(
            has && r.current === beforeHighlightDoc,
            "highlight round trip in place without replacing PDFDocument")
        if let mark = (0..<3).compactMap({
            r.current?.page(at: $0)?.annotations.first(where: { $0.type == "Highlight" })
        }).first, let pMark = mark.page {
            r.editAnnotation(mark, on: pMark)
            if let card = r.annotationEditor {
                capture(card, "Annotation-markup", qa)
                let tools = card.subviews.compactMap { $0 as? NSButton }
                test(tools.count >= 5 && tools.allSatisfy {
                    card.hitTest(CGPoint(x: card.frame.minX + $0.frame.midX, y: card.frame.minY + $0.frame.midY)) === $0
                }, "markup controls remain clickable above the annotation drag handle")
            } else { test(false, "open highlight editor") }
            r.closeAnnotation()
            r.updateAnnotation(
                mark, on: pMark, color: AnnotationPalette.swatches[1].fill, subtype: .highlight,
                contents: "批注说明")
            test(
                r.current === beforeHighlightDoc && mark.contents == "批注说明",
                "re-edit annotation color and note in place")
            r.deleteAnnotation(mark, on: pMark)
            test(
                r.current === beforeHighlightDoc && pMark.annotations.allSatisfy({ $0 !== mark }),
                "delete annotation in place without flash")
            r.undo()
            r.undo()
        }
        try? r.bytes.write(to: qa.appendingPathComponent("Mark.pdf"))
        r.undo()
        checkStickyNote(doc, r, qa)
        r.toggleBookmark()
        let markedPage = r.number
        r.removeBookmark(at: markedPage)
        test(r.bookmarks[markedPage] == nil, "bookmark removal clears entry cleanly")
        if let lineJump = r.current?.findString("压力系数", withOptions: []).first,
            let pJump = lineJump.pages.first
        {
            r.show(pJump, lineJump.bounds(for: pJump))
            let rectInView = r.pdf.convert(lineJump.bounds(for: pJump), from: pJump)
            let relFromTop =
                r.pdf.isFlipped
                ? rectInView.midY / max(1, r.pdf.bounds.height)
                : (r.pdf.bounds.height - rectInView.midY) / max(1, r.pdf.bounds.height)
            test(
                r.focusRect != nil && r.focusAlpha > 0.5 && relFromTop >= 0.25 && relFromTop <= 0.58,
                "jump scrolls target into upper third to middle with highlight pulse")
        }
    } else {
        test(false, "PDF search")
    }
    r.pageAction("rotate")
    test(r.dirty, "rotate")
    r.undo()
    r.pageAction("remove")
    test(r.current?.pageCount == 2, "remove page")
    r.undo()
    let w = 640
    let h = 640
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    var seed: UInt32 = 12345
    for y in 0..<h {
        for x in 0..<w {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            let noise = Int((seed >> 24) & 31) - 16
            let i = (y * w + x) * 4
            pixels[i] = UInt8(clamping: (x * 255 / w) + noise)
            pixels[i + 1] = UInt8(clamping: (y * 255 / h) + noise)
            pixels[i + 2] = UInt8(clamping: ((x ^ y) & 255) / 2 + 64 + noise)
            pixels[i + 3] = 255
        }
    }
    if let provider = CGDataProvider(data: Data(pixels) as CFData),
        let photo = CGImage(
            width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
            space: cs, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
        let docPdf = r.current
    {
        r.objectChange(0) { $0.insert(photo, at: CGRect(x: 60, y: 120, width: 240, height: 240)) }
        let richBytes = r.bytes
        let richDoc = PDFDocument(data: richBytes) ?? docPdf
        let origPDF = PDFExporter.exportPDF(richBytes, quality: .original)
        let midPDF = PDFExporter.exportPDF(richBytes, quality: .balanced)
        let smallPDF = PDFExporter.exportPDF(richBytes, quality: .compact)
        let compactDoc = PDFDocument(data: smallPDF)
        test(
            origPDF.count == richBytes.count && midPDF.count < origPDF.count
                && smallPDF.count < midPDF.count && compactDoc?.pageCount == docPdf.pageCount
                && compactDoc?.page(at: 0)?.string?.contains("圆柱") == true,
            "PDF Save As compression levels preserve selectable text and reduce image PDF size")
        let hiPNG = PDFExporter.exportImage(richDoc, page: 0, format: .png, quality: .original)
        let loPNG = PDFExporter.exportImage(richDoc, page: 0, format: .png, quality: .compact)
        let hiJPG = PDFExporter.exportImage(richDoc, page: 0, format: .jpeg, quality: .original)
        let loJPG = PDFExporter.exportImage(richDoc, page: 0, format: .jpeg, quality: .compact)
        let txtBytes = PDFExporter.exportText(docPdf)
        test(
            (hiPNG?.count ?? 0) > (loPNG?.count ?? 0) && (loPNG?.count ?? 0) > 0
                && (hiJPG?.count ?? 0) > (loJPG?.count ?? 0) && (loJPG?.count ?? 0) > 0
                && String(decoding: txtBytes, as: UTF8.self).contains("圆柱"),
            "PDF export produces compressed PNG, JPEG, and UTF-8 plain text")
        let sp = NSSavePanel()
        sp.nameFieldStringValue = "圆柱绕流-编辑.pdf"
        let acc = PDFExportAccessory(panel: sp, pageCount: docPdf.pageCount, currentPage: 1)
        acc.selectFormat(.png)
        test(
            acc.rangePopup.item(at: 1)?.title == "全部页面（共\(docPdf.pageCount)页）", "concise all-pages export label"
        )
        let pngName = sp.nameFieldStringValue
        acc.selectFormat(.jpeg)
        let jpgName = sp.nameFieldStringValue
        acc.selectFormat(.txt)
        let txtName = sp.nameFieldStringValue
        test(
            pngName.hasSuffix(".png") && jpgName.hasSuffix(".jpg") && txtName.hasSuffix(".txt"),
            "PDF Save As format accessory updates extension across formats")
        r.undo()
    }
    let existing = d.tabs.first(where: { $0.kind == "md" })
    let markdownBefore = existing?.editor?.text
    d.openNotes(doc, "一段文本", 1)
    test(
        d.right !== existing && existing?.editor?.text == markdownBefore,
        "excerpt does not edit unrelated notes")
    // This is a newly created WebContent process. Wait for its ready
    // message instead of querying an unloaded article on a busy Mac.
    func checkCitation(_ retries: Int) {
        guard let noteEditor = d.right?.editor, noteEditor.ready else {
            if retries > 0 { later(0.05) { checkCitation(retries - 1) } }
            else {
                test(false, "note editor ready for PDF back-link")
                finishChecks(qa)
            }
            return
        }
        trace(
            "Notes: \(d.left?.body.frame ?? .zero), \(d.right?.body.frame ?? .zero), actual split \(d.split.frame) note \(d.right?.editor?.text.suffix(30) ?? "")"
        )
        test(
            d.right?.editor?.text.contains("#page=2") == true
                && d.right?.editor?.text.contains("file:///") == false,
            "note buffer contains concise page reference without ugly file URI")
        test(
            (d.left?.body.frame.width ?? 0) > 300 && (d.right?.body.frame.width ?? 0) > 300,
            "both comparison panes have usable width")
        if let page = r.visiblePage {
            test(
                r.pdf.convert(page.bounds(for: .cropBox), from: page).width <= r.pdf.bounds.width,
                "PDF refits split")
        }
        let originalNote = d.right
        let beforeClick = d.tabs.count
        noteEditor.setMode(2)
        r.go(0)
        noteEditor.web.evaluateJavaScript("""
            (() => {
              const a = document.querySelector('article a')
              if (document.querySelector('main').dataset.mode !== '2' || !a?.href.includes('#page=2')) return false
              a.click()
              return true
            })()
            """) { value, error in
            if let error { trace("Citation check failed \(error)") }
            test(value as? Bool == true, "clickable citation")
            later(0.35) { checkReturn() }
        }
        func checkReturn() {
            test(
                d.left === doc && d.right === originalNote && d.active === doc && r.number == 1
                    && d.tabs.count == beforeClick,
                "return to the cited PDF page without replacing the open note")
            d.endComparison(keeping: doc)
            r.go(1)
            // After changing from two panes to one, hover at the reference's new position.
            later(0.32) {
                guard let page = r.current?.page(at: 1),
                    let link = page.annotations.first(where: { $0.type == "Link" })
                else {
                    test(false, "reference annotation")
                    finishChecks(qa)
                    return
                }
                let point = r.pdf.convert(CGPoint(x: link.bounds.midX, y: link.bounds.midY), from: page)
                r.hover(point)
                trace("link \(link.bounds) at \(point)")
                later(0.65) {
                    test(r.peek.isShown, "reference hover")
                    r.endHover()
                    DispatchQueue.main.async { checkClippingNote(d, doc, r, qa) { finishChecks(qa) } }
                }
            }
        }
    }
    later(0.15) { checkCitation(80) }
}

func finishChecks(_ dir: URL) {
    let main = dir.appendingPathComponent("main.tex")
    let child = dir.appendingPathComponent("sections/method.tex")
    do {
        try fm.createDirectory(at: child.folder, withIntermediateDirectories: true)
        let disk = "% !TEX root = ../main.tex\nORIGINAL.\n"
        try disk.write(to: child, atomically: true, encoding: .utf8)
        try "\\documentclass{article}\n\\begin{document}\n\\input{./sections/method}\n\\end{document}\n".write(
            to: main, atomically: true, encoding: .utf8)
        let run = TeXProcess()
        let p = try run.build(
            source: child, text: disk.replacingOccurrences(of: "ORIGINAL", with: "CHANGED"), compiler: .xe)
        test(
            PDFDocument(data: p.data)?.string?.contains("CHANGED") == true
                && (try? String(contentsOf: child, encoding: .utf8)) == disk,
            "unsaved subfile preview, source unchanged")
        test(p.backward(0, 150, 130)?.0 == child.normalized && p.forward(2)?.0 == 0, "subfile SyncTeX")
        test(!TeXScrollIndex(p).points.isEmpty, "scroll index includes the active TeX subfile")
        let zipped = dir.appendingPathComponent("submission.zip")
        try ProjectArchive.archive(p, to: zipped)
        let content = try ProjectArchive.run(
            "/usr/bin/unzip", ["-p", zipped.path, "sections/method.tex"], in: dir)
        let listing = try ProjectArchive.run("/usr/bin/unzip", ["-Z1", zipped.path], in: dir)
        test(
            String(decoding: content, as: UTF8.self).contains("CHANGED")
                && !String(decoding: listing, as: UTF8.self).contains("test.md"),
            "ZIP uses compiled child buffer and excludes unrelated files")
        let labels = dir.appendingPathComponent("labels.tex")
        let unlabeled = #"""
            \documentclass{article}
            \begin{document}
            See Fig.~3, Table~2, Eq.~(5), [12].
            \newpage
            Figure 3: A real caption.\par
            Table 2: Values.\par
            $$ a=b \eqno(5) $$
            [12] Smith. Testing, 2025.\par
            \newpage
            Fig.~3 shows the flow.
            \end{document}
            """#
        try unlabeled.write(to: labels, atomically: true, encoding: .utf8)
        let paper = try TeXProcess().build(source: labels, text: unlabeled, compiler: .pdf)
        let targets = LocalReferences.index(paper.data)
        let labelPDF = PDFDocument(data: paper.data)
        let page = labelPDF?.page(at: 1)
        for key in ["fig3", "table2", "eq5", "bib12"] {
            let found = targets[key]
            let rect = page.flatMap { p in found.flatMap { p.selection(for: $0.range)?.bounds(for: p) } }
            test(
                found?.page == 1 && rect?.isEmpty == false,
                "local reference finds a real PDF label and bounds: " + key)
        }
        let unmapped = try TeXSnapshot(p.data, from: dir, name: "unmapped")
        let fallback = TeXScrollIndex(
            TeXProduct(
                data: p.data, snapshot: unmapped, directory: p.directory,
                staged: p.staged, root: p.root, source: p.source, inputs: p.inputs))
        test(
            fallback.range == [0, 1] && fallback.points.isEmpty, "missing SyncTeX keeps proportional scrolling")
        do {
            _ = try run.build(source: child, text: disk + "\\invalidCommandTest", compiler: .xe)
            test(false, "error handling")
        } catch { test((try? Data(contentsOf: p.pdf)) == p.data, "preserve last preview on failure") }
    } catch {
        trace(error.localizedDescription)
        test(false, "TeX integration")
    }
    endChecks()
}
func endChecks() -> Never {
    trace("Failures: \(failures)")
    exit(failures == 0 ? 0 : 8)
}
