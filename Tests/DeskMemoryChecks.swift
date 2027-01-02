import AppKit
import WebKit

@MainActor func checkMemory(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    Task { @MainActor in
        do { try await verifyMemory(desk, qa) } catch { test(false, "document memory: \(error)") }
        done()
    }
}
private func checkMarkdownCopy(_ dir: URL) throws {
    let src = dir.appendingPathComponent("图文原稿"), dst = dir.appendingPathComponent("图文副本")
    for folder in [src, dst] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    let a = src.appendingPathComponent("原稿.md"), b = dst.appendingPathComponent("副本.md")
    let image = "figure.svg"
    let original = Data("<svg><circle r='1'/></svg>".utf8), existing = Data("<svg><rect/></svg>".utf8)
    try original.write(to: src.appendingPathComponent(image))
    try existing.write(to: dst.appendingPathComponent(image))
    let text = "😀 ![图](figure.svg \"说明\")\n\n![图](figure.svg)\n\n[链接](figure.svg)"
    let first = (text as NSString).range(of: image)
    let second = (text as NSString).range(of: image, options: [], range: NSRange(
        location: NSMaxRange(first), length: text.utf16.count - NSMaxRange(first)))
    let cancel = try MarkdownAssets.saveCopy(
        from: a, to: b, markdown: text, paths: [first, second], choose: { _ in 2 }
    ) { _ in test(false, "cancel must not publish the note") }
    test(cancel == nil && !fm.fileExists(atPath: b.path), "cancel image copy before writing")
    let assets = dst.appendingPathComponent("Clio-Images")
    enum Failure: Error { case publish }
    do {
        _ = try MarkdownAssets.saveCopy(
            from: a, to: b, markdown: text, paths: [first, second], choose: { _ in 0 }
        ) { _ in throw Failure.publish }
        test(false, "failure must propagate")
    } catch Failure.publish {
        let leftovers = try fm.contentsOfDirectory(atPath: assets.path)
        test(leftovers.isEmpty, "failed save removes only newly copied assets")
    }
    let updated = try MarkdownAssets.saveCopy(
        from: a, to: b, markdown: text, paths: [first, second], choose: { count in
            test(count == 1, "one copy for repeated references")
            return 0
        }
    ) { try Data($0.utf8).write(to: b) }
    let files = try fm.contentsOfDirectory(at: assets, includingPropertiesForKeys: nil)
    let saved = try String(contentsOf: b, encoding: .utf8)
    let unchanged = try Data(contentsOf: dst.appendingPathComponent(image)) == existing
    let copied = try files.first.map { try Data(contentsOf: $0) }
    test(unchanged && files.count == 1 && copied == original && saved == updated
        && saved.components(separatedBy: "Clio-Images/" + files[0].lastPathComponent).count == 3
        && saved.contains("\"说明\"") && saved.hasSuffix("[链接](figure.svg)"),
        "Save As keeps both same-name images and rewrites only image URLs")
    let alias = "示意图.svg"
    try fm.createSymbolicLink(at: src.appendingPathComponent(alias), withDestinationURL: src.appendingPathComponent(image))
    let note = "![图](\(alias))"
    let paths = [(note as NSString).range(of: alias)]
    let result = try MarkdownAssets.saveCopy(
        from: a, to: b, markdown: note, paths: paths, choose: { _ in 0 }
    ) { _ in }
    let contents = try Data(contentsOf: dst.appendingPathComponent(alias))
    test(result == note && contents == original, "image copies retain the relative name of an in-folder link")
    _ = try MarkdownAssets.saveCopy(
        from: a, to: b, markdown: note, paths: paths, choose: { _ in
            test(false, "identical image must not prompt for another copy")
            return 2
        }
    ) { value in test(value == note, "identical image reuses the existing file") }
}

@MainActor private func checkComposedSave(_ editor: Editor) async throws {
    let before = editor.text
    let started = try await editor.web.evaluateJavaScript(#"""
        (()=>{
            const cell=document.querySelector('.cm-md-table td .cm-md-cell-text')
            if(!cell) return false
            cell.focus()
            cell.dispatchEvent(new CompositionEvent('compositionstart',{bubbles:true}))
            cell.textContent='su'
            cell.dispatchEvent(new InputEvent('input',{bubbles:true,isComposing:true}))
            setTimeout(()=>{
                cell.textContent='速度分量'
                cell.dispatchEvent(new CompositionEvent('compositionend',{bubbles:true,data:'速度分量'}))
            },180)
            return true
        })()
        """#)
    guard started as? Bool == true else { return test(false, "IME save fixture") }
    let ok: Bool = await withCheckedContinuation { reply in
        editor.flushInput(includeImages: true) { ok, _ in reply.resume(returning: ok) }
    }
    test(ok && !editor.composing && editor.text == before.replacingOccurrences(of: "| 速度 |", with: "| 速度分量 |"),
        "save during table composition waits for the final candidate")
    _ = try await editor.web.evaluateJavaScript("clio.command('undo'); clio.revealSource(0); true")
}

@MainActor private func checkImageRefresh(_ editor: Editor, in dir: URL) async throws {
    let name = "图 1.svg"
    let snippet = "\n\n![说明](<\(name)> \"标题\")\n\n图后文字"
    let expected = editor.text + snippet
    let web = editor.web
    func matches(_ script: String) async throws -> Bool {
        for _ in 0..<40 {
            if try await web.evaluateJavaScript(script) as? Bool == true { return true }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        return false
    }
    _ = try await web.evaluateJavaScript("clio.append(\(json(snippet))); true")
    let missing = try await matches("!!document.querySelector('.cm-md-image-wrap.is-missing .cm-md-image-relink')")
    test(missing, "missing image presents a relink action")
    let (ok, paths): (Bool, [NSRange]) = await withCheckedContinuation { reply in
        editor.flushInput(includeImages: true) { ok, paths in reply.resume(returning: (ok, paths)) }
    }
    test(ok && editor.text == expected && paths == [(expected as NSString).range(of: name)],
        "native save receives the precise image path without its title or brackets")
    let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="32" height="16"><rect width="32" height="16"/></svg>"#
    try svg.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
    editor.js("updateAssets()")
    let restored = try await matches("""
        document.querySelector('.cm-md-image-wrap:not(.is-missing) img')?.naturalWidth === 32 &&
        !document.querySelector('.cm-md-image-relink')
        """)
    test(restored && editor.text == expected, "refresh restores a missing image in place without editing the note")
    _ = try await web.evaluateJavaScript("clio.command('undo'); clio.revealSource(0); true")
}

@MainActor private func verifyMemory(_ desk: Desk, _ qa: URL) async throws {
    let suite = "Clio.ViewTest." + UUID().uuidString
    if let db = UserDefaults(suiteName: suite) {
        defer { db.removePersistentDomain(forName: suite) }
        let stored = ["marks:", "groups:", "pins:", "note:"]
        for prefix in stored + ["page:", "reading:"] { db.set(1, forKey: prefix + "/b") }
        db.set(3, forKey: "page:/a")
        for path in ["/a", "/b", "/a", "/c"] { ReadingCache.record(path, in: db, limit: 2) }
        test(db.integer(forKey: "page:/a") == 3 && db.object(forKey: "page:/b") == nil
            && db.object(forKey: "reading:/b") == nil
            && stored.allSatisfy { db.integer(forKey: $0 + "/b") == 1 },
            "evicting the oldest view keeps recent positions, bookmarks, groups, pins and notes")
    }
    let dir = qa.appendingPathComponent("Read-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    try checkMarkdownCopy(dir)
    var keys = [String]()
    let oldAppearance = desk.window.appearance
    let oldFrame = desk.window.frame
    let md = dir.appendingPathComponent("方法 & 公式.md")
    let tex = dir.appendingPathComponent("模型.tex")
    let noteURL = dir.appendingPathComponent("笔记.md")
    let refs = dir.appendingPathComponent("引文.md")
    let raw = #"""
        # 势流与环量

        设圆柱半径为$a$，来流速度为$U_\infty$。由**势函数**可得

        $$
        \phi(r,\theta)=U_\infty\left(r+\frac{a^2}{r}\right)\cos\theta
        $$

        参见[@Lamb1932]与[边界条件](模型.tex)。

        | 变量 | 量纲 |
        | --- | --- |
        | 速度 | m/s |

        ```python
        # 沿径向采样
        def velocity(r, a=1.0):
            return 1 - (a / r)**2
        ```

        $$
        u_r =

        ## 结果与讨论：圆柱绕流的近壁速度分布和边界条件对阻力系数的影响

        这里是前一段文字。

        ### 未解之题

        下文讨论边界条件。

        """#
    let paragraphs = (1...100).map { "\n\n测点\($0)，速度沿径向变化，远处趋近来流。" }.joined()
    try (raw + paragraphs).write(
        to: md, atomically: true, encoding: .utf8)
    try #"""
    % 圆柱绕流 · 第三节
    \documentclass[UTF8]{ctexart}
    \usepackage{amsmath}
    \begin{document}
    \section{势流与环量}\label{sec:potential}

    设圆柱半径为 $a$，来流速度为 $U_\infty$。
    由\textbf{势函数}可得\cite{Lamb1932}
    \begin{equation}
      \phi(r,\theta) = U_\infty \left(r+\frac{a^2}{r}\right)\cos\theta
      \label{eq:velocity}
    \end{equation}

    由式\eqref{eq:velocity}得到边界处的速度。
    \end{document}
    """#.write(to: tex, atomically: true, encoding: .utf8)
    try "".write(to: noteURL, atomically: true, encoding: .utf8)
    try #"""
    <details>
    <summary>引文出处</summary>

    | 编号 | 方法 | 来源 | 章节 | 引文 | 备注 |
    |---|---|---|---|---|---|
    | `LongIdentifier-0001` | 试验 | 书 | 1 | [见笔记](./笔记.md) | 检索目标 |

    </details>

    <details><summary>附表</summary>
    内容
    </details>

    第一段包含*斜体*引文。

    第二段继续讨论。

    这一段较长的中文说明会在收窄正文宽度后自动折行，用于确认跨行段落中后续行的文字选中框依然上下居中且不向上溢出。

    <details><summary>代码示例</summary>

    ~~~js
    \#(String(repeating: "const x = 2;\n", count: 5000))const last = 3;
    ~~~

    </details>

    ~~~txt
    start \#(String(repeating: "abcdef ", count: 80))
    \#(String(repeating: "test 0123456789\n", count: 5000))end
    ~~~
    """#.write(to: refs, atomically: true, encoding: .utf8)
    for file in [md, tex, noteURL, refs] {
        for prefix in ["document-v1:", "reading:", "pins:", "note:", "page:"] {
            keys.append(prefix + file.path)
        }
    }
    defer {
        desk.workspace = nil
        desk.closeFolder()
        for tab in desk.tabs {
            if let e = tab.editor { e.text = tab.savedText }
            desk.close(tab)
        }
        for k in keys { UserDefaults.standard.removeObject(forKey: k) }
        try? fm.removeItem(at: dir)
        desk.window.appearance = oldAppearance
        desk.window.setFrame(oldFrame, display: false)
        desk.layout()
    }
    func pause(_ ms: UInt64 = 180) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    func wait(_ ready: () -> Bool, line: Int = #line) async throws {
        for _ in 0..<100 {
            if ready() { return }
            await pause(40)
        }
        throw TeXFailure("timeout at \(line)")
    }
    func saveWeb(_ e: Editor, _ name: String) async throws {
        let im = try await e.web.takeSnapshot(configuration: nil)
        let rep = NSBitmapImageRep(data: im.tiffRepresentation!)!
        try rep.representation(using: .png, properties: [:])!.write(
            to: qa.appendingPathComponent(name + ".png"))
    }
    desk.window.setContentSize(NSSize(width: 1130, height: 740))
    desk.window.appearance = NSAppearance(named: .aqua)
    let t = desk.open(tex)!
    guard let te = t.editor else { throw TeXFailure("source") }
    te.setMode(0)
    try await wait { te.ready }
    await pause(350)
    try await saveWeb(te, "Syntax-TeX")
    te.jump(10)
    await pause(150)
    try await saveWeb(te, "Syntax-Selected")
    let diff = try await te.web.evaluateJavaScript(
        """
        (()=>{const numbers=Array.from(document.querySelectorAll('.cm-lineNumbers .cm-gutterElement')).filter(e=>e.style.visibility!=='hidden')
        const rows=document.querySelectorAll('.cm-line')
        return numbers.map((n,i)=>n.getBoundingClientRect().top-(rows[i]?.getBoundingClientRect().top??0))})()
        """)
    let offsets = (diff as? [Double]) ?? []
    test(offsets.count >= 12 && offsets.allSatisfy { abs($0) < 1.5 }, "TeX gutter aligns with all source rows")
    let roles =
        "['command','section','math','value','operator','cite','comment'].filter(n=>!document.querySelector('.ink-'+n)).join(',')"
    let missing = try await te.web.evaluateJavaScript(roles)
    test((missing as? String) == "", "TeX source roles all present")
    te.setSourceZoom(1.25)
    desk.close(t)
    let d = desk.open(md)!
    let e = d.editor!
    let reading = e.markdown!
    try await wait { e.ready }
    // Verify M1 Writing mode default, mutual exclusion, shortcuts, formatting, unified undo, and persistence.
    test(e.isWriting && e.mode == 0 && !d.dirty, "Markdown opens in Writing mode cleanly")
    desk.root.layoutSubtreeIfNeeded()
    let bar = desk.header.first
    test(bar.writingButton?.chosen == true, "Writing toolbar button is highlighted when Writing is active")
    if let writeBtn = bar.writingButton, let layoutBtn = bar.modeControl as? Tool {
        test(
            writeBtn.superview is WritingModeGroup && writeBtn.superview === layoutBtn.superview
                && (layoutBtn.title == "布局" || layoutBtn.title.isEmpty) && !layoutBtn.chosen,
            "Writing and collapsed layout button share one unified pill group")
    } else {
        test(false, "expected unified WritingModeGroup toolbar control")
    }
    let writingStyleCheck = try await e.web.evaluateJavaScript(
        """
        (()=>{
          const main=document.querySelector('main'), cm=document.querySelector('.cm-editor')
          const dark=matchMedia('(prefers-color-scheme: dark)').matches
          const paper=dark ? 'rgb(28, 29, 31)' : 'rgb(255, 255, 255)'
          const h1=document.querySelector('.cm-md-h1')
          const strong=document.querySelector('.cm-md-strong')
          const activeH1Marks=document.querySelectorAll('.cm-md-mark').length
          const bg=getComputedStyle(cm).backgroundColor
          // Move cursor away from H1 and bold to verify inactive markers hide.
          clio.jump(4,false)
          return {
            ok: main.dataset.writing==='true' && main.dataset.mode==='0' && bg===paper && !!h1 && !!strong && activeH1Marks>=1,
            bg, paper, activeH1Marks, hasH1:!!h1, hasStrong:!!strong
          }
        })()
        """)
    let styleInfo = writingStyleCheck as? [String: Any]
    test(
        styleInfo?["ok"] as? Bool == true,
        "Writing mode uses paper background, heading/bold styling, and reveals active H1 marker (\(String(describing: styleInfo)))")
    e.jump(99, select: false)
    await pause(80)
    let hiddenMarksCheck = try await e.web.evaluateJavaScript(
        """
        (()=>{
          const txt=clio.getText(), target=txt.indexOf('参见')
          if(target<0) return -1
          clio.resumeView(target,0,0,50,0,0)
          return 0
        })()
        """)
    await pause(120)
    let inactiveMarkCount = try await e.web.evaluateJavaScript(
        "document.querySelectorAll('.cm-md-h .cm-md-mark, .cm-md-strong .cm-md-mark').length") as? Int ?? -1
    test(
        (hiddenMarksCheck as? Int) == 0 && inactiveMarkCount == 0,
        "Writing mode hides heading/bold markers when cursor is outside them (got \(inactiveMarkCount))")
    _ = try await e.web.evaluateJavaScript("clio.resumeView(0,0,0,50,0,0); true")
    await pause(80)
    e.setPreviewZoom(1.2)
    e.scale.open()
    if let wMenu = e.scale.popup.contentViewController as? ZoomMenu {
        test(wMenu.splitRows.isEmpty, "Writing mode uses single-row reading zoom popover")
    }
    e.scale.popup.close()
    e.setPreviewZoom(1)
    // Mutual exclusion + return target memory + Cmd+/ toggle.
    e.chooseMode(2)
    await pause(80)
    test(
        !e.isWriting && e.mode == 2 && bar.writingButton?.chosen == false
            && (bar.modeControl as? Tool)?.chosen == true
            && ((bar.modeControl as? Tool)?.title == "预览" || (bar.modeControl as? Tool)?.title.isEmpty == true)
            && !d.dirty,
        "clicking Preview exits Writing cleanly")
    e.toggleWriting()
    await pause(80)
    test(e.isWriting && e.presentation == .writing(returnTo: .preview), "clicking Writing from Preview remembers Preview as return target")
    e.toggleWriting()
    await pause(80)
    test(!e.isWriting && e.mode == 2, "clicking Writing again returns to Preview")
    e.toggleWritingOrSource()
    await pause(80)
    test(e.isWriting && e.presentation == .writing(returnTo: .preview), "Cmd+/ from Preview enters Writing")
    e.toggleWritingOrSource()
    await pause(80)
    test(!e.isWriting && e.mode == 0, "Cmd+/ from Writing goes directly to Source")
    e.toggleWriting()
    await pause(80)
    test(e.isWriting && !d.dirty, "toggling modes never marks clean document dirty")
    try await checkWritingLayout(e.web)
    try await wait { e.text == d.savedText && !d.dirty }
    try await checkComposedSave(e)
    try await wait { e.text == d.savedText && !d.dirty }
    try await checkImageRefresh(e, in: dir)
    try await wait { e.text == d.savedText && !d.dirty }
    // Unified undo/redo across Writing and Source.
    let baseText = e.text
    _ = try await e.web.evaluateJavaScript("window.clio.append('\\n\\n甲'); true")
    await pause(120)
    e.toggleWritingOrSource()
    await pause(80)
    _ = try await e.web.evaluateJavaScript("window.clio.append('乙'); true")
    await pause(120)
    e.toggleWritingOrSource()
    await pause(80)
    test(e.text.hasSuffix("甲乙"), "edits made in Writing and Source share one document buffer")
    e.command("undo")
    await pause(100)
    let afterFirstUndo = e.text
    test(afterFirstUndo != baseText + "\n\n甲乙", "first undo reverts edit across Writing/Source toggle")
    if afterFirstUndo != baseText {
        e.command("undo")
        await pause(100)
    }
    test(e.text == baseText && !d.dirty, "undoing twice reverts both edits and restores clean state")
    e.command("redo")
    await pause(80)
    if e.text != baseText + "\n\n甲乙" {
        e.command("redo")
        await pause(80)
    }
    test(e.text.hasSuffix("甲乙"), "redo restores edits across Writing/Source toggle")
    e.command("undo")
    await pause(80)
    if e.text != baseText {
        e.command("undo")
        await pause(80)
    }
    test(e.text == baseText && !d.dirty, "final undo back to original restores clean state")
    // Verify legacy DocumentMemory without writing/modeVersion migrates to Writing with Preview return target.
    let legacyJSON = #"{"kind":"md","mode":2,"linked":false}"#
    if let legacy = try? JSONDecoder().decode(DocumentMemory.self, from: Data(legacyJSON.utf8)) {
        test(
            legacy.mainPresentation == .writing(returnTo: .preview),
            "legacy DocumentMemory without writing migrates to Writing with Preview return target")
    } else {
        test(false, "legacy DocumentMemory decode failed")
    }
    let explicitJSON = #"{"kind":"md","mode":2,"modeVersion":2,"writing":false,"linked":false}"#
    if let explicit = try? JSONDecoder().decode(DocumentMemory.self, from: Data(explicitJSON.utf8)) {
        test(explicit.mainPresentation == .layout(.preview), "explicit v2 Preview choice is remembered")
    } else {
        test(false, "explicit v2 DocumentMemory decode failed")
    }
    // Verify external refresh keeps Writing mode when clean.
    let refreshedRaw = baseText + "\n\n外部同步验证"
    try refreshedRaw.write(to: md, atomically: true, encoding: .utf8)
    d.refreshDocument()
    try await wait { e.text.contains("外部同步验证") }
    await pause(120)
    test(e.isWriting && !d.dirty && !d.external, "external disk refresh preserves Writing mode when clean")
    try baseText.write(to: md, atomically: true, encoding: .utf8)
    d.refreshDocument()
    try await wait { !e.text.contains("外部同步验证") }
    // Verify cursor entering heading/bold reveals markers in Writing mode.
    let revealCheck = try await e.web.evaluateJavaScript(
        """
        (()=>{
          const txt=clio.getText(), idx=txt.indexOf('势函数')
          clio.command('focus')
          return idx>0
        })()
        """)
    test(revealCheck as? Bool == true, "Writing mode document contains bold heading target")
    // Verify DocumentMemory round-trips Writing mode with return target.
    let mem = DocumentMemory(d)
    test(
        mem.writing == true && mem.writingReturn == EditorLayout.source.rawValue
            && mem.mainPresentation == .writing(returnTo: .source),
        "DocumentMemory records Writing mode and return target")
    let encodedMem = try JSONEncoder().encode(mem)
    let decodedMem = try JSONDecoder().decode(DocumentMemory.self, from: encodedMem)
    test(decodedMem.mainPresentation == .writing(returnTo: .source), "DocumentMemory round-trips Writing presentation")
    // Verify M2/M3 inline/block math widgets, outline sidebar, duplicate heading jump, and disclosure folding cleanly.
    let mathWidgetCount = try await e.web.evaluateJavaScript(
        "document.querySelectorAll('.cm-md-inline-math, .cm-md-display-math').length") as? Int ?? 0
    test(mathWidgetCount >= 2, "Writing mode renders inline and display KaTeX widgets (got \(mathWidgetCount))")
    // Verify repeated clicking of inline math widgets opens floating preview and re-renders cleanly on blur/move away.
    for round in 1...2 {
        let beforeMath = try await e.web.evaluateJavaScript(
            "document.querySelectorAll('.cm-md-inline-math .katex').length") as? Int ?? 0
        let clicked = try await e.web.evaluateJavaScript(
            """
            (() => {
              const el = document.querySelector('.cm-md-inline-math')
              if (!el) return false
              el.dispatchEvent(new MouseEvent('mousedown', {bubbles:true, cancelable:true, button:0}))
              return true
            })()
            """) as? Bool ?? false
        await pause(120)
        let previewShown = try await e.web.evaluateJavaScript(
            """
            (() => {
              const p = document.querySelector('.cm-md-inline-math-preview')
              return !!(p && !p.hidden && p.querySelector('.katex'))
            })()
            """) as? Bool ?? false
        _ = try await e.web.evaluateJavaScript("clio.resumeView(0,0,0,50,0,0); true")
        await pause(120)
        let afterMath = try await e.web.evaluateJavaScript(
            "document.querySelectorAll('.cm-md-inline-math .katex').length") as? Int ?? 0
        let previewHidden = try await e.web.evaluateJavaScript(
            """
            (() => {
              const p = document.querySelector('.cm-md-inline-math-preview')
              return !p || p.hidden
            })()
            """) as? Bool ?? false
        test(
            clicked && beforeMath >= 1 && previewShown && afterMath == beforeMath && previewHidden,
            "inline math click round \(round) shows live preview and re-renders cleanly on exit")
    }
    // Verify compact blank separator line height and idle fenced code hiding.
    let densityInfo = try await e.web.evaluateJavaScript(
        """
        (() => {
          const blanks = Array.from(document.querySelectorAll('.cm-md-blank'))
          const maxBlankH = blanks.length ? Math.max(...blanks.map(b => b.getBoundingClientRect().height)) : -1
          const openFence = document.querySelector('.cm-md-codeblock-open')
          const closeFence = document.querySelector('.cm-md-codeblock-close')
          return {
            blankCount: blanks.length,
            maxBlankH,
            openIdle: !!openFence?.classList.contains('cm-md-codeblock-fence-idle'),
            closeIdle: !!closeFence?.classList.contains('cm-md-codeblock-fence-idle'),
            openHasTicks: !!openFence?.textContent?.includes('```'),
            closeHasTicks: !!closeFence?.textContent?.includes('```')
          }
        })()
        """) as? [String: Any]
    let maxBlankH = densityInfo?["maxBlankH"] as? Double ?? 99
    test(
        (densityInfo?["blankCount"] as? Int ?? 0) >= 1 && maxBlankH > 0 && maxBlankH < 16
            && densityInfo?["openIdle"] as? Bool == true && densityInfo?["closeIdle"] as? Bool == true
            && densityInfo?["openHasTicks"] as? Bool == false && densityInfo?["closeHasTicks"] as? Bool == false,
        "Writing mode compacts blank lines and hides idle code fences (\(String(describing: densityInfo)))")
    e.toggleOutline()
    await pause(120)
    test(e.outlineVisible && e.markdownOutline != nil, "Markdown Outline sidebar toggles open")
    e.js("jumpToHeading(0,1)")
    await pause(80)
    let memOutline = DocumentMemory(d)
    test(memOutline.outlineShown == true, "DocumentMemory records outline visibility")
    // Test narrow pane floating outline does not break web frame bounds.
    desk.window.setContentSize(NSSize(width: 620, height: 640))
    desk.root.layoutSubtreeIfNeeded()
    await pause(80)
    test(e.outlineFloats, "Markdown Outline floats on narrow panes")
    desk.window.setContentSize(NSSize(width: 1130, height: 740))
    desk.root.layoutSubtreeIfNeeded()
    e.toggleOutline()
    test(!e.outlineVisible, "Markdown Outline closes cleanly")
    // Verify M4 editable pipe table widget renders in Writing mode.
    let tableWidgetCount = try await e.web.evaluateJavaScript(
        "document.querySelectorAll('.cm-md-table-wrap .cm-md-table').length") as? Int ?? 0
    test(tableWidgetCount >= 1, "Writing mode renders editable pipe table widget (got \(tableWidgetCount))")
    // Verify M5 Writing-mode crop temporarily opens preview and restores Writing mode cleanly on cancel.
    test(d.canCapture, "Writing mode exposes screenshot capture entry")
    d.capture()
    try await wait { reading.crop != nil }
    test(e.mode == 2 && !e.isWriting, "Writing-mode crop temporarily shows formal preview")
    reading.cancel()
    await pause(120)
    test(e.isWriting && e.mode == 0 && reading.crop == nil, "cancelling Writing-mode crop restores Writing mode")
    // Verify M5 ExcerptDragRegistry drops PDF pin image + backlink into Writing note without changing card.
    let tempPDF = dir.appendingPathComponent("摘录源.pdf")
    try fm.copyItem(at: desk.examples.appendingPathComponent("圆柱绕流.pdf"), to: tempPDF)
    let pdfSrc = desk.open(tempPDF)!
    let pdfReader = pdfSrc.reader!
    let sampleClip = Clipping(page: 0, rect: CGRect(x: 60, y: 400, width: 140, height: 60))
    let pinImg = pdfReader.snapshot(pdfReader.current!.page(at: 0)!, sampleClip.rect)
    pdfReader.pins.add(pinImg, page: 0, title: "图", rect: sampleClip.rect)
    desk.activate(d)
    let beforeDragCount = pdfReader.pins.cards.count
    let token = ExcerptDragRegistry.register(
        ExcerptDragRegistry.Payload(
            source: pdfSrc, page: 0, fragment: sampleClip.fragment, alt: "p.1",
            exportPNG: { sampleClip.png(pdfReader) }))
    let droppedOK = ExcerptDragRegistry.dropExcerpt(token: token, into: d, at: e.text.utf16.count)
    await pause(180)
    test(
        droppedOK && pdfReader.pins.cards.count == beforeDragCount
            && e.text.contains("Clio-Images/") && e.text.contains(sampleClip.fragment),
        "dragging PDF pin card inserts image + backlink into Writing note without removing card")
    e.command("undo")
    await pause(140)
    desk.close(pdfSrc)
    if e.text != baseText {
        _ = try await e.web.evaluateJavaScript("window.clio.create(" + json(baseText) + ",'md',0,998,'md',true); true")
        e.text = baseText
        await pause(100)
    }
    // Verify openNotes keeps Writing mode instead of forcing plain Source.
    let dummyNoteSource = desk.open(refs)!
    dummyNoteSource.linkedNote = d
    desk.openNotes(dummyNoteSource, "测试摘录", 0)
    await pause(150)
    test(e.isWriting, "openNotes keeps linked note in Writing mode")
    e.command("undo")
    await pause(150)
    desk.close(dummyNoteSource)
    desk.activate(d)
    await pause(100)
    if e.text != baseText {
        _ = try await e.web.evaluateJavaScript("window.clio.create(" + json(baseText) + ",'md',0,999,'md',true); true")
        e.text = baseText
        await pause(100)
    }
    e.setMode(1)
    try await wait { e.ready && reading.viewport.width > 100 }
    await pause(350)
    try await saveWeb(e, "Syntax-Markdown")
    let fontCheck =
        """
        const faces = Array.from(document.fonts).filter(font=>font.family.includes('KaTeX'))
        await Promise.all(faces.map(font=>font.load()))
        return faces.filter(font=>font.status==='loaded').length
        """
    let loaded: Int = try await withCheckedThrowingContinuation { continuation in
        e.web.callAsyncJavaScript(fontCheck, arguments: [:], in: nil, in: .page) { result in
            continuation.resume(with: result.map { $0 as? Int ?? 0 })
        }
    }
    test(loaded == 20, "all 20 bundled KaTeX fonts load offline in WebKit")
    let absent = try await e.web.evaluateJavaScript(roles)
    test((absent as? String) == "", "Markdown source roles all present")
    let followingHeading = try await e.web.evaluateJavaScript(
        """
        Array.from(document.querySelectorAll('.cm-line .ink-section')).some(n=>n.textContent.includes('结果'))
          && document.querySelector('article h2')?.textContent.includes('结果')
          && document.querySelectorAll('article .katex-display').length === 1
        """)
    test(followingHeading as? Bool == true, "unfinished display preserves Markdown heading in source and preview")
    desk.window.appearance = NSAppearance(named: .darkAqua)
    await pause(300)
    try await saveWeb(e, "Syntax-Dark")
    desk.window.appearance = NSAppearance(named: .aqua)
    await pause()
    test(
        d.canCapture && desk.header.first.cropButton != nil,
        "Markdown toolbar and menu can capture in split mode")
    let hasCode = try await e.web.evaluateJavaScript(
        "!!document.querySelector('pre .ink-command') && !!document.querySelector('article .katex annotation')")
    test(hasCode as? Bool == true, "preview code colors and formula source available")
    _ = try await e.web.evaluateJavaScript(
        """
        (()=>{const p=document.querySelector('article p'), s=window.getSelection(), r=document.createRange()
          r.selectNodeContents(p.firstChild);s.removeAllRanges();s.addRange(r)
          p.dispatchEvent(new MouseEvent('mouseup',{bubbles:true,button:0}));return true})()
        """)
    try await wait { !reading.selectionBar.isHidden }
    test(
        reading.previewFrame.contains(reading.selectionBar.frame),
        "selection toolbar stays within Markdown preview")
    _ = try await e.web.evaluateJavaScript("window.getSelection().removeAllRanges();true")
    try await wait { reading.selectionBar.isHidden }
    d.capture()
    reading.cancel()
    await pause(80)
    test(reading.crop == nil && !d.cropping, "cancel before WebKit responds cannot reopen capture")
    d.capture()
    try await wait { reading.crop != nil }
    guard let crop = reading.crop else { return }
    let target = try await e.web.evaluateJavaScript(
        "(()=>{let r=document.querySelector('.katex-display').getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height}})()"
    )
    guard let box = MarkdownReading.rect(target as! [String: Any]) else { throw TeXFailure("formula bounds") }
    let vp = reading.viewport
    let local = CGRect(x: box.minX - vp.minX, y: vp.maxY - box.maxY, width: box.width, height: box.height)
        .insetBy(dx: -4, dy: -10)
    crop.box = local
    crop.finish()
    test(crop.grip(CGPoint(x: local.maxX, y: local.minY))?.x == 1, "Markdown corner hit testing")
    let point = CGPoint(x: local.midX, y: local.minY - 6)
    let hover = NSEvent.mouseEvent(
        with: .mouseMoved, location: crop.convert(point, to: nil), modifierFlags: [],
        timestamp: 1, windowNumber: desk.window.windowNumber, context: nil,
        eventNumber: 1, clickCount: 0, pressure: 0)!
    crop.mouseMoved(with: hover)
    test(crop.grip(point)?.cursor === NSCursor.resizeUpDown && crop.halo?.superlayer === crop.layer
        && crop.halo != nil, "Markdown crop shares PDF edge feedback")
    capture(desk.root, "Markdown-crop", qa)
    crop.mouseExited(with: hover)
    test(crop.halo == nil, "Markdown crop clears edge feedback on exit")
    d.clipAction(.pin)
    try await wait { !reading.pins.cards.isEmpty && !reading.taking }
    let card = reading.pins.cards[0]
    test(
        card.page == 4 && !reading.pins.isHidden,
        "formula pin anchors to display math source line: \(card.page+1)")
    let png = NSBitmapImageRep(data: card.image.tiffRepresentation!)!
    test(CGFloat(png.pixelsWide) >= local.width * 2 - 2, "high definition WebKit capture \(png.pixelsWide)px")
    try png.representation(using: .png, properties: [:])!.write(
        to: qa.appendingPathComponent("Markdown-figure.png"))
    checkPinPreview(card, qa, "Markdown")
    card.expand.handler?()
    test(reading.panels.count == 1 && reading.pins.cards.count == 1, "Markdown floating panel keeps its card")
    reading.panels.first?.close()
    test(reading.panels.isEmpty, "close Markdown floating picture")
    let note = desk.open(noteURL)!
    d.linkedNote = note
    try await wait { note.editor?.ready == true }
    desk.activate(d)
    card.paper.menu?.performActionForItem(at: 2)
    try await wait { note.editor?.text.contains("#L5") == true }
    test(note.editor!.text.contains("Clio-Images/"), "linked Markdown excerpt has PNG and line reference")
    let href = note.editor!.text.components(separatedBy: "](").last!.components(separatedBy: ")").first!
    note.follow(href)
    test(desk.active === d, "follow encoded excerpt source link")
    note.editor?.text = note.savedText
    desk.close(note)
    if e.linked { e.toggleLink() }
    e.setSourceZoom(1.15)
    e.setPreviewZoom(1.25)
    e.setMode(1)
    await pause()
    e.jump(60)
    await pause(350)
    _ = try await e.web.evaluateJavaScript(
        "document.getElementById('preview').scrollTop=550;window.clio.sendView();true")
    await pause()
    let cursor = e.position.cursor
    test(
        cursor > 0 && e.position.source > 0 && e.position.preview > 450,
        "cursor and both scroll positions recorded")
    desk.close(d)
    let next = desk.open(md)!
    let restored = next.editor!
    try await wait { restored.ready }
    await pause(550)
    test(
        restored.mode == 1 && !restored.linked && restored.sourceZoom == 1.15 && restored.previewZoom == 1.25,
        "restore zoom, mode and sync")
    let y = try await restored.web.evaluateJavaScript("document.getElementById('preview').scrollTop")
    test(
        restored.position.cursor == cursor && (y as? Double ?? 0) > 450,
        "restore cursor and preview: \(restored.position.cursor), \(y as? Double ?? -1)")
    test(restored.markdown?.pins.cards.count == 1, "restore Markdown pin and thumbnail")
    test(
        next.savedNote?.normalized.path == noteURL.normalized.path, "closed linked notebook is still associated"
    )
    restored.markdown?.pins.cards.first?.close.handler?()
    restored.setMode(0)
    test(!next.canCapture && restored.markdown?.pins.isHidden == true, "source-only hides preview controls")
    restored.setMode(2)
    try await wait { (restored.markdown?.viewport.width ?? 0) > 900 }
    test(next.canCapture, "preview-only uses full paper")
    desk.close(next)
    let refsDoc = desk.open(refs)!
    let review = refsDoc.editor!
    review.setMode(2)
    try await wait { review.ready && (review.markdown?.viewport.width ?? 0) > 900 }
    await pause()
    let disclosureCheck = try await review.web.evaluateJavaScript(
        """
        (()=>{
            const p=document.querySelector('#preview'), a=p.querySelector('article')
            const [first,second]=a.querySelectorAll('details'), row=first.querySelector('tbody tr')
            const title=first.querySelector('summary'), edges=document.querySelector('#readingEdges')
            const full=a.clientWidth, closed=!first.open && row.offsetHeight===0
            title.click()
            const opened=first.open && row.offsetHeight>0 && row.dataset.line==='6'
            title.click()
            clio.locateLine(6)
            const located=first.open && !second.open
            const handle=edges.querySelector('[role="separator"]'), bounds=a.getBoundingClientRect()
            const hit=x=>document.elementFromPoint(x,p.getBoundingClientRect().top+40)
            if(edges.childElementCount!==1 || hit(bounds.right+8)!==handle || edges.contains(hit(bounds.left-8)))return false
            const key=k=>handle.dispatchEvent(new KeyboardEvent('keydown',{key:k,shiftKey:true}))
            key('ArrowLeft')
            if(Math.abs(a.clientWidth-(full-80))>1)return false
            key('ArrowRight')
            if(a.clientWidth!==full)return false
            key('ArrowLeft')
            handle.dispatchEvent(new MouseEvent('dblclick'))
            if(a.clientWidth!==full)return false
            for(let i=0;i<8;i++)key('ArrowLeft')
            const table=first.querySelector('table')
            const confined=table.clientWidth<table.scrollWidth && p.scrollWidth===p.clientWidth
            first.open=false
            clio.command('findPreview')
            const q=document.querySelector('#preview-query')
            q.value='检索目标'
            q.dispatchEvent(new Event('input'))
            const found=first.open && !second.open && table.scrollLeft>0
            clio.command('closeFind')
            clio.sendView()
            return full>810 && closed && opened && located && confined && found
        })()
        """)
    test(disclosureCheck as? Bool == true, "disclosures, wide tables, adjustable text width and hidden search hits")
    try await wait { review.position.readingWidth != nil }
    let width = review.position.readingWidth!
    desk.close(refsDoc)
    let restoredRefs = desk.open(refs)!
    let review2 = restoredRefs.editor!
    try await wait { review2.ready }
    await pause()
    let measured = try await review2.web.evaluateJavaScript("document.querySelector('article').clientWidth")
    test(abs((measured as? CGFloat ?? 0) - width) < 2, "Markdown reading width persists per file")
    // Verify cross-paragraph selection leaves the inter-paragraph gap and both margins clear,
    // while rendering tight selection boxes over each selected text line.
    let selection = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const [first,last]=document.querySelectorAll('article > p')
            const sel=getSelection(), a=first.getBoundingClientRect(), b=last.getBoundingClientRect()
            sel.setBaseAndExtent(last.firstChild,3,first.firstChild,1)
            const info=clio.selectionInfo()
            if(info?.text.replace(/\\s/g,'')!=='一段包含斜体引文。第二段' || info.line!==+first.dataset.line)return null
            last.dispatchEvent(new MouseEvent('mouseup',{bubbles:true,button:0}))
            return {
                gap:{x:a.left-32,y:(a.bottom+b.top)/2-1,width:a.width+64,height:2},
                line:{x:a.left-32,y:a.top,width:a.width+64,height:Math.max(4,a.height)}
            }
        })()
        """)
    guard let strips = selection as? [String: Any],
        let gapInfo = strips["gap"] as? [String: Any], let gapStrip = MarkdownReading.rect(gapInfo),
        let lineInfo = strips["line"] as? [String: Any], let lineStrip = MarkdownReading.rect(lineInfo)
    else {
        throw TeXFailure("Markdown cross-paragraph text or source line")
    }
    try await wait { review2.markdown?.selectionBar.isHidden == false }
    let layerCheck = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const [first]=document.querySelectorAll('article > p')
            const a=first.getBoundingClientRect(), boxes=Array.from(document.querySelectorAll('#selectionLayer i')).map(el=>el.getBoundingClientRect())
            return boxes.length===2 && boxes.every(r=>r.left>=a.left-1 && r.right<=a.right+1)
        })()
        """)
    test(layerCheck as? Bool == true, "cross-paragraph selection renders two bounded line boxes")
    let gapConfig = WKSnapshotConfiguration()
    gapConfig.rect = gapStrip.integral
    let gapSwatch = try await review2.web.takeSnapshot(configuration: gapConfig)
    let gapPixels = NSBitmapImageRep(data: gapSwatch.tiffRepresentation!)!
    let gapSamples = [0.03, 0.5, 0.97].compactMap { fraction in
        gapPixels.colorAt(x: Int(fraction * Double(gapPixels.pixelsWide)), y: gapPixels.pixelsHigh / 2)
    }
    test(
        gapSamples.count == 3 && gapSamples[0] == gapSamples[1] && gapSamples[0] == gapSamples[2],
        "cross-paragraph selection leaves inter-paragraph gap and both margins clear")
    let lineConfig = WKSnapshotConfiguration()
    lineConfig.rect = lineStrip.integral
    let lineSwatch = try await review2.web.takeSnapshot(configuration: lineConfig)
    let linePixels = NSBitmapImageRep(data: lineSwatch.tiffRepresentation!)!
    let lineLeft = linePixels.colorAt(x: Int(0.03 * Double(linePixels.pixelsWide)), y: linePixels.pixelsHigh / 2)
    let lineRight = linePixels.colorAt(x: Int(0.97 * Double(linePixels.pixelsWide)), y: linePixels.pixelsHigh / 2)
    let firstBoxX = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const r=document.querySelector('#selectionLayer i').getBoundingClientRect()
            return (r.left+r.right)/2
        })()
        """) as? CGFloat ?? 0
    let sampleRelX = max(0.08, min(0.92, Double((firstBoxX - lineStrip.integral.minX) / lineStrip.integral.width)))
    let samplePxX = Int(sampleRelX * Double(linePixels.pixelsWide))
    let lineTinted = (0..<linePixels.pixelsHigh).contains { py in
        guard let c = linePixels.colorAt(x: samplePxX, y: py), let lineLeft else { return false }
        return c != lineLeft
    }
    test(
        lineLeft != nil && lineLeft == lineRight && lineTinted,
        "selected line tints inside the reading column and leaves both margins clear")
    let wrappedCheck = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const p=document.querySelectorAll('article > p')[2]
            const t=p.firstChild, needle='后续行的文字选中框', idx=t.data.indexOf(needle)
            if(idx<0) return false
            p.scrollIntoView({block:'center'})
            const range=document.createRange()
            range.setStart(t,idx); range.setEnd(t,idx+needle.length)
            const sel=getSelection()
            sel.removeAllRanges(); sel.addRange(range)
            return true
        })()
        """)
    test(wrappedCheck as? Bool == true, "select wrapped line substring in third paragraph")
    await pause(100)
    let centeringCheck = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const p=document.querySelectorAll('article > p')[2]
            const layer=document.getElementById('selectionLayer')
            const sel=getSelection()
            if(!sel.rangeCount || layer.childElementCount!==1) return null
            const r=sel.getRangeAt(0).getBoundingClientRect()
            const box=layer.firstElementChild.getBoundingClientRect()
            const lr=layer.getBoundingClientRect()
            const onLaterLine=r.top>p.getBoundingClientRect().top+16
            const symmetric=Math.abs((r.top-box.top)-(box.bottom-r.bottom))<1.5
            const tight=box.height<r.height+7
            const bounded=lr.width>=box.width-1 && lr.height>=box.height-1 && box.left>=lr.left-0.5 && box.right<=lr.right+0.5 && box.top>=lr.top-0.5 && box.bottom<=lr.bottom+0.5
            document.body.classList.add('clio-capture')
            const hiddenOnCapture=getComputedStyle(layer).visibility==='hidden'
            document.body.classList.remove('clio-capture')
            return onLaterLine && symmetric && tight && bounded && hiddenOnCapture ? lr.width : null
        })()
        """)
    let fullSelWidth = centeringCheck as? CGFloat ?? 0
    test(fullSelWidth > 0, "wrapped line selection box is vertically centered, tight, bounded, and hidden during capture")
    _ = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const p=document.querySelectorAll('article > p')[2]
            const t=p.firstChild, needle='后续行', idx=t.data.indexOf(needle)
            const range=document.createRange()
            range.setStart(t,idx); range.setEnd(t,idx+needle.length)
            const sel=getSelection()
            sel.removeAllRanges(); sel.addRange(range)
            return true
        })()
        """)
    await pause(100)
    let shrunkWidth = try await review2.web.evaluateJavaScript(
        "document.getElementById('selectionLayer').getBoundingClientRect().width") as? CGFloat ?? 0
    test(shrunkWidth > 0 && shrunkWidth < fullSelWidth * 0.6, "shrinking selection contracts the selection layer bounds")
    _ = try await review2.web.evaluateJavaScript("getSelection().removeAllRanges();true")
    await pause(100)
    let clearedCheck = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const layer=document.getElementById('selectionLayer')
            return layer.childElementCount===0 && getComputedStyle(layer).display==='none'
        })()
        """)
    test(clearedCheck as? Bool == true, "clearing selection empties and hides the selection overlay")
    // Verify collapsed <details> bodies never leak stale selection rects or toolbars.
    let openTableSel = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const d=document.querySelector('details')
            d.open=true
            const tbl=d.querySelector('table')
            const r=document.createRange()
            r.selectNodeContents(tbl)
            const s=getSelection()
            s.removeAllRanges(); s.addRange(r)
            return true
        })()
        """)
    await pause(100)
    let openTableCount = try await review2.web.evaluateJavaScript(
        "document.getElementById('selectionLayer').childElementCount") as? Int ?? 0
    test(openTableSel as? Bool == true && openTableCount > 0, "open disclosure table selection paints rects")
    _ = try await review2.web.evaluateJavaScript("document.querySelector('summary').click();true")
    await pause(150)
    let collapsedCheck = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const d=document.querySelector('details')
            const layer=document.getElementById('selectionLayer')
            return !d.open && layer.childElementCount===0 && getComputedStyle(layer).display==='none' && clio.selectionInfo()===null
        })()
        """)
    test(collapsedCheck as? Bool == true, "collapsing disclosure clears hidden table selection and overlay")
    _ = try await review2.web.evaluateJavaScript(
        """
        (()=>{
            const sEl=document.querySelector('summary')
            const p=document.querySelector('article > p')
            const r=document.createRange()
            r.setStart(sEl.firstChild,0); r.setEnd(p.firstChild,4)
            const s=getSelection()
            s.removeAllRanges(); s.addRange(r)
            return true
        })()
        """)
    await pause(100)
    let spannedClosedCount = try await review2.web.evaluateJavaScript(
        "document.getElementById('selectionLayer').childElementCount") as? Int ?? 0
    test(
        spannedClosedCount == 3,
        "selection spanning closed disclosures only highlights both visible summaries and paragraph (got \(spannedClosedCount))")
    try await checkScrolledSelection(review2.web)
    _ = try await review2.web.evaluateJavaScript("getSelection().removeAllRanges();true")
    await pause(60)
    _ = try await review2.web.evaluateJavaScript(
        "clio.locateLine(6);document.querySelector('details a').click();true")
    try await wait { desk.active?.file?.normalized == noteURL.normalized }
    test(desk.active?.kind == "md", "Chinese relative link inside a disclosure opens in Clio")
    if let linked = desk.active { desk.close(linked) }
    desk.close(restoredRefs)
    let retex = desk.open(tex)!
    test(
        retex.editor?.mode == 0 && retex.editor?.sourceZoom == 1.25 && retex.editor?.live == false,
        "restore TeX state without automatic compilation")
    desk.close(retex)
    // The same PDF reading tools are available in generated TeX output,
    // without granting compilation permission or changing source bytes.
    let pdf = dir.appendingPathComponent("示例.pdf")
    try fm.copyItem(at: desk.examples.appendingPathComponent("圆柱绕流.pdf"), to: pdf)
    for prefix in ["document-v1:", "reading:", "pins:", "note:", "page:"] { keys.append(prefix + pdf.path) }
    let paper = desk.open(pdf)!
    let r = paper.reader!
    let t2 = desk.open(tex)!
    let gen = t2.editor!.reader!
    t2.editor!.chooseMode(1)
    test(gen.load(try Data(contentsOf: pdf)), "TeX preview fixture")
    gen.isHidden = false
    test(t2.canCapture && gen.previewOwner === t2, "TeX preview can capture and quote")
    let rect = CGRect(x: 80, y: 405, width: 190, height: 65)
    let clip = Clipping(page: 1, rect: rect)
    gen.pins.add(gen.snapshot(gen.current!.page(at: 1)!, rect), page: 1, title: "框选", rect: rect)
    t2.editor!.setMode(0)
    test(!t2.canCapture, "no screenshot button in TeX source mode")
    let memo = desk.open(noteURL)!
    t2.linkedNote = memo
    try await wait { memo.editor?.ready == true }
    clip.excerpt(gen)
    try await wait { memo.editor?.text.contains(".tex#page=2&rect=") == true }
    test(
        !t2.dirty && memo.editor!.text.contains("Clio-Images/"),
        "TeX screenshot links to TeX rather than a temporary PDF")
    memo.editor?.text = memo.savedText
    desk.close(memo)
    desk.close(t2)
    desk.activate(paper)
    r.setNavigator(true, mode: .bookmarks)
    r.go(1)
    await pause()
    r.pins.add(r.snapshot(r.current!.page(at: 1)!, rect), page: 1, title: "框选", rect: rect)
    desk.close(paper)
    let reopened = desk.open(pdf)!
    await pause()
    test(
        reopened.reader!.navigatorVisible && reopened.reader!.nav?.mode == .bookmarks
            && reopened.reader!.pins.cards.count == 1,
        "reopening PDF restores sidebar, tab and pinned area")
    reopened.reader!.setNavigator(false)
    let source = desk.open(tex)!
    let compare = desk.open(md)!
    let notes = desk.open(noteURL)!
    reopened.linkedNote = notes
    desk.activate(reopened)
    desk.splitWith(compare)
    guard desk.groups.count == 2 else { throw TeXFailure("split") }
    _ = desk.divide(desk.groups[1], adding: notes, side: .down)
    guard case .fork(let fork) = desk.tree, case .fork(let inner) = fork.b else {
        throw TeXFailure("nested split")
    }
    fork.ratio = 0.43
    inner.ratio = 0.63
    compare.editor!.chooseMode(2)
    notes.editor!.chooseMode(0)
    desk.activate(compare)
    _ = desk.openFolder(dir)
    desk.folder?.preferredWidth = 211
    desk.placeViews()
    await pause(400)
    let space = dir.appendingPathComponent("论文.cliospace")
    let colors = desk.tabs.map { ($0.title, $0.tintIndex) }
    let snapshot = ReadingWorkspace(desk)!
    desk.workspace = try snapshot.publish(space, expected: nil, in: desk)
    let json = try String(contentsOf: space, encoding: .utf8)
    test(
        !json.contains("势流与环量") && !json.contains("%PDF") && !json.contains("base64")
            && !json.contains("velocity("), "workspace is a layout and file references only")
    test(
        desk.tabs.count == 4 && desk.groups.count == 3 && desk.group(of: source) === desk.group(of: reopened),
        "four files, three panes and one background tab")
    desk.closeWorkspace()
    test(
        desk.tabs.isEmpty && desk.folder == nil && desk.workspace == nil, "close workspace keeps layout on disk"
    )
    try "## 外部编辑后的最新原文".write(to: md, atomically: true, encoding: .utf8)
    // Exercise the production recent-item path in the isolated QA suite.
    let cardURL = qa.folder.appendingPathComponent("研究笔记-\(UUID().uuidString.prefix(6)).cliospace")
    try fm.copyItem(at: space, to: cardURL)
    let db = UserDefaults.standard
    let prefs = ["clioRecent", "clioRecentDates", "clioSeededExamples"].map { ($0, db.object(forKey: $0)) }
    do {
        defer {
            for (key, value) in prefs { db.set(value, forKey: key) }
            try? fm.removeItem(at: cardURL)
        }
        db.set(["example:圆柱绕流.pdf", "example:阅读笔记.md"], forKey: "clioRecent")
        desk.remember(cardURL)
        (desk.split.arrangedSubviews.first as? LibraryView)?.reloadRows()
        await pause(320)
        test(desk.recent.first?.path == cardURL.path, "workspace shares the home gallery with documents")
        capture(desk.root, "Workspace-home", qa)
        desk.forget(cardURL)
        test(
            fm.fileExists(atPath: cardURL.path) && !desk.recent.contains(cardURL),
            "removing workspace from history leaves saved file intact")
    }
    let stored = try ReadingWorkspace.read(space)
    try desk.restoreWorkspace(stored, from: space) { _, _ in nil }
    await pause(500)
    test(
        colors.allSatisfy { title, tint in desk.tabs.contains { $0.title == title && $0.tintIndex == tint } }
            && Set(desk.visible.map(\.tintIndex)).count == 3, "workspace retains each document tint")
    test(
        desk.groups.count == 3 && desk.tabs.count == 4 && desk.active?.file == md
            && desk.active?.editor?.mode == 2,
        "workspace restores active preview, nested splits and background tabs")
    test(
        desk.active?.editor?.text.contains("外部编辑后的最新原文") == true && desk.active?.dirty == false,
        "restore takes current disk contents and leaves them clean")
    test(
        desk.folder?.root.url.path == dir.path && desk.folder?.preferredWidth == 211
            && desk.left?.linkedNote === desk.groups.last?.selected,
        "folder and linked note restored")
    guard case .fork(let restoredFork) = desk.tree, case .fork(let nested) = restoredFork.b else {
        throw TeXFailure("restored tree")
    }
    test(
        restoredFork.across && !nested.across && abs(nested.ratio - 0.63) < 0.001
            && abs(restoredFork.ratio - 0.43) < 0.001, "restore each split proportion on its own axis")
    capture(desk.root, "Workspace-restored", qa)
    restoredFork.ratio = 0.55
    desk.checkpointWorkspace()
    guard case .split(_, let updated, _, _) = try ReadingWorkspace.read(space).layout else {
        throw TeXFailure("checkpoint")
    }
    test(abs(updated - 0.55) < 0.001 && desk.workspace?.paused == false, "workspace autosaves adjusted split")
    desk.closeWorkspace()
    let live = desk.open(md)!
    try await wait { live.editor?.ready == true }
    live.editor?.append("\n\n本地尚未保存")
    try await wait { live.dirty }
    desk.showHome()
    _ = desk.open(space)
    test(
        !desk.showingHome && desk.readingDocument != nil && desk.groups.count == 3
            && desk.visible.allSatisfy { $0.body.superview === desk.split },
        "opening a workspace from Home presents the restored panes in the reused window")
    test(
        desk.workspace != nil && desk.tabs.filter { $0.matches(md) }.count == 1
            && desk.tabs.contains { $0 === live } && live.editor?.text.contains("本地尚未保存") == true,
        "restore reuses the live unsaved buffer without duplicating a tab")
    live.editor?.text = live.savedText
    desk.closeWorkspace()
    test(
        (try? String(contentsOf: md, encoding: .utf8)) == "## 外部编辑后的最新原文",
        "workspace saves never write through to original documents")
    let replacement = dir.appendingPathComponent("重命名.tex")
    try fm.moveItem(at: tex, to: replacement)
    let baseline = try Data(contentsOf: space)
    try desk.restoreWorkspace(try ReadingWorkspace.read(space), from: space) { _, _ in nil }
    test(desk.workspace?.paused == true && desk.tabs.count == 3, "missing files pause automatic updates")
    desk.closeWorkspace()
    test((try? Data(contentsOf: space)) == baseline, "partial restore cannot erase missing references")
    try desk.restoreWorkspace(try ReadingWorkspace.read(space), from: space) { old, _ in
        old == tex ? replacement : nil
    }
    test(
        desk.workspace?.paused == false && desk.tabs.contains { $0.matches(replacement) },
        "relink a moved source with the same document type")
    desk.checkpointWorkspace()
    let thirdParty = Data("external change".utf8)
    try thirdParty.write(to: space, options: .atomic)
    desk.folder?.toggleVisibility()
    desk.checkpointWorkspace()
    test(
        desk.workspace?.paused == true && (try? Data(contentsOf: space)) == thirdParty,
        "refuse to overwrite external workspace edits")
    desk.closeWorkspace()
    test((try? ReadingWorkspace.read(space)) == nil, "invalid workspace does not replace open documents")
    for file in [replacement] {
        for prefix in ["document-v1:", "pins:", "note:"] { keys.append(prefix + file.path) }
    }
}

@MainActor private func checkWritingLayout(_ web: WKWebView) async throws {
    let script = #"""
        const wait=(ms=90)=>new Promise(done=>setTimeout(done,ms))
        const q=s=>document.querySelector(s), row=s=>q(s).getBoundingClientRect()
        const text=clio.getText(), result={}
        const positions=()=>Array.from(q('.cm-content').children).slice(0,15).map(el=>el.getBoundingClientRect().top)
        const equal=(a,b,tol=0.5)=>a.length===b.length && a.every((n,i)=>Math.abs(n-b[i])<=tol)
        const layout=selectors=>selectors.flatMap(sel=>{
          const r=row(sel)
          return [r.x,r.y,r.width,r.height]
        })
        const resume=async pos=>{clio.resumeView(pos,0,0,50,0,0);await wait()}
        await resume(0)
        const baseline=positions()
        // The preview table is also the full-width horizontal scroll host.
        // Compare the visible cells, not the width of that scroll viewport.
        const writing=layout(['.cm-md-h1','.cm-md-table th','.cm-md-table td:last-child'])
        const delta=[]
        for(const at of [text.indexOf('势函数'),text.indexOf('\n')+1,text.indexOf('```python')+1,0]){
          await resume(at)
          delta.push(...positions().map((y,i)=>Math.abs(y-baseline[i])))
        }
        for(const selector of ['.cm-md-inline-math','.cm-md-display-math']){
          q(selector).dispatchEvent(new MouseEvent('mousedown',{button:0,bubbles:true,cancelable:true}))
          await wait()
          const field=q('.cm-md-tex-input')
          if(!field) throw Error('Missing formula editor for '+selector)
          delta.push(...positions().map((y,i)=>Math.abs(y-baseline[i])))
          field.value='x+1'
          field.dispatchEvent(new Event('input',{bubbles:true}))
          field.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}))
          await wait()
        }
        result.movement=Math.max(...delta)
        result.cancel=clio.getText()===text && !q('.cm-md-tex-input')
        clio.setPresentation(2,false)
        await wait()
        const preview=layout(['article h1','article table th','article table td:last-child'])
        result.parity=equal(writing,preview,2)
        result.difference=Math.max(...writing.map((n,i)=>Math.abs(n-preview[i])))
        const p=q('#preview')
        const target=Array.from(q('article').children).find(el=>el.textContent.startsWith('测点62，'))
        p.scrollTop=target.offsetTop-100
        await wait()
        const y=target.getBoundingClientRect().top
        clio.setPresentation(0,true)
        await wait(180)
        const other=Array.from(q('.cm-content').children).find(el=>el.textContent.startsWith('测点62，'))
        result.anchor=Math.abs((other?.getBoundingClientRect().top??-10000)-y)
        clio.setPresentation(2,false)
        await wait()
        // Fractional line metrics used to accumulate one pixel on each switch.
        for(let i=0;i<3;i++){
          clio.setPresentation(0,true)
          await wait()
          clio.setPresentation(2,false)
          await wait()
        }
        result.back=Math.abs(target.getBoundingClientRect().top-y)
        p.scrollTop=0
        clio.setPresentation(0,true)
        await resume(0)
        const grid=()=>layout(['.cm-md-table'])
        const initial=grid()
        q('.cm-md-table td .cm-md-cell-text').focus()
        const type=value=>{
          const el=document.activeElement
          if(!el.classList.contains('cm-md-cell-text')) throw Error('Table cell lost focus')
          el.textContent=value
          el.dispatchEvent(new Event('input',{bubbles:true}))
        }
        const key=k=>document.activeElement.dispatchEvent(new KeyboardEvent('keydown',{key:k,bubbles:true,cancelable:true}))
        type('**速度分量**')
        result.steady=equal(grid(),initial)
        key('Tab')
        await wait()
        result.tab=document.activeElement.closest('td')?.dataset.col==='1' && clio.getText().includes('**速度分量**')
        type('取消修改')
        key('Escape')
        clio.command('undo')
        await wait()
        result.undo=clio.getText()===text
        q('.cm-md-table td .cm-md-cell-text').focus()
        type('未失焦的草稿')
        const saved=clio.flushInput()
        result.save=saved?.text===text.replace('| 速度 |','| 未失焦的草稿 |') &&
          document.activeElement.closest('td')?.dataset.col==='0'
        type('鼠标换格')
        const next=q('.cm-md-table td:nth-child(2) .cm-md-cell-text')
        const box=next.getBoundingClientRect()
        next.dispatchEvent(new MouseEvent('mousedown',{bubbles:true,cancelable:true,button:0,
          clientX:box.left+3,clientY:box.top+5}))
        await wait()
        result.pointer=clio.getText().includes('鼠标换格') && document.activeElement.closest('td')?.dataset.col==='1'
        clio.command('undo')
        clio.command('undo')
        await resume(0)
        result.restored=clio.getText()===text
        // Scrolling well beyond the cell removes its DOM node without
        // reliably firing blur in WebKit. Save and undo must still see it.
        const cell=q('.cm-md-table td .cm-md-cell-text')
        cell.focus()
        type('滚动前的草稿')
        const scroller=q('.cm-scroller')
        scroller.scrollTop=scroller.scrollHeight
        await wait(150)
        clio.finishDropCaret(0,0)
        await wait()
        result.evicted=!cell.isConnected &&
          clio.flushInput()?.text===text.replace('| 速度 |','| 滚动前的草稿 |')
        clio.command('undo')
        await resume(0)
        result.evictedUndo=clio.getText()===text
        const draftFormula=async()=>{
          q('.cm-md-inline-math').dispatchEvent(new MouseEvent('mousedown',{button:0,bubbles:true,cancelable:true}))
          await wait()
          const field=q('.cm-md-tex-input')
          field.value='a_{max}'
          field.dispatchEvent(new Event('input',{bubbles:true}))
        }
        const edited=text.replace('$a$','$a_{max}$')
        await draftFormula()
        clio.insertTable(2,2)
        result.insertAfterDraft=clio.getText().includes('$a_{max}$') && clio.getText().includes('| 列1 | 列2 |')
        clio.command('undo')
        result.insertAfterDraft &&= clio.getText()===edited
        clio.command('undo')
        await resume(0)
        await draftFormula()
        const wordAt=text.indexOf('来流速度')
        clio.replaceRangeText(wordAt,wordAt+4,'入口速度')
        result.mapDraft=clio.getText()===edited.replace('来流速度','入口速度')
        clio.command('undo')
        clio.command('undo')
        await resume(0)
        result.mapDraft &&= clio.getText()===text
        // Check actual rendered glyphs, not row boxes. A series of invisible
        // margins can yield perfect preview parity while CM hits another line.
        clio.resumeView(0,0,0,50,430,0)
        await wait(120)
        clio.revealSource(text.indexOf('这里是'))
        await wait(180)
        // Offscreen WKWebViews can defer the requested scroll until CM's
        // next layout read. Finish that before acquiring screen coordinates.
        clio.finishDropCaret(0,0)
        const glyphAt=(word,index)=>{
          const walker=document.createTreeWalker(q('.cm-content'),NodeFilter.SHOW_TEXT)
          let node
          while((node=walker.nextNode()) && !node.data.includes(word)) {}
          if(!node) throw Error('Missing writing target '+word)
          const i=node.data.indexOf(word)+index
          const range=new Range()
          range.setStart(node,i)
          range.setEnd(node,i+1)
          // WebKit can also return a zero-width rect on the previous visual line.
          return Array.from(range.getClientRects()).find(r=>r.width>0)
        }
        // Revealing the editable ## must preserve even the interior line break.
        const heading=text.split('\n').find(s=>s.startsWith('## ')).slice(3)
        const titleRects=()=>Array.from(heading,(_,i)=>glyphAt(heading,i))
        const before=titleRects()
        // The CJK font's glyph boxes can overlap vertically by a few pixels.
        const firstMid=before[0].top+before[0].height/2
        const second=before.findIndex(r=>r.top>firstMid)
        if(second<0) throw Error('Expected a wrapped heading in the narrow reading column')
        const hitErrors=[]
        for(const [word,offset] of [[heading,second],['未解之题',0],['未解之题',2],['下文讨论',1],['未解之题',4],['这里是',2]]){
          const end=offset===word.length, glyph=glyphAt(word,offset-Number(end))
          const x=glyph.left+glyph.width*(end ? .8 : .2), y=glyph.top+glyph.height/2
          const at=clio.finishDropCaret(x,y), expected=text.indexOf(word)+offset
          for(const type of ['mousedown','mouseup']){
            document.elementFromPoint(x,y).dispatchEvent(new MouseEvent(type,{
              clientX:x,clientY:y,button:0,buttons:type==='mousedown'?1:0,
              detail:1,view:window,bubbles:true,cancelable:true
            }))
          }
          await wait(60)
          clio.finishDropCaret(0,0)
          // CodeMirror hides its cursor in background test windows. Read the
          // position of the drawn cursor without forcing focus on the window.
          const cursor=q('.cm-cursor')
          const display=cursor.style.display
          cursor.style.display='block'
          const caret=cursor.getBoundingClientRect()
          cursor.style.display=display
          const dx=Math.abs(caret.left-(end?glyph.right:glyph.left))
          if(at!==expected || dx>2 || caret.top>y || caret.bottom<y) hitErrors.push([word,offset,at-expected,dx,caret.top-y])
          if(word===heading){
            const mark=row('.cm-md-h2 .cm-md-mark')
            result.wrapped=titleRects().every((r,i)=>Math.abs(r.left-before[i].left)<.5 && Math.abs(r.top-before[i].top)<.5)
              && mark.right<before[0].left && Math.abs(mark.top+mark.height/2-firstMid)<2
              && clio.getText()===text
          }
        }
        result.hits=JSON.stringify(hitErrors)
        await resume(0)
        return result
        """#
    let checks = try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page)
        as? [String: Any] ?? [:]
    let shift = checks["movement"] as? Double ?? .infinity
    test(shift < 0.5, "caret, blank lines, code fences and both formula editors keep writing layout stable (\(shift) px)")
    test(checks["cancel"] as? Bool == true, "Escape discards both equation drafts")
    test(checks["parity"] as? Bool == true, "writing and preview match heading and table geometry (max error \(checks["difference"] ?? "?") px)")
    let away = checks["anchor"] as? Double ?? .infinity, back = checks["back"] as? Double ?? .infinity
    test(away < 2 && back < 2, "writing and preview preserve the visible paragraph away from the caret (\(away), \(back) px)")
    test(checks["hits"] as? String == "[]", "writing mouse hits and visible caret match the heading and adjacent paragraphs (\(checks["hits"] ?? "?"))")
    test(checks["wrapped"] as? Bool == true, "editing the second visual line preserves wrapping and the heading marker stays on the first line")
    test(checks["insertAfterDraft"] as? Bool == true, "inserting a table retains the pending equation as a separate undo step")
    test(checks["mapDraft"] as? Bool == true, "a replacement below an equation draft follows its change in length")
    for name in ["steady", "tab", "undo", "save", "pointer", "restored", "evicted", "evictedUndo"] {
        test(checks[name] as? Bool == true, "writing table draft \(name)")
    }
}

@MainActor private func checkScrolledSelection(_ web: WKWebView) async throws {
    let script = """
        const p=document.querySelector('#preview'), a=p.querySelector('article')
        const layer=p.querySelector('#selectionLayer'), sel=getSelection()
        const [d,second,sample]=a.querySelectorAll('details'), table=d.querySelector('table'), pre=a.querySelector('article > pre')
        const settle=()=>new Promise(resolve=>setTimeout(resolve,100))
        const results={}
        async function roundTrip(container,text) {
            container.scrollIntoView({block:'start'})
            container.scrollLeft=0
            sel.setBaseAndExtent(text,0,text,3)
            await settle()
            const initial=layer.childElementCount
            container.scrollLeft=container.scrollWidth
            await settle()
            const hidden=container.scrollLeft>40 && !layer.childElementCount
            container.scrollLeft=0
            await settle()
            return initial===1 && hidden && layer.childElementCount===1 && sel.toString()===text.data.slice(0,3)
        }
        d.open=true
        const cell=table.querySelector('tbody td code').firstChild
        results.table=await roundTrip(table,cell)
        const para=a.querySelector('article > p')
        sel.setBaseAndExtent(para.firstChild,3,cell,2)
        d.open=false
        await settle()
        const summary=second.querySelector('summary'), between=clio.selectionInfo()
        results.summary=between?.line===+summary.dataset.line && between.text==='附表\\n第一段'
            && sel.anchorNode===para.firstChild && sel.focusNode===summary.firstChild
        second.open=true
        sel.setBaseAndExtent(second.querySelector('p').firstChild,1,para.firstChild,3)
        second.open=false
        await settle()
        const excerpt=clio.selectionInfo()
        results.fold=excerpt?.line===+para.dataset.line && excerpt.text==='第一段'
            && sel.anchorNode===para.firstChild && sel.anchorOffset===0
        const code=pre.querySelector('code').firstChild
        results.code=await roundTrip(pre,code)
        sel.setBaseAndExtent(code,0,code,400)
        await settle()
        const partial=clio.selectionInfo(), box=pre.getBoundingClientRect()
        results.clipped=partial?.text.length===400 && partial.x>=box.left && partial.x+partial.width<=box.right+1
        const r=document.createRange()
        r.selectNodeContents(pre)
        sel.removeAllRanges()
        sel.addRange(r)
        await settle()
        const bounded=()=>layer.childElementCount>0 && layer.childElementCount<200
        const start=bounded()
        p.scrollTop=p.scrollHeight
        await settle()
        const end=layer.lastElementChild?.getBoundingClientRect()
        const full=clio.selectionInfo()?.text
        results.long=start && bounded() && end?.bottom>0 && end.bottom<=p.getBoundingClientRect().bottom+1
            && full?.startsWith('start ') && full.length>75000 && full.trimEnd().endsWith('end')
        sample.open=true
        sample.scrollIntoView()
        r.selectNodeContents(sample)
        sel.removeAllRanges()
        sel.addRange(r)
        await settle()
        const tokens=sample.querySelector('code').children
        const middle=tokens[Math.floor(tokens.length/2)]
        middle.scrollIntoView({block:'center'})
        await settle()
        const mid=middle.getBoundingClientRect()
        results.nested=bounded() && Array.from(layer.children).some(node=>{
            const box=node.getBoundingClientRect()
            return box.top<=mid.top && box.bottom>=mid.bottom && box.left<=mid.left && box.right>=mid.right
        }) && sel.toString().trimEnd().endsWith('const last = 3;')
        sel.setBaseAndExtent(middle.firstChild,0,code,5)
        sample.open=false
        await settle()
        const trimmed=clio.selectionInfo()
        results.trimmed=trimmed?.text==='start' && trimmed.line===+code.parentElement.dataset.line
        sel.removeAllRanges()
        p.scrollTop=0
        return results
        """
    let checks: [String: Bool] = try await withCheckedThrowingContinuation { continuation in
        web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
            continuation.resume(with: result.map { $0 as? [String: Bool] ?? [:] })
        }
    }
    test(checks["table"] == true, "table selection returns after scrolling fully out of view")
    test(checks["code"] == true, "code selection returns after scrolling fully out of view")
    test(checks["summary"] == true, "backward selection keeps an intervening visible summary and its line")
    test(checks["fold"] == true, "folded selection starts its excerpt at the first visible paragraph")
    test(checks["clipped"] == true, "toolbar follows the visible code while copying the full range")
    test(checks["long"] == true, "long code selection retains the last line with a bounded overlay")
    test(checks["nested"] == true, "selection inside a long highlighted disclosure follows the visible tokens")
    test(checks["trimmed"] == true, "closing a long disclosure clips to the following selected code and line")
}
