import AppKit
import PDFKit

extension Document {
    var canRefresh: Bool { file != nil && !sample && !refreshing }
    private func noteExternalChange() {
        if !external {
            external = true
            desk?.toolbar()
        }
    }

    // Editors often truncate and refill a file, or swap its inode. Wait for
    // two stable observations before replacing a visible document.
    func pollDisk() {
        guard canRefresh, let file else { return }
        let version = FileVersion(file)
        guard version != diskVersion else {
            waitingForVersion = nil
            unreadableVersion = nil
            if external && version != nil {
                external = false
                desk?.toolbar()
            }
            return
        }
        guard let version, !dirty else {
            noteExternalChange()
            return
        }
        guard version != unreadableVersion else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if waitingForVersion != version {
            waitingForVersion = version
            waitingSince = now
        } else if now - waitingSince > 0.28 {
            reloadIfChanged()
        }
    }

    func reloadIfChanged() {
        guard canRefresh, changedOnDisk else { return }
        guard !dirty else {
            noteExternalChange()
            return
        }
        readDisk(manual: false)
    }

    func refreshDocument() {
        guard canRefresh, let file else { return }
        guard FileVersion(file) != nil else {
            noteExternalChange()
            alert("暂时找不到原文件", "当前内容仍在Clio中，可以另存为新文件。")
            return
        }
        if dirty {
            let choice = confirm(
                "刷新文档？", "载入磁盘版本会丢弃当前修改。你可以先把修改存为副本。",
                buttons: ["另存并刷新", "取消", "放弃修改"])
            switch choice {
            case 0:
                let copyName =
                    file.pathExtension.isEmpty
                    ? file.stem + "-副本" : file.stem + "-副本." + file.pathExtension
                guard reader?.commitInlineIfNeeded() != false,
                    let copy = chooseSave(copyName, folder: file.folder, pdfOnly: kind == "pdf")?.normalized
                else { return }
                do {
                    guard !FileSafety.same(copy, file), copy.ext == file.ext else {
                        throw TeXFailure("请选择同格式的新文件，保留原文件。")
                    }
                    try publishCurrent(to: copy, expected: FileVersion(copy))
                    desk?.remember(copy)
                } catch {
                    pretty(error)
                    return
                }
            case 2: break
            default: return
            }
        }
        readDisk(manual: true)
    }

    private func readDisk(manual: Bool) {
        guard let file, !refreshing else { return }
        let observed = FileVersion(file)
        do {
            guard let version = observed else { throw TeXFailure("找不到原文件。") }
            if !manual, version.size == 0, diskVersion?.size != 0 {
                unreadableVersion = version
                noteExternalChange()
                return
            }
            let data = try Data(contentsOf: file)
            guard FileVersion(file) == version else { throw TeXFailure("文件仍在写入，请稍后刷新。") }
            refreshing = true
            let finish = { [weak self] (accepted: Bool) in
                guard let self else { return }
                self.refreshing = false
                guard accepted else {
                    self.noteExternalChange()
                    if manual { alert("编辑器仍在输入", "已保留当前内容，请完成输入后再刷新。") }
                    return
                }
                self.diskVersion = version
                self.unreadableVersion = nil
                self.baselinePath = file.path
                self.stamp = version.modified
                self.waitingForVersion = nil
                self.external = false
                self.recovered = false
                self.touch()
                self.desk?.toolbar()
            }
            if let reader {
                // Some typesetters atomically replace an unchanged PDF. Keep
                // the live tiles, search, selection, page trail and undo stack.
                if !dirty && reader.drawing.marks.isEmpty && reader.bytes == data {
                    finish(true)
                    return
                }
                guard reader.load(data, keep: true, interactive: manual) else {
                    throw TeXFailure("暂时无法读取PDF，已保留当前内容。")
                }
                if reader.editing {
                    if !reader.permission {
                        reader.toggleEditing()
                    } else {
                        reader.editSession.discardPendingEdits()
                        reader.updateTools()
                    }
                }
                rememberPins()
                reader.persistBookmarks()
                finish(true)
            } else if let editor {
                let source = try SourceFile(data)
                editor.adoptDiskText(source.text) { [weak self] accepted in
                    if accepted {
                        self?.savedText = source.text
                        self?.bom = source.bom
                        self?.newline = source.newline
                    }
                    finish(accepted)
                }
            } else if let stage = body as? ImageStage, let image = NSImage(data: data), image.isValid {
                stage.imageView.image = image
                stage.scale.sync()
                finish(true)
            } else {
                throw TeXFailure("暂时无法读取文件，已保留当前内容。")
            }
        } catch {
            refreshing = false
            // Retry an unreadable file only if it changes or the user requests it.
            unreadableVersion = observed
            waitingForVersion = nil
            noteExternalChange()
            if manual { pretty(error) }
        }
    }

    /// Stage the bytes in the same directory, then recheck the version the user
    /// actually saw, including changes made while a confirmation was open.
    func publishCurrent(to url: URL, expected: FileVersion?, textOverride: String? = nil) throws {
        try FileSafety.check(url, opened: desk?.allTabs?() ?? desk?.tabs ?? [], owner: self)
        let data: Data
        if let reader {
            data = try reader.completePDF()
        } else if let editor {
            let value = (bom ? "\u{feff}" : "") + (textOverride ?? editor.text).replacingOccurrences(of: "\n", with: newline)
            data = Data(value.utf8)
        } else {
            throw TeXFailure("无法保存此格式。")
        }
        let staged = url.folder.appendingPathComponent(".clio-" + UUID().uuidString)
        try data.write(to: staged, options: .withoutOverwriting)
        defer { if fm.fileExists(atPath: staged.path) { try? fm.removeItem(at: staged) } }
        try FileSafety.check(url, opened: desk?.allTabs?() ?? desk?.tabs ?? [], owner: self)
        guard expected == FileVersion(url) else {
            if matches(url) { noteExternalChange() }
            throw TeXFailure("保存期间文件再次发生变化，已保留两个版本。请刷新或另存为副本。")
        }
        if expected == nil {
            try fm.moveItem(at: staged, to: url)
        } else {
            _ = try fm.replaceItemAt(url, withItemAt: staged)
        }
    }
}
