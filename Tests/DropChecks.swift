import AppKit
import WebKit

/// Use AppKit's real pasteboard type expansion (file-url, URL and filenames),
/// without touching Finder or the user's general pasteboard.
final class FileDrag: NSObject, NSDraggingInfo {
    var draggingDestinationWindow: NSWindow?
    var draggingSourceOperationMask: NSDragOperation = [.copy, .generic]
    var draggingLocation: NSPoint
    var draggedImageLocation = NSPoint.zero
    var draggedImage: NSImage? { nil }
    let draggingPasteboard = NSPasteboard.withUniqueName()
    var draggingSource: Any?
    var draggingSequenceNumber = 1
    var draggingFormation = NSDraggingFormation.none
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 0
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    init(_ desk: Desk, _ point: NSPoint, _ files: [URL]) {
        draggingDestinationWindow = desk.window
        draggingLocation = desk.root.convert(point, to: nil)
        super.init()
        if files.isEmpty {
            draggingPasteboard.setString("selected text", forType: .string)
        } else {
            let items = files.map { url in
                let item = NSPasteboardItem()
                item.setString(url.absoluteURL.absoluteString, forType: .fileURL)
                return item
            }
            if !draggingPasteboard.writeObjects(items) {
                test(false, "write file URLs to a private pasteboard")
            }
        }
    }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func resetSpringLoading() {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
}

@MainActor func checkFileDrops(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    Task { @MainActor in
        await verifyFileDrops(desk, qa)
        done()
    }
}

@MainActor private func verifyFileDrops(_ desk: Desk, _ qa: URL) async {
    let defaults = UserDefaults.standard
    let keys = ["clioRecent", "clioRecentDates", "clioSeededExamples"]
    let previous = keys.map { defaults.object(forKey: $0) }
    defer {
        desk.closeFolder()
        for d in desk.tabs { desk.close(d) }
        for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        desk.layout()
    }
    let pdf = desk.examples.appendingPathComponent("圆柱绕流.pdf")
    let md = desk.examples.appendingPathComponent("阅读笔记.md")
    let txt = qa.appendingPathComponent("拖入 测试.txt")
    let tex = qa.appendingPathComponent("dropped.tex")
    guard let icon = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
        let img = Bundle.main.url(forResource: icon, withExtension: nil),
        NSImage(contentsOf: img)?.isValid == true
    else {
        test(false, "application icon referenced by Info.plist is present and readable")
        return
    }
    test(true, "application icon referenced by Info.plist is present and readable")
    try! "Hello".write(to: txt, atomically: true, encoding: .utf8)
    try! "Test".write(to: tex, atomically: true, encoding: .utf8)

    func center(_ view: NSView) -> CGPoint {
        desk.root.layoutSubtreeIfNeeded()
        return view.convert(CGPoint(x: view.bounds.midX, y: view.bounds.midY), to: desk.root)
    }
    func destination(_ drag: FileDrag) -> NSView? {
        let p = desk.root.convert(drag.draggingLocation, from: nil)
        var hit = desk.root.hitTest(desk.root.convert(p, to: desk.root.superview))
        while let view = hit {
            if drag.draggingPasteboard.availableType(from: view.registeredDraggedTypes) != nil { return view }
            hit = view.superview
        }
        return nil
    }
    func drop(_ files: [URL], _ point: CGPoint, overWeb: Bool = false) -> Bool {
        desk.root.layoutSubtreeIfNeeded()
        let drag = FileDrag(desk, point, files)
        defer { drag.draggingPasteboard.releaseGlobally() }
        guard let v = destination(drag), (overWeb && v is DocumentWebView) || v === desk.root else {
            trace(
                "Unexpected destination \(String(describing: destination(drag))) at \(point), hit \(String(describing: desk.root.hitTest(point))), registered \(desk.root.registeredDraggedTypes), types \(String(describing: drag.draggingPasteboard.types))"
            )
            return false
        }
        guard v.draggingEntered(drag) == .copy, desk.root.dropFrame?.contains(point) == true,
            v.prepareForDragOperation(drag)
        else {
            v.draggingExited(drag)
            return false
        }
        let ok = v.performDragOperation(drag)
        v.concludeDragOperation(drag)
        v.draggingEnded(drag)
        return ok && desk.root.dropFrame == nil
    }
    let plain = FileDrag(desk, .zero, [])
    test(
        desk.root.draggingEntered(plain).isEmpty && desk.root.dropFrame == nil,
        "text drags stay with the editor")
    plain.draggingPasteboard.releaseGlobally()
    test(drop([pdf], center(desk.root)) && desk.active?.kind == "pdf", "drop on home opens PDF")
    guard let paper = desk.active, let reader = paper.reader else { return }
    test(
        drop([md], center(reader.pdf)) && desk.active?.kind == "md" && reader.current?.pageCount == 3,
        "drop over PDF page opens a separate tab")
    guard let note = desk.active, let editor = note.editor else { return }
    test(
        drop([pdf], center(editor.web), overWeb: true) && desk.active === paper && desk.tabs.count == 2
            && !note.dirty,
        "WebKit forwards files and selects an existing tab without inserting paths")
    // Verify dropping a local PNG directly onto Writing-mode body inserts Markdown image,
    // while PDFs/mixed files still open as tabs.
    let imgFolder = qa.appendingPathComponent("img-drop-" + UUID().uuidString, isDirectory: true)
    try? fm.createDirectory(at: imgFolder, withIntermediateDirectories: true)
    let dropNoteURL = imgFolder.appendingPathComponent("dropnote.md")
    try? "# Note\n\n".write(to: dropNoteURL, atomically: true, encoding: .utf8)
    let dropPNG = imgFolder.appendingPathComponent("sample.png")
    if let bitmap = NSApp.applicationIconImage.tiffRepresentation.flatMap({ NSBitmapImageRep(data: $0) }),
        let bytes = bitmap.representation(using: .png, properties: [:])
    {
        try? bytes.write(to: dropPNG)
        if let dropNote = desk.open(dropNoteURL), let dnEditor = dropNote.editor {
            let readyDeadline = Date().addingTimeInterval(3)
            while !dnEditor.ready && Date() < readyDeadline {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            dnEditor.transition(to: .writing(returnTo: .source))
            desk.root.layoutSubtreeIfNeeded()
            let webPt = center(dnEditor.web)
            let imgDrag = FileDrag(desk, webPt, [dropPNG])
            defer { imgDrag.draggingPasteboard.releaseGlobally() }
            let webView = dnEditor.web
            let op = webView.draggingEntered(imgDrag)
            let performed = op == .copy && webView.performDragOperation(imgDrag)
            webView.concludeDragOperation(imgDrag)
            webView.draggingEnded(imgDrag)
            let waitEnd = Date().addingTimeInterval(2)
            while !dnEditor.text.contains("sample.png") && Date() < waitEnd {
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
            if !(performed && dnEditor.text.contains("![sample](sample.png)")) {
                trace("DROP_DIAG ready=\(dnEditor.ready) isWriting=\(dnEditor.isWriting) op=\(op.rawValue) performed=\(performed) text=\(dnEditor.text)")
            }
            test(
                performed && dnEditor.text.contains("![sample](sample.png)"),
                "dropping image onto Writing body inserts relative image link")
            dnEditor.text = dropNote.savedText
            desk.close(dropNote)
        }
    }
    try? fm.removeItem(at: imgFolder)
    desk.activate(paper)
    reader.toggleOrganizer()
    guard let overview = reader.organizer else {
        test(false, "organizer opens for drag")
        return
    }
    test(
        drop([qa, txt, tex], center(overview)) && desk.active?.file == tex.normalized && desk.tabs.count == 4
            && reader.organizer === overview && reader.current?.pageCount == 3,
        "drop on page organizer opens all files and preserves pages")
    test(
        desk.folder?.root.url.path == qa.normalized.path && desk.folder?.shown == true,
        "dropping a folder alongside files opens a single window-level browser")
    desk.closeFolder()
    guard let originalTab = desk.active, let source = originalTab.editor else { return }
    // WebKit pauses animation frames in fully covered windows. Try the screen
    // edge without raising the test window or taking focus from another app.
    let origin = desk.window.frame.origin
    if !desk.window.occlusionState.contains(.visible), let screen = desk.window.screen {
        desk.window.setFrameOrigin(screen.visibleFrame.origin)
    }
    for kind in ["tex", "md", "txt"] {
        do { try await checkSourceMove(desk, qa, kind: kind) }
        catch { test(false, "\(kind) source drag \(error)") }
    }
    if desk.window.frame.origin != origin { desk.window.setFrameOrigin(origin) }
    desk.activate(originalTab)
    test(
        drop([img], center(source.web), overWeb: true) && desk.active?.kind == "image",
        "TeX source accepts a dragged image as a document")
    if let image = desk.active?.body as? ImageStage {
        test(drop([md], center(image)) && desk.active === note, "drop over an image changes tabs")
    }
    desk.activate(paper)
    reader.closeOrganizer()
    reader.toggleEditing()
    if let sheet = reader.current?.page(at: reader.number) {
        let area = sheet.bounds(for: .cropBox)
        reader.editSession.addText(sheet, CGPoint(x: area.midX, y: area.midY))
        if let draft = reader.editSession.draft {
            test(
                drop([md], center(draft.scroll)) && desk.active === note && !paper.dirty,
                "dropping a file on an inline text editor opens a tab and leaves the page clean")
        } else {
            test(false, "create a draft for file drop")
        }
        if reader.editSession.draft != nil { reader.cancel() }
        desk.activate(paper)
    }
    reader.toggleEditing()
    reader.setNavigator(true, mode: .pages)
    if let rail = reader.nav {
        test(drop([md], center(rail)) && desk.active === note, "PDF thumbnails accept file drops")
    }
    reader.setNavigator(false)
    desk.activate(note)
    desk.splitWith(paper)
    desk.root.layoutSubtreeIfNeeded()
    let first = desk.groups[0]
    let second = desk.groups[1]
    desk.focus(note)
    let fresh = qa.appendingPathComponent("right.txt")
    try! "Right".write(to: fresh, atomically: true, encoding: .utf8)
    let drag = FileDrag(desk, center(reader.pdf), [fresh])
    let entered = desk.root.draggingEntered(drag)
    let initial = desk.root.dropFrame
    drag.draggingLocation = desk.header.first.convert(.zero, to: nil)
    let updated = desk.root.draggingUpdated(drag)
    let moved = desk.root.dropFrame
    desk.root.draggingExited(drag)
    drag.draggingPasteboard.releaseGlobally()
    test(
        entered == .copy && updated == .copy && initial == second.frame && moved == first.frame
            && desk.root.dropFrame == nil && desk.active === note,
        "crossing panes moves only the drop highlight, cancelling leaves focus and documents alone")
    test(
        drop([md, fresh], center(desk.header.second)) && second.selected.file == fresh.normalized
            && first.selected === note && desk.active === second.selected,
        "drop over another pane title opens new files in that pane even after a duplicate")
    desk.activate(paper)
    let bottom = qa.appendingPathComponent("bottom.txt")
    try! "Bottom".write(to: bottom, atomically: true, encoding: .utf8)
    desk.addForComparison("txt", side: .down)
    if let group = desk.groups.last, desk.groups.count == 3 {
        desk.focus(note)
        test(
            drop([bottom], center(group.selected.body), overWeb: true)
                && group.selected.file == bottom.normalized && first.selected === note,
            "drop on nested editor opens a tab in its row")
    } else {
        test(false, "nested file drop fixture")
    }
}

@MainActor func checkSourcePalette(_ editor: Editor) {
    editor.web.evaluateJavaScript(
        """
        (() => {
          const main=document.querySelector('main'), before=main.dataset.mode
          const modes=['0','1'].map(mode=>{
            main.dataset.mode=mode
            return ['#editor','.cm-editor','.cm-gutters'].map(selector=> {
                const node=document.querySelector(selector)
                return node ? getComputedStyle(node).backgroundColor : null
            }).filter(Boolean)
          })
          main.dataset.mode=before
          const dark=matchMedia('(prefers-color-scheme: dark)').matches
          const source=dark ? 'rgb(33, 35, 34)' : 'rgb(251, 252, 251)'
          return modes.every(colors=>colors.length>=2 && colors.every(c=>c===source))
        })()
        """
    ) { result, _ in
        test(
            result as? Bool == true,
            "\(editor.kind) keeps the same pale source background in single and split views")
    }
}
