import AppKit
import WebKit

@MainActor func checkMemory(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    Task { @MainActor in
        do { try await verifyMemory(desk, qa) } catch { test(false, "document memory: \(error)") }
        done()
    }
}
@MainActor private func verifyMemory(_ desk: Desk, _ qa: URL) async throws {
    let dir = qa.appendingPathComponent("Read-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    var keys = [String]()
    let oldAppearance = desk.window.appearance
    let oldFrame = desk.window.frame
    let md = dir.appendingPathComponent("方法 & 公式.md")
    let tex = dir.appendingPathComponent("模型.tex")
    let noteURL = dir.appendingPathComponent("笔记.md")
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

        ## 结果

        """#
    try (raw + String(repeating: "\n\n速度沿径向变化，远处趋近来流。", count: 100)).write(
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
    for file in [md, tex, noteURL] {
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
    _ = desk.open(space)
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
