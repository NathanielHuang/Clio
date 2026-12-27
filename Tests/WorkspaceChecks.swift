import AppKit
import PDFKit

@MainActor func checkWorkspace(_ desk: Desk, _ qa: URL, _ r: Reader) {
    guard let doc = desk.active, let pdf = r.current, let page = pdf.page(at: 1) else {
        test(false, "workspace fixture")
        return
    }
    do {
        let wide = CGRect(x: -3440, y: -210, width: 3440, height: 560)
        let oversized = CGRect(x: -500, y: -560, width: 1450, height: 980)
        test(
            wide.contains(WindowLayout.fitted(oversized, in: wide)),
            "fit restored windows on short external displays")
        let long = String(repeating: "main.tex (254) Missing brace in formula.\n", count: 400)
        let dialog = WindowLayout.dialog("编译出错", long, buttons: ["定位到错误", "关闭"], visible: wide)
        let details = dialog.accessoryView as? NSScrollView
        test(
            dialog.window.frame.height < wide.height && dialog.buttons.count == 2
                && details?.hasVerticalScroller == true
                && (details?.documentView as? NSTextView)?.string == long
                && (details?.documentView?.frame.height ?? 0) > (details?.frame.height ?? 0),
            "long error details scroll independently of dialog buttons on a short screen")
        let original = r.bytes
        checkPrompts(qa, in: desk.window)
        let cropped = Clipping(page: 1, rect: CGRect(x: 95, y: 305, width: 250, height: 108))
        let clip = Clipping.parse(cropped.fragment)
        test(
            clip?.rect == cropped.rect && clip?.page == 1 && Clipping.parse("#page=0&rect=1,2,-1,3") == nil,
            "selection fragments retain precise coordinates and reject invalid ranges")
        let png = cropped.png(r).flatMap { NSBitmapImageRep(data: $0) }
        test(png?.pixelsWide == 1000 && png?.pixelsHigh == 432, "4x PDF region screenshot")
        r.popOut(cropped)
        r.popOut(Clipping(page: 0, rect: page.bounds(for: .cropBox)))
        test(
            r.panels.count == 2
                && r.panels.allSatisfy {
                    $0.parent == nil && $0.isVisible && $0.level == .floating && !$0.hidesOnDeactivate
                        && !$0.canBecomeKey && $0.rim.drag != nil && $0.rim.window === $0
                }, "independent always-on-top selection windows without stealing focus")
        let normal = CGRect(x: 0, y: 0, width: 1200, height: 760)
        let area = CGRect(x: 0, y: 0, width: 2100, height: 760)
        let pinned = CGRect(x: 910, y: 370, width: 270, height: 360)
        let floatingSize = CGSize(width: 470, height: 240)
        let free = ClippingPanel.placement(
            size: floatingSize, pane: normal, board: pinned, window: normal,
            screen: area, others: [])
        let another = ClippingPanel.placement(
            size: floatingSize, pane: normal, board: pinned, window: normal,
            screen: normal, others: [CGRect(origin: .zero, size: floatingSize)])
        test(
            area.contains(free) && !free.intersects(normal) && !another.intersects(pinned)
                && !another.intersects(CGRect(origin: .zero, size: floatingSize)),
            "use desktop margins and avoid existing pins and figures")
        let freeBelow = ClippingPanel.placement(
            size: floatingSize, pane: normal, board: pinned, window: normal, screen: area, others: [free])
        test(
            !freeBelow.intersects(free) && !freeBelow.intersects(normal) && area.contains(freeBelow),
            "second figure uses remaining desktop space instead of covering the first")
        let beforeFrame = r.panels.first?.frame
        if let panel = r.panels.first, let content = panel.contentView {
            capture(content.superview ?? content, "Clipping-figure", qa)
            if let hover = NSEvent.mouseEvent(
                with: .mouseMoved, location: CGPoint(x: 55, y: content.bounds.maxY - 12),
                modifierFlags: [], timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 1,
                clickCount: 0, pressure: 0)
            {
                content.mouseMoved(with: hover)
                capture(content.superview ?? content, "Clipping-figure-tools", qa)
            }
        }
        desk.add("txt")
        let extra = desk.active
        test(
            r.panels.first?.frame == beforeFrame && r.panels.allSatisfy(\.isVisible) && r.window == nil,
            "floating selection stays in place when reading another tab")
        let jump = r.panels.first?.contentView?.subviews.compactMap { $0 as? Tool }.first {
            $0.toolTip == "返回原文"
        }
        jump?.handler?()
        test(
            desk.active === doc && r.window === desk.window && r.focusRect?.0 === page,
            "floating page link activates original tab and region")
        if let extra, extra !== doc { desk.close(extra) }
        r.closeClippings()
        test(r.panels.isEmpty, "floating windows release on close")
        if let group = desk.group(of: doc) { checkTabScrolling(desk, group, qa) }
        let before = desk.tabs.count
        desk.splitWith(doc)
        test(
            desk.right == nil
                && desk.header.comparisonMenu()?.items.contains { $0.title == doc.title } == false,
            "comparison excludes the current document")
        let copyURL = qa.appendingPathComponent("revision.pdf")
        try original.write(to: copyURL)
        guard let other = desk.openForComparison(copyURL), let second = other.reader else {
            test(false, "second document for comparison")
            return
        }
        let twin: Reader? = second
        desk.focus(doc)
        desk.root.layoutSubtreeIfNeeded()
        r.go(1)
        second.go(0)
        test(
            desk.tabs.count == before + 1 && second !== r && second.number == 0 && r.number == 1,
            "separate PDFs scroll independently by default")
        test(
            desk.header.first.swapButton == nil && desk.header.second.swapButton != nil
                && !desk.documentMenu(for: doc).items.contains(where: {
                    $0.title == other.title || $0.title.contains("交换")
                })
                && !desk.documentMenu(for: other).items.contains(where: {
                    $0.title == doc.title || $0.title.contains("交换")
                }),
            "one explicit pane swap and no implicit exchange via document lists")
        second.toggleBookmark()
        test(r.bookmarks[0] == nil && second.bookmarks[0] != nil, "bookmarks belong to their document")
        second.toggleBookmark()
        desk.toggleLinked()
        r.scrollPreview(to: 0.72)
        desk.syncView(from: r)
        test(
            abs((twin?.viewport?.progress ?? -1) - (r.viewport?.progress ?? 0)) < 0.01,
            "linked PDF positions agree")
        desk.focus(desk.right!)
        twin?.scrollPreview(to: 0.2)
        desk.syncView(from: twin!)
        test(
            abs((twin?.viewport?.progress ?? -1) - (r.viewport?.progress ?? 0)) < 0.01,
            "linked PDF right to left")
        capture(desk.header, "TwoPDF-bar", qa)
        let oldAppearance = desk.window.appearance
        desk.window.appearance = NSAppearance(named: .darkAqua)
        capture(desk.header, "TwoPDF-bar-dark", qa)
        desk.window.appearance = oldAppearance
        checkInteraction(desk, qa, r, other)
        desk.endComparison(keeping: doc)
        desk.close(other)
        test(
            !desk.linkedPDF && desk.tabs.count == before && desk.active === doc,
            "leaving comparison preserves the original tab")
        r.go(1)
        r.beginCrop()
        r.cropStart = (page, CGPoint(x: 95, y: 305))
        r.cropDragging = true
        r.dragCrop(r.pdf.convert(CGPoint(x: 345, y: 413), from: page))
        test(abs((r.cropBox?.width ?? 0) - 250) < 0.5, "crop gesture maps to paper coordinates")
        r.cancel()
        checkCropAndPages(r, qa)
        let detached = Reader()
        guard detached.load(original, page: 1) else {
            test(false, "isolated reader")
            return
        }
        detached.go(1)
        detached.history = (0..<32).map { _ in detached.revision }
        detached.future = (0..<23).map { _ in detached.revision }
        detached.boundUndo()
        test(detached.history.count + detached.future.count == 40, "undo and redo share one 40-step budget")
        test(detached.revision.storage === detached.history.last?.storage,
            "drawing-only revisions reuse the same PDF bytes")
        detached.history = []
        detached.future = []
        checkDiskUndo(original)
        if let engine = PDFObjects(original,1), let sheet = detached.current?.page(at: 1) {
            let box = sheet.bounds(for:.cropBox)
            let before = engine.items()
            let image = engine.renderOnly([0],in:box,cropBox:box,scale:1)
            let restored = engine.anotherPage(1)?.items()
            test(image != nil && before.count > 1 && restored?.map(\.rect) == before.map(\.rect),
                "isolated formula rendering leaves all page objects intact on reload")
        } else { test(false,"PDF rendering fixture") }
        if let locked = PDFDocument(data: original)?.dataRepresentation(options: [
            PDFDocumentWriteOption.userPasswordOption: "Clio test",
            PDFDocumentWriteOption.ownerPasswordOption: "Clio test owner",
        ]), let restricted = PDFDocument(data: locked), restricted.isEncrypted {
            try FileSafety.validateExport(PDFExportOptions(), for: restricted, bytes: locked)
            do {
                try FileSafety.validateExport(
                    PDFExportOptions(format: .pdf, quality: .compact), for: restricted, bytes: locked)
                test(false, "compression must not remove encryption")
            } catch { test(true, "encrypted PDF can be preserved but not silently recompressed") }
        } else {
            test(false, "create encrypted PDF fixture")
        }
        detached.toggleBookmark()
        detached.pins.add(r.snapshot(page, cropped.rect), page: 1, title: "图", rect: cropped.rect)
        detached.pageAction("earlier")
        test(
            detached.bookmarks[0] != nil && detached.pins.cards.first?.page == 0,
            "moving pages retargets pins and bookmarks")
        detached.undo()
        test(
            detached.bytes == original && detached.bookmarks[1] != nil && detached.pins.cards.first?.page == 1,
            "page undo restores pins and bookmarks")
        detached.pageAction("duplicate")
        test(detached.current?.pageCount == 4, "duplicate a page")
        detached.undo()
        detached.pageAction("blank")
        test(detached.current?.pageCount == 4, "insert blank page")
        detached.undo()
        checkEditingLayout(detached, qa)
        detached.toggleEditing()
        let edit = detached.editSession
        if let page = detached.current?.page(at: 1), let e = detached.pageEngine(1),
            let text = detached.objects.first(where: { $0.kind == 1 && e.text($0).contains("附近") }),
            let path = detached.objects.first(where: { $0.kind == 2 && $0.rect.height > 40 })
        {
            let count = detached.objects.count
            edit.chooseItems([text, path], on: page)
            edit.group(true)
            test(edit.grouped(edit.parts[0]).count == 2, "group selection spans text and vector objects")
            edit.group(false)
            test(detached.groups.isEmpty, "ungroup")
            edit.chooseItems([text], on: page)
            edit.duplicateOrLayer(nil)
            _ = detached.pageEngine(1)
            test(
                detached.objects.count == count + 1 && edit.items.first?.kind == 1,
                "duplicate native text without rasterization")
            detached.undo()
            edit.chooseItems([path], on: detached.current!.page(at: 1)!)
            edit.duplicateOrLayer(true)
            _ = detached.pageEngine(1)
            test(
                detached.objects.last?.kind == path.kind
                    && abs((detached.objects.last?.rect.midX ?? 0) - path.rect.midX) < 1,
                "raise vector to foreground")
            detached.undo()
            edit.chooseItems([text], on: detached.current!.page(at: 1)!)
            edit.rotate(90)
            _ = detached.pageEngine(1)
            test(
                detached.objects.contains {
                    $0.kind == 1 && abs($0.rect.midX - text.rect.midX) < 2
                        && abs($0.rect.height - text.rect.width) < 3
                }, "rotate native text with original font")
            detached.undo()
            let sheet = detached.current!.page(at: 1)!
            let initialAnnotations = sheet.annotations.count
            let box = CGRect(x: 40, y: 40, width: 95, height: 45)
            let note = PDFAnnotation(bounds: box, forType: .square, withProperties: nil)
            note.color = .systemBlue
            edit.commitNewAnnotation(note, on: sheet)
            edit.styleObjects(width: 3)
            edit.styleObjects(fill: .systemOrange, changeFill: true)
            test(
                edit.parts.first?.note?.border?.lineWidth == 3 && edit.parts.first?.note?.interiorColor != nil,
                "shape stroke and fill survive serialization")
            edit.duplicateOrLayer(nil)
            test(
                detached.current?.page(at: 1)?.annotations.count == initialAnnotations + 2,
                "duplicate PDF annotation")
            for _ in 0..<4 { detached.undo() }
            test(detached.bytes == original, "object operations undo to exact original bytes")
        } else {
            test(false, "native object fixture")
        }
        try checkExportSnapshot(desk, qa, original)
        let target = qa.appendingPathComponent("export-" + UUID().uuidString, isDirectory: true)
        let batch = PDFExportOptions(format: .png, quality: .compact, allPages: true)
        var calls = 0
        try PDFExporter.write(bytes: original, document: pdf, currentPage: 1, to: target, options: batch) {
            calls = $0
        }
        let folder = target
        defer { try? fm.removeItem(at: folder) }
        test(
            calls == 3 && fm.fileExists(atPath: folder.appendingPathComponent("03.png").path),
            "batch publishes completed images with progress")
        let sentinel = folder.appendingPathComponent("01.png")
        try Data("existing".utf8).write(to: sentinel)
        do {
            try PDFExporter.write(bytes: original, document: pdf, currentPage: 1, to: target, options: batch)
            test(false, "export collision")
        } catch {
            test(
                (try? String(contentsOf: sentinel, encoding: .utf8)) == "existing",
                "batch collision preserves existing files")
        }
        let file = qa.appendingPathComponent("safe.pdf")
        try original.write(to: file, options: .atomic)
        let external = try Document(desk, file)
        let transient = external.reader!
        desk.root.addSubview(transient)
        transient.go(1)
        transient.popOut(cropped)
        transient.pageAction("earlier")
        test(
            transient.panels.first?.clip.page == 0 && transient.panels.first?.title.contains("第1页") == true,
            "independent clipping follows moved source page")
        transient.undo()
        test(transient.panels.first?.clip.page == 1, "undo restores independent clipping page")
        transient.closeClippings()
        transient.removeFromSuperview()
        transient.pageAction("rotate")
        transient.toggleEditing()
        external.draftURL = qa.appendingPathComponent("test-recovery.draft")
        if let page = transient.visiblePage {
            let index = transient.index(page)
            let count = page.annotations.count
            let mark = PDFAnnotation(
                bounds: CGRect(x: 45, y: 64, width: 128, height: 32), forType: .square, withProperties: nil)
            mark.color = .systemOrange
            transient.editSession.commitNewAnnotation(mark, on: page)
            external.checkpoint()
            Draft.queue.sync {}
            let snapshot = try PropertyListDecoder().decode(
                Draft.self, from: Data(contentsOf: external.draftURL))
            let recovered = PDFDocument(data: snapshot.content)
            let complete = try transient.completePDF()
            test(
                recovered?.page(at: index)?.annotations.count == count + 1 && complete == snapshot.content,
                "a background recovery draft contains the unsaved shape and matches the next save")
            transient.undo()
        }
        transient.editSession.addText(transient.visiblePage!, CGPoint(x: 120, y: 180))
        transient.editSession.draft?.view.string = "未确认的文字Ω"
        external.checkpoint()
        Draft.queue.sync {}
        let recovered = try PropertyListDecoder().decode(Draft.self, from: Data(contentsOf: external.draftURL))
        let restored = try Document(
            desk, nil, kind: recovered.kind, title: recovered.title, recovery: recovered)
        test(
            restored.file == nil && restored.dirty && restored.reader?.bytes == external.reader?.bytes
                && (try? Data(contentsOf: file)) == original,
            "recovery opens an unsaved copy without touching the original PDF")
        if let restoredReader = restored.reader {
            recovered.inline?.resume(restoredReader)
            test(
                restoredReader.editSession.draft?.view.string == "未确认的文字Ω",
                "recovery resumes text before pressing Return")
            restoredReader.editSession.stopTyping()
        }
        restored.clearDraft()
        external.clearDraft()
        do {
            try FileSafety.check(file, opened: [external])
            test(false, "open target guarded")
        } catch { test(true, "reject export over an open PDF") }
        let staging = qa.appendingPathComponent("staged.txt")
        let result = qa.appendingPathComponent("target.txt")
        defer {
            try? fm.removeItem(at: staging)
            try? fm.removeItem(at: result)
        }
        try Data("target".utf8).write(to: result, options: .atomic)
        let stamp = FileVersion(result)
        try Data("stage".utf8).write(to: staging, options: .atomic)
        try Data("external".utf8).write(to: result, options: .atomic)
        do {
            try FileSafety.publish(staging, to: result, version: stamp, opened: [])
            test(false, "publication check")
        } catch {
            test(
                (try? String(contentsOf: result, encoding: .utf8)) == "external",
                "changed export destination survives")
        }
        try FileSafety.publish(staging, to: result, version: FileVersion(result), opened: [])
        test(
            (try? String(contentsOf: result, encoding: .utf8)) == "stage",
            "verified staged file replaces original")
        try Data("another copy".utf8).write(to: file, options: .atomic)
        test(external.changedOnDisk, "file version detects external replacement")
        let source = "谱🌀abc"
        test(
            SourceFile.patch(source, edits: [[1, 3, "λ"], [4, 5, "中"]], expected: 6, size: 5) == "谱λa中c",
            "UTF-16 large document change patches")
        test(
            SourceFile.patch(source, edits: [[2, 99, ""]], expected: 6, size: 4) == nil,
            "invalid incremental change requires resynchronization")
        let keys = LocalReferences.entries("Fig. 3, Table 2, Eq. (5), [12] 和图4").map(\.key)
        test(
            keys == ["fig3", "table2", "eq5", "bib12", "fig4"], "local reference labels in Chinese and English")
        checkRealDocuments()
        r.fit("reading")
        r.go(1)
    } catch {
        test(false, "workspace regression: " + error.localizedDescription)
    }
}

@MainActor private func checkDiskUndo(_ original: Data) {
    let reader = Reader()
    guard reader.load(original,page:0) else { return test(false,"disk undo fixture") }
    var versions = [original]
    for i in 1...4 {
        var bytes = original
        bytes.append(Data("\n% Revision \(i)\n".utf8))
        guard reader.commit(bytes) else { return test(false,"disk undo commit") }
        versions.append(bytes)
    }
    // Use the same allocator as a large document with scaled-down budgets.
    reader.boundUndo(memoryLimit: 1, diskLimit: original.count * 6)
    UndoStorage.finishPendingWrites()
    test(reader.history.count == 4 && reader.history.allSatisfy { $0.storage.footprint.onDisk },
        "old PDF bases spill to disk instead of collapsing to one undo step")
    for expected in versions.dropLast().reversed() {
        reader.undo()
        test(reader.bytes == expected,"mapped undo restores the exact PDF")
    }
    for expected in versions.dropFirst() {
        reader.undo(true)
        test(reader.bytes == expected,"mapped redo restores the exact PDF")
    }
    reader.boundUndo(memoryLimit: 1,diskLimit: 0)
    test(reader.history.count == 1 && reader.history.last?.data == versions[3],
        "without disk space keep the most recent undo step")
}

@MainActor private func checkEditingLayout(_ r: Reader, _ qa: URL) {
    let size = r.frame.size
    r.toggleEditing()
    let tools = r.editSession
    func verify(_ width: Int, _ mode: String) {
        r.layoutSubtreeIfNeeded()
        let buttons = r.toolbar.arrangedSubviews.compactMap { $0 as? Tool }
        let visible = buttons.allSatisfy { b in
            !b.isHidden && b.frame.width >= 20 && r.toolbar.bounds.contains(b.frame)
                && (b.image != nil || !b.title.isEmpty)
                && !buttons.contains { $0 !== b && $0.frame.intersects(b.frame) }
        }
        let aligned = buttons.allSatisfy { abs($0.frame.midY - r.toolbar.bounds.midY) <= 0.5 }
        if !visible || !aligned {
            trace(
                "Tools \(width) "
                    + buttons.map { "\($0.toolTip ?? "-"):\($0.frame) icon:\($0.image != nil)" }.joined(
                        separator: ","))
        }
        let hintFits = r.objectTitle.frame.width + 1 >= r.objectTitle.intrinsicContentSize.width
        let shortcutFits =
            width < 470
            ? r.editKey.superview == nil
            : r.editKey.superview === r.editFooter
                && r.editKey.frame.width >= r.editKey.intrinsicContentSize.width
        if !hintFits || !shortcutFits {
            trace(
                "Footer \(width) \(mode) hint \(r.objectTitle.frame.width)/\(r.objectTitle.intrinsicContentSize.width) key \(r.editKey.frame.width)/\(r.editKey.intrinsicContentSize.width)"
            )
        }
        test(
            visible && aligned && hintFits && shortcutFits && r.editFooter.frame.maxY <= r.stage.frame.minY
                && r.editFooter.frame.height >= 22,
            "separate hints and usable \(mode) tools at \(width)pt")
        if width == 308 || width == 1040 {
            capture(r.toolbar, "Edit-bar-\(width)-\(mode)", qa)
            capture(r.editFooter, "Edit-hints-\(width)-\(mode)", qa)
        }
    }
    for width in [308, 370, 595, 720, 828, 1040] {
        r.setFrameSize(NSSize(width: width, height: 440))
        tools.selectTool("square")
        verify(width, "square")
        if width == 1040 {
            let order = r.toolbar.arrangedSubviews.compactMap { ($0 as? Tool)?.identifier?.rawValue }
            test(
                order == [
                    "select", "text", "image", "line", "arrow", "square", "circle", "polygon", "ink", "erase",
                ],
                "drawing tools follow a stable grouped order")
        }
        if let page = r.current?.page(at: 1) {
            tools.selectTool("text")
            tools.addText(page, CGPoint(x: 85, y: 120))
            verify(width, "text")
            tools.stopTyping()
        }
    }
    r.toggleEditing()
    r.setFrameSize(size)
}

@MainActor private func checkRealDocuments() {
    let base = URL(fileURLWithPath: "/usr/local/texlive/2025/texmf-dist/doc/latex/", isDirectory: true)
    let defaults = [
        "amsmath/amsldoc.pdf", "geometry/geometry.pdf", "hyperref/hyperref-doc.pdf", "hyperref/hyperref.pdf",
    ]
    .map { base.appendingPathComponent($0) }.filter { fm.fileExists(atPath: $0.path) }
    let others = (ProcessInfo.processInfo.environment["CLIO_QA_PDFS"] ?? "").split(separator: "\n")
        .map { URL(fileURLWithPath: String($0)) }
    for file in defaults + others {
        autoreleasepool {
            let start = ProcessInfo.processInfo.systemUptime
            guard let original = FileVersion(file),
                let data = try? Data(contentsOf: file, options: .mappedIfSafe),
                let pdf = PDFDocument(data: data), pdf.pageCount > 0, !pdf.isLocked,
                let engine = PDFObjects(data, 0)
            else {
                test(false, "read real PDF " + file.name)
                return
            }
            let opened = ProcessInfo.processInfo.systemUptime
            let pages = Set([0, pdf.pageCount / 2, pdf.pageCount - 1]).sorted()
            var rendered = 0
            var objects = 0
            for page in pages {
                autoreleasepool {
                    guard let item = pdf.page(at: page), let sheet = engine.anotherPage(page) else { return }
                    let preview = item.thumbnail(of: NSSize(width: 512, height: 666), for: .cropBox)
                    if preview.isValid && preview.tiffRepresentation != nil { rendered += 1 }
                    objects += sheet.items().count
                }
            }
            let end = ProcessInfo.processInfo.systemUptime
            trace(
                "PDF \(file.name) \(pdf.pageCount) pages, \(objects) objects sampled, open \(String(format:"%.1f",(opened-start)*1000))ms, thumbnails and objects \(String(format:"%.1f",(end-opened)*1000))ms"
            )
            if file.path == base.appendingPathComponent("amsmath/amsldoc.pdf").path {
                let reader = Reader()
                guard reader.load(data, page: 4), let sheet = reader.current?.page(at: 4),
                    let layer = reader.pageEngine(4),
                    let line = reader.objects.first(where: {
                        $0.kind == 1 && layer.text($0).contains("for improving")
                    }),
                    let initial = layer.glyphLayout(line)
                else {
                    test(false, "locate a justified Latin line in the TeX manual")
                    return
                }
                reader.toggleEditing()
                let value = layer.text(line).trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "for improving", with: "far improving")
                reader.replaceText(line, on: sheet, with: value)
                let updated = reader.pageEngine(4)!
                let item = reader.objects.first { $0.kind == 1 && updated.text($0).contains("far improving") }
                let positions = item.flatMap { updated.glyphLayout($0) }?.origins ?? []
                let stable =
                    positions.count == initial.origins.count
                    && zip(positions, initial.origins).allSatisfy { abs($0 - $1) < 0.15 }
                if !stable {
                    let row = reader.objects.filter { $0.kind == 1 && abs($0.rect.midY - line.rect.midY) < 3 }
                    trace(
                        "Latin result "
                            + row.map { "\(updated.format($0)?.baseName ?? "?") \(updated.text($0))" }.joined(
                                separator: " | "))
                    trace(
                        "Latin positions: \(initial.origins.count) -> \(positions.count), \(reader.objectTitle.stringValue)"
                    )
                }
                test(
                    stable && item.flatMap { updated.format($0)?.baseName } == layer.format(line)?.baseName,
                    "in-memory edit of real TeX manual preserves Latin word spacing, kerning and font")
                if reader.editSession.draft != nil { reader.cancel() }
                if !reader.history.isEmpty { reader.undo() }
                test(reader.bytes == data, "editing real manual restores exact source bytes on undo")
            }
            if file.path == base.appendingPathComponent("hyperref/hyperref.pdf").path {
                let r = Reader()
                r.frame = CGRect(x: 0, y: 0, width: 1000, height: 720)
                let middle = pdf.pageCount / 2
                guard r.load(data, page: middle), let doc = r.current, let page = doc.page(at: middle) else {
                    test(false, "open large manual for in-place shape editing")
                    return
                }
                r.toggleEditing()
                r.layoutSubtreeIfNeeded()
                let oldView = r.pdf.documentView
                let position = r.clip?.bounds.origin
                let count = page.annotations.count
                let start = ProcessInfo.processInfo.systemUptime
                for x in [90, 150] {
                    let mark = PDFAnnotation(
                        bounds: CGRect(x: x, y: 260, width: 54, height: 28), forType: .square,
                        withProperties: nil)
                    r.editSession.commitNewAnnotation(mark, on: page)
                }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                trace("Two marks on \(doc.pageCount) pages in \(Int(elapsed * 1000))ms")
                test(
                    r.drawing.marks.count == 2 && r.bytes == data,
                    "drawing two marks does not serialize the manual")
                let copy = (try? r.completePDF()).flatMap { PDFDocument(data: $0) }
                test(
                    r.current === doc && r.pdf.documentView === oldView && r.clip?.bounds.origin == position
                        && doc.page(at: middle) === page
                        && copy?.page(at: middle)?.annotations.count == count + 2,
                    "a large document keeps its page tiles while saving two new shapes")
                r.undo()
                test(
                    r.current?.page(at: middle)?.annotations.count == count + 1,
                    "undo after save retains the first mark")
                r.undo()
                test(
                    r.bytes == data && r.drawing.marks.isEmpty,
                    "large manual round trip restores the original bytes")
            }
            test(
                pages.count == rendered && objects > 0 && original == FileVersion(file),
                "real PDF first, middle and last pages read without changing " + file.name)
        }
    }
}

@MainActor func checkClippingNote(
    _ desk: Desk, _ doc: Document, _ reader: Reader, _ qa: URL, then done: @escaping () -> Void
) {
    guard let note = doc.linkedNote, let editor = note.editor, editor.ready else {
        test(false, "note editor ready")
        done()
        return
    }
    let folder = qa.appendingPathComponent("note-" + UUID().uuidString, isDirectory: true)
    let noteURL = folder.appendingPathComponent("笔记.md")
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try editor.text.write(to: noteURL, atomically: true, encoding: .utf8)
    } catch {
        test(false, "note fixture")
        done()
        return
    }
    note.file = noteURL
    editor.file = noteURL
    note.recordVersion(noteURL)
    let selection = Clipping(page: 1, rect: CGRect(x: 95, y: 305, width: 250, height: 108))
    selection.excerpt(reader)
    later(0.4) {
        let pictures = folder.appendingPathComponent("Clio-Images", isDirectory: true)
        let files = (try? fm.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil)) ?? []
        test(
            files.count == 1 && files.first?.ext == "png" && editor.text.contains("Clio-Images/")
                && editor.text.contains(selection.fragment) && note.save(),
            "screenshot saved alongside Markdown with crop coordinates")
        reader.go(0)
        editor.setMode(2)
        editor.preparePrint { missing in
            test(missing == 0, "Markdown renders saved high-resolution clipping")
            editor.web.evaluateJavaScript("document.querySelector('article a[href*=\"rect=\"]')?.click()")
            later(0.24) {
                let match =
                    reader.focusRect?.1 == selection.rect && reader.focusRect?.0 === reader.current?.page(at: 1)
                test(match && desk.active === doc, "click clipping link to return to the exact rectangle")
                guard match, reader.number == 1 else {
                    try? fm.removeItem(at: folder)
                    done()
                    return
                }
                reader.locateExcerpt()
                later(0.20) {
                    editor.web.evaluateJavaScript("String(window.getSelection())") { data, _ in
                        test(
                            desk.active === note && (data as? String)?.contains("&rect=") == true,
                            "PDF locates matching clipping in the linked note")
                        checkWave5Regressions(desk, folder)
                        try? fm.removeItem(at: folder)
                        done()
                    }
                }
            }
        }
    }
}

@MainActor private func checkWave5Regressions(_ desk: Desk, _ dir: URL) {
    // TeXIndex BOM/CRLF + comma-only author + combining UTF-16 .bib
    let bibURL = dir.appendingPathComponent("wave5.bib")
    let rawBib = "\u{feff}@article{k1,\r\n  author = {,},\r\n  title = {Cafe\u{0301} Study},\r\n  year = {2026}\r\n}\r\n"
    try? rawBib.write(to: bibURL, atomically: true, encoding: .utf8)
    let scanned = TeXCompletions().scan(rootFolder: dir, buffers: [:])
    let cites = (scanned["cites"] as? [[String: Any]]) ?? []
    test(cites.contains { ($0["key"] as? String) == "k1" }, "BOM/CRLF .bib with comma-only author parses cleanly")

    // PDFExportAccessory preserves non-export extensions like paper.v1
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "paper.v1"
    let acc = PDFExportAccessory(panel: panel, pageCount: 2, currentPage: 0)
    acc.selectFormat(.png)
    test(panel.nameFieldStringValue == "paper.v1.png", "export format change preserves dots in stem")
    acc.selectFormat(.pdf)
    test(panel.nameFieldStringValue == "paper.v1.pdf", "export format change replaces known export extension")

    // PageOperations reorder preserves PDFOutline destinations
    let demo = desk.examples.appendingPathComponent("圆柱绕流.pdf")
    let r = Reader()
    if let data = try? Data(contentsOf: demo), r.load(data) {
        let work = PDFDocument(data: r.bytes)!
        let root = PDFOutline()
        let ch = PDFOutline()
        ch.label = "Page3"
        ch.destination = PDFDestination(page: work.page(at: 2)!, at: CGPoint(x: 10, y: 700))
        root.insertChild(ch, at: 0)
        work.outlineRoot = root
        let seeded = work.dataRepresentation()!
        test(r.load(seeded), "seed PDF with outline for reorder check")
        let beforePage = r.current?.outlineRoot?.child(at: 0)?.destination?.page
        let beforeIdx = beforePage.flatMap { r.current?.index(for: $0) }
        r.pageAction("move", pages: IndexSet(integer: 2), destination: 0)
        let afterPage = r.current?.outlineRoot?.child(at: 0)?.destination?.page
        let afterIdx = afterPage.flatMap { r.current?.index(for: $0) }
        test(beforeIdx == 2 && afterIdx == 0, "reordering pages preserves outline destination")
    } else {
        test(false, "load demo PDF for outline reorder check")
    }
    _ = desk
}

@MainActor private func checkExportSnapshot(_ desk: Desk, _ qa: URL, _ original: Data) throws {
    let dir = qa.appendingPathComponent("Publication-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: dir) }
    let target = dir.appendingPathComponent("copy.pdf")
    let source = PDFDocument(data: original)!
    var snapshot = DrawingSnapshot(base: original)
    let rect = CGRect(x: 55, y: 75, width: 88, height: 31)
    let annotation = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
    snapshot.append(PDFDrawing(annotation, page: 2)!)
    let chosen = snapshot
    snapshot.append(PDFDrawing(annotation, page: 0)!)
    let selection = try chosen.exportBytes(pages: IndexSet([0, 2]))
    let result = PDFDocument(data: selection)
    test(result?.pageCount == 2 && result?.page(at: 0)?.string == source.page(at: 0)?.string
        && result?.page(at: 1)?.string == source.page(at: 2)?.string,
        "noncontiguous export preserves selected pages and order")
    test(result?.page(at: 1)?.annotations.contains(where: { $0.type == "Square" && $0.bounds == rect }) == true
        && result?.page(at: 0)?.annotations.count == source.page(at: 0)?.annotations.count,
        "export includes pending shapes but not later edits")
    test((try? chosen.exportBytes(pages: IndexSet(integer: 3))) == nil, "invalid export page stops publication")
    let output = try ExportDestination(target, in: desk)
    try selection.write(to: output.stage)
    try Data("external".utf8).write(to: target)
    do {
        try output.publish(in: desk)
        test(false, "destination appeared during export")
    } catch {
        test((try? String(contentsOf: target, encoding: .utf8)) == "external",
             "a file created during export survives intact")
    }
    let directory = dir.appendingPathComponent("pages", isDirectory: true)
    let batch = try ExportDestination(directory, in: desk, directory: true)
    try fm.createDirectory(at: batch.stage, withIntermediateDirectories: false)
    try fm.createDirectory(at: directory, withIntermediateDirectories: false)
    let retained = directory.appendingPathComponent("existing")
    try original.write(to: retained)
    do {
        try batch.publish(in: desk)
        test(false, "batch must not replace a new directory")
    } catch {
        test((try? Data(contentsOf: retained)) == original, "batch export preserves a new folder and its contents")
    }
    test((try? ExportDestination(directory, in: desk)) == nil, "single file export never replaces a folder")
    let published = try ExportDestination(target, in: desk)
    try selection.write(to: published.stage)
    try published.publish(in: desk)
    test((try? Data(contentsOf: target)) == selection, "unchanged destination receives the exact PDF bytes")
}
