import AppKit
import PDFKit

@MainActor func checkRefresh(_ desk: Desk, _ qa: URL, done: @escaping () -> Void) {
    do {
        let file = qa.appendingPathComponent("export-\(UUID().uuidString).pdf")
        let original = try Data(contentsOf: desk.examples.appendingPathComponent("圆柱绕流.pdf"))
        let output = try ExportDestination(file, in: desk)
        let pending = FileSafety.pendingExports
        output.start(in: desk) { stage in
            let subset = try DrawingSnapshot(base: original).exportBytes(pages: IndexSet([0, 2]))
            try subset.write(to: stage, options: .withoutOverwriting)
        } completion: { ok in
            test(
                ok && PDFDocument(url: file)?.pageCount == 2 && !fm.fileExists(atPath: output.stage.path)
                    && FileSafety.pendingExports == pending,
                "background export publishes a complete PDF and releases its reservation")
            try? fm.removeItem(at: file)
            checkDiskChanges(desk, qa, done: done)
        }
        test(
            FileSafety.pendingExports == pending + 1 && (try? ExportDestination(file, in: desk)) == nil,
            "background export reserves the name before the worker starts")
    } catch {
        test(false, "background export: \(error)")
        checkDiskChanges(desk, qa, done: done)
    }
}

@MainActor private func checkDiskChanges(_ desk: Desk, _ qa: URL, done: @escaping () -> Void) {
    let folder = qa.appendingPathComponent("disk-refresh", isDirectory: true)
    let file = folder.appendingPathComponent("draft.md")
    do {
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let unicode = folder.appendingPathComponent("accent.txt")
        let original = "caf\u{e9}"
        let edited = "cafe\u{301}"
        try original.write(to: unicode, atomically: true, encoding: .utf8)
        let accent = try Document(desk, unicode)
        accent.editor?.receive(["type": "change", "text": edited, "revision": 1])
        test(
            accent.dirty && accent.editor?.text.utf8.elementsEqual(edited.utf8) == true,
            "canonically equivalent edits with different UTF-8 remain unsaved changes")
        try accent.publishCurrent(to: unicode, expected: FileVersion(unicode))
        test(
            (try? Data(contentsOf: unicode)) == Data(edited.utf8),
            "saving keeps the exact Unicode sequence typed in the editor")
        accent.clearDraft()
        test(
            SourceFile.patch("x🌕y", edits: [[2, 3, ""]], expected: 4, size: 3) == nil,
            "a patch splitting a surrogate pair requests a complete buffer")
        let start = "# 初稿\n\n" + String(repeating: "文档刷新位置\n\n", count: 90)
        try start.write(to: file, atomically: true, encoding: .utf8)
        let doc = try Document(desk, file)
        guard let editor = doc.editor else { throw TeXFailure("missing editor") }
        desk.tabs.append(doc)
        desk.activate(doc)
        let pdf = folder.appendingPathComponent("reading.pdf")
        let sample = try Data(contentsOf: desk.examples.appendingPathComponent("圆柱绕流.pdf"))
        try sample.write(to: pdf, options: .atomic)
        let paper = try Document(desk, pdf)
        guard let reader = paper.reader else { throw TeXFailure("missing PDF") }
        let displayed = reader.current
        try sample.write(to: pdf, options: .atomic)
        paper.reloadIfChanged()
        test(
            reader.current === displayed && !paper.changedOnDisk,
            "identical external replacement keeps PDF tiles but updates the disk version")
        let changed = PDFDocument(data: sample)!
        changed.removePage(at: 2)
        try changed.dataRepresentation()!.write(to: pdf, options: .atomic)
        paper.refreshDocument()
        test(
            reader.current?.pageCount == 2 && !paper.dirty && !paper.changedOnDisk,
            "manual refresh reads replaced PDF")
        try Data("unfinished".utf8).write(to: pdf, options: .atomic)
        paper.reloadIfChanged()
        test(reader.current?.pageCount == 2 && paper.external, "partial PDF never replaces readable pages")
        paper.pollDisk()
        test(
            paper.waitingForVersion == nil && paper.unreadableVersion == FileVersion(pdf),
            "a failed version is not parsed again on every tick")
        try sample.write(to: pdf, options: .atomic)
        paper.reloadIfChanged()
        test(reader.current?.pageCount == 3 && !paper.external, "a later complete PDF recovers automatically")
        let source =
            "\u{feff}"
            + start.replacingOccurrences(of: "初稿", with: "新稿").replacingOccurrences(of: "\n", with: "\r\n")
        func waitForWeb(_ tries: Int) {
            if !editor.ready && tries > 0 {
                later(0.06) { waitForWeb(tries - 1) }
                return
            }
            editor.web.evaluateJavaScript("document.querySelector('.cm-scroller').scrollTop=460") { _, _ in
                try! source.write(to: file, atomically: true, encoding: .utf8)
                doc.refreshDocument()
                later(0.24) {
                    editor.web.evaluateJavaScript(
                        "[window.clio.getText().startsWith('# 新稿'),document.querySelector('.cm-scroller').scrollTop>200]"
                    ) { value, _ in
                        test(
                            (value as? [Bool]) == [true, true] && !doc.dirty && !doc.external && doc.bom
                                && doc.newline == "\r\n",
                            "refresh keeps reading position and text encoding in WebKit")
                        test(editor.cachedOutline.first?.text.hasPrefix("新稿") == true,
                            "external refresh adopts the new outline before any further typing")
                        editor.append("本人修改\n")
                        later(0.18) {
                            let previous = FileVersion(file)
                            let newest = "来自外部的新稿"
                            try! newest.write(to: file, atomically: true, encoding: .utf8)
                            doc.reloadIfChanged()
                            test(
                                doc.dirty && doc.external && editor.text.contains("本人修改"),
                                "external rewrite never replaces local edits")
                            do {
                                try doc.publishCurrent(to: file, expected: previous)
                                test(false, "reject stale save")
                            } catch {
                                test(
                                    (try? String(contentsOf: file, encoding: .utf8)) == newest,
                                    "reject stale save after external overwrite")
                            }
                            let copy = folder.appendingPathComponent("copy.md")
                            try! doc.publishCurrent(to: copy, expected: FileVersion(copy))
                            test(
                                (try? Data(contentsOf: copy)) == Data((source + "本人修改\r\n").utf8),
                                "save copy preserves BOM and CRLF")
                            let cancel = Timer(timeInterval: 0.08, repeats: false) { _ in
                                MainActor.assumeIsolated { NSApp.abortModal() }
                            }
                            RunLoop.main.add(cancel, forMode: .modalPanel)
                            doc.refreshDocument()
                            test(
                                doc.dirty && doc.external && editor.text.hasSuffix("本人修改\n"),
                                "cancel refresh protects current edit")
                            let discard = Timer(timeInterval: 0.08, repeats: false) { _ in
                                MainActor.assumeIsolated {
                                    let button = NSApp.modalWindow?.contentView?.subviews.compactMap {
                                        $0 as? Tool
                                    }.first { $0.title == "放弃修改" }
                                    if let button { button.performClick(nil) } else { NSApp.abortModal() }
                                }
                            }
                            RunLoop.main.add(discard, forMode: .modalPanel)
                            doc.refreshDocument()
                            later(0.22) {
                                test(
                                    !doc.dirty && !doc.external && editor.text == newest && !doc.changedOnDisk,
                                    "explicit discard loads newest disk contents")
                                let now = file.modified!
                                try! "换成同等字数稿".write(to: file, atomically: false, encoding: .utf8)
                                try! fm.setAttributes([.modificationDate: now], ofItemAtPath: file.path)
                                test(doc.changedOnDisk, "detect same-size edit with preserved mtime")
                                doc.pollDisk()
                                doc.waitingSince -= 1
                                doc.pollDisk()
                                later(0.2) {
                                    test(
                                        editor.text == "换成同等字数稿" && !doc.dirty,
                                        "stable external rewrite updates the active buffer")
                                    if doc.dirty { doc.savedText = editor.text }
                                    desk.close(doc)
                                    done()
                                }
                            }
                        }
                    }
                }
            }
        }
        waitForWeb(60)
    } catch {
        test(false, "refresh fixtures: \(error)")
        done()
    }
}
