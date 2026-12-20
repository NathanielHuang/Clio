import AppKit

@MainActor func checkFolders(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    Task { @MainActor in
        await verifyFolders(desk, qa)
        done()
    }
}

@MainActor private func verifyFolders(_ desk: Desk, _ qa: URL) async {
    let base = qa.appendingPathComponent("流体力学", isDirectory: true)
    let sub = base.appendingPathComponent("章节", isDirectory: true)
    let pdf = base.appendingPathComponent("圆柱绕流.pdf")
    let md = base.appendingPathComponent("阅读笔记.md")
    let txt = base.appendingPathComponent("资料.txt")
    let tex = sub.appendingPathComponent("边界条件.tex")
    let oldFrame = desk.window.frame
    let initial = desk.recent
    defer {
        desk.closeFolder()
        for tab in desk.tabs {
            if let editor = tab.editor { editor.text = tab.savedText }
            desk.close(tab)
        }
        desk.window.setFrame(oldFrame, display: false)
        desk.layout()
    }
    func wait(_ ready: () -> Bool, line: Int = #line) async -> Bool {
        for _ in 0..<100 {
            if ready() { return true }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        test(false, "folder workflow timed out at line \(line)")
        return false
    }
    do {
        try fm.createDirectory(at: sub, withIntermediateDirectories: true)
        try fm.createDirectory(
            at: base.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        try Data(contentsOf: desk.examples.appendingPathComponent(pdf.name)).write(to: pdf)
        for url in [
            md, txt, tex, sub.appendingPathComponent("对照.tex"), sub.appendingPathComponent("附录.tex"),
            base.appendingPathComponent(".private.md"), base.appendingPathComponent("log.aux"),
            base.appendingPathComponent("paper.synctex.gz"),
        ] {
            try "# 测试\n\n初始正文".write(to: url, atomically: true, encoding: .utf8)
        }
    } catch {
        test(false, "folder example files")
        return
    }
    let drop = FileDrag(desk, CGPoint(x: 120, y: 95), [base])
    let accepted = desk.root.draggingEntered(drop) == .copy && desk.root.performDragOperation(drop)
    desk.root.draggingEnded(drop)
    drop.draggingPasteboard.releaseGlobally()
    guard accepted, let folder = desk.folder else {
        test(false, "home accepts a directory")
        return
    }
    let outline = folder.outline
    func click(_ file: URL, twice: Bool = false) {
        guard
            let index = (0..<outline.numberOfRows).first(where: {
                (outline.item(atRow: $0) as? FolderEntry)?.url.path == file.path
            })
        else {
            test(false, "row found \(file.name)")
            return
        }
        outline.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        _ = outline.sendAction(twice ? outline.doubleAction : outline.action, to: outline.target)
        desk.root.layoutSubtreeIfNeeded()
    }

    guard await wait({ folder.root.children != nil }) else { return }
    test(
        outline.numberOfRows == 4 && folder.root.children?.first?.url.name == sub.name
            && folder.root.children?.first?.children == nil,
        "only visible documents and unscanned subfolders on launch")
    test(
        desk.active == nil && folder.dockWidth > 0
            && desk.split.arrangedSubviews.first?.frame.minX == folder.dockWidth,
        "folder opens on home without opening arbitrary documents")
    capture(desk.root, "Folder-home", qa)
    click(sub)

    guard await wait({ outline.numberOfRows == 7 }) else { return }
    click(tex)
    test(
        desk.active?.kind == "tex" && desk.active?.folderPreview == true
            && desk.active?.editor?.busy == false,
        "child preview is available without compiling")
    click(txt)
    test(
        desk.tabs.count == 1 && desk.active?.file?.path == txt.path
            && desk.active?.folderPreview == true,
        "single click reuses only a clean preview")
    if let doc = desk.active, let editor = doc.editor {
        editor.text += "\n编辑"
        doc.touch()
        click(pdf)
        test(
            desk.tabs.count == 2 && desk.tabs.contains { $0 === doc } && !doc.folderPreview
                && doc.dirty,
            "edited preview survives the next click")
        editor.text = doc.savedText
        doc.touch()
    }
    guard let paper = desk.active, let reader = paper.reader else {
        test(false, "open PDF from folder")
        return
    }
    click(pdf, twice: true)
    test(
        !paper.folderPreview && desk.tabs.count == 2 && desk.recent == initial,
        "double click keeps the existing tab without duplicating it")
    let button = desk.header.first.navigatorButton
    button?.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    test(
        reader.navigatorVisible && folder.shown && folder.dockWidth > 0
            && reader.frame.minX == folder.dockWidth
            && desk.header.first.frame.minX == reader.frame.minX
            && reader.nav?.frame.minX == 0,
        "folder and PDF navigator are separate, aligned and independently visible")
    let mid = folder.toggle.convert(CGPoint(x: 14, y: 14), to: desk.root)
    test(
        desk.root.hitTest(desk.root.convert(mid, to: desk.root.superview)) === folder.toggle,
        "folder toggle remains reachable beside traffic lights")
    capture(desk.root, "Folder-document", qa)
    folder.toggle.performClick(nil)
    desk.root.layoutSubtreeIfNeeded()
    test(
        !folder.shown && reader.navigatorVisible && reader.frame.minX == 0
            && (desk.header.first.navigatorButton?.frame.minX ?? 0) > folder.frame.maxX,
        "hiding files keeps the outline and reserves separate buttons")
    capture(desk.root, "Folder-hidden", qa)
    reader.setNavigator(false)
    desk.toggleFiles()
    guard let entry = folder.root.children?.first(where: { $0.url.name == md.name }) else {
        test(false, "Markdown in folder")
        return
    }
    let writer = folder.outlineView(outline, pasteboardWriterForItem: entry)
    let drag = FileDrag(
        desk, CGPoint(x: reader.frame.maxX - 20, y: reader.frame.midY), [entry.url])
    drag.draggingSource = outline
    let highlight = desk.root.draggingEntered(drag)
    test(
        writer != nil && highlight == .copy
            && (desk.root.dropFrame?.width ?? 0) < reader.frame.width * 0.55,
        "dragging a file to a pane edge previews just the split")
    let result = desk.root.performDragOperation(drag)
    desk.root.draggingEnded(drag)
    drag.draggingPasteboard.releaseGlobally()
    test(
        result && desk.groups.count == 2 && desk.left === paper
            && desk.right?.file?.name == md.name,
        "folder-to-pane drag splits at the indicated edge")
    click(tex)
    test(
        desk.left === paper && desk.right?.file?.name == tex.name
            && desk.groups.last?.documents.count == 2,
        "clicking the folder tree targets the active group")

    guard await wait({ desk.active?.editor?.ready == true }) else { return }
    capture(desk.root, "Folder-split", qa)
    guard let preview = desk.active, let source = preview.editor else {
        return
    }
    let content = try? await source.web.evaluateJavaScript("document.querySelector('.cm-content')?.innerText")
    test((content as? String)?.contains("初始正文") == true, "the preview actually renders the selected source")
    let focused = try? await source.web.evaluateJavaScript(
        "document.activeElement?.classList.contains('cm-content')")
    test(focused as? Bool == true, "the current preview accepts typing after the switch")
    test(preview.folderPreview, "a preview in a second pane remains temporary")
    source.append(" Changed while switching")
    click(sub.appendingPathComponent("对照.tex"))

    guard await wait({ preview.dirty && desk.active?.editor?.ready == true }) else { return }
    test(
        !preview.folderPreview && desk.tabs.contains { $0 === preview }
            && source.text.contains("Changed"),
        "a pending WebKit edit keeps its tab even during rapid preview switches"
    )
    source.text = preview.savedText
    preview.touch()
    guard let clean = desk.active else {
        return
    }
    click(md)
    // An explicitly kept tab doesn't consume a preview slot.
    test(
        desk.tabs.contains { $0 === clean } && clean.folderPreview,
        "returning to a kept tab leaves a temporary neighbor intact")
    click(sub.appendingPathComponent("附录.tex"))

    guard
        await wait({
            !desk.tabs.contains { $0 === clean }
                && desk.active?.editor?.ready == true
        })
    else { return }
    test(
        desk.active?.folderPreview == true
            && desk.tabs.filter(\.folderPreview).count == 1,
        "clean, loaded WebKit previews release their slot after checking the revision"
    )
    click(tex)
    desk.window.setContentSize(CGSize(width: 720, height: 500))
    desk.root.layoutSubtreeIfNeeded()
    test(
        folder.floating
            && desk.groups.allSatisfy { $0.frame.width >= 308 },
        "narrow layouts float the browser instead of crushing a split")
    capture(desk.root, "Folder-narrow", qa)
    let fork = desk.tree?.dividers.first?.branch
    fork?.ratio = 0.01
    desk.placeViews()
    desk.root.layoutSubtreeIfNeeded()
    folder.toggleVisibility()
    checkFolderBars(desk)
    reader.toggleEditing()
    desk.root.layoutSubtreeIfNeeded()
    checkFolderBars(desk)
    reader.toggleEditing()
    folder.toggleVisibility()
    fork?.ratio = 0.5
    reader.setNavigator(true)
    desk.root.layoutSubtreeIfNeeded()
    test(
        !folder.shown && reader.navigatorVisible,
        "document sidebar dismisses a competing overlay")
    reader.setNavigator(false)
    desk.toggleFiles()
    desk.window.setFrame(oldFrame, display: false)
    desk.root.layoutSubtreeIfNeeded()
    folder.refresh()

    guard await wait({ outline.numberOfRows == 7 }) else { return }
    test(
        (outline.item(atRow: outline.selectedRow)
            as? FolderEntry)?.url.path == tex.path,
        "refresh restores disclosure and current file")
    let retained = desk.tabs
    desk.closeFolder()
    test(
        desk.tabs.elementsEqual(retained, by: { $0 === $1 })
            && desk.folder == nil
            && desk.groups.first?.frame.minX == 0,
        "closing the browser keeps every open document and split"
    )
}

@MainActor private func checkFolderBars(_ desk: Desk) {
    for bar in desk.header.bars where bar.superview != nil {
        let controls = bar.subviews.filter { !$0.isHidden }
        let valid = controls.allSatisfy { v in
            bar.bounds.contains(v.frame) && !controls.contains { $0 !== v && $0.frame.intersects(v.frame) }
        }
        if !valid { trace("Folder toolbar conflict \(bar.bounds) \(controls.map(\.frame))") }
        test(valid, "file and outline controls leave enough room for narrow pane tools")
    }
}
