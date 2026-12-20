import AppKit

extension Desk {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "打开文件夹"
        panel.directoryURL = folder?.root.url ?? active?.file?.folder
        if panel.runModal() == .OK, let url = panel.url { openFolder(url) }
    }

    @discardableResult func openFolder(_ file: URL) -> Bool {
        let url = file.normalized
        guard url.isFileURL, let flags = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
            flags.isDirectory == true, flags.isPackage != true
        else { return false }
        if let folder, folder.root.url.path == url.path {
            if !folder.shown { folder.toggleVisibility() }
            folder.refresh()
            return true
        }
        closeFolder()
        hideProjectTrees()
        let sidebar = FolderSidebar(url, desk: self)
        folder = sidebar
        root.addSubview(sidebar, positioned: .above, relativeTo: header)
        arrangeFolder()
        return true
    }

    func closeFolder() {
        guard let folder else { return }
        folder.removeFromSuperview()
        self.folder = nil
        for doc in tabs where doc.folderPreview { doc.keepTab() }
        arrangeFolder()
    }

    func toggleFiles() {
        if let folder {
            folder.toggleVisibility()
        } else if active?.kind == "tex" {
            active?.editor?.toggleProjectTree()
        } else {
            chooseFolder()
        }
    }

    func hideProjectTrees() {
        for doc in tabs where doc.editor?.projectTreeVisible == true { doc.editor?.setProjectTree(false) }
    }

    // A change can still be travelling from WebKit when a second file is
    // clicked. Check the editor generation after focus has moved. A failed
    // check, IME composition or explicit return to that tab keeps it.
    func releasePreview(_ old: Document) {
        guard old.replaceablePreview else {
            old.keepTab()
            return
        }
        let finish = { [weak self, weak old] (unchanged: Bool) in
            guard let self, let old, old.folderPreview, let group = self.group(of: old) else { return }
            guard unchanged, old.replaceablePreview, group.selected !== old,
                !(self.allTabs?() ?? self.tabs).contains(where: { $0.linkedNote === old })
            else {
                old.keepTab()
                return
            }
            old.remember()
            self.removeClosedDocument(old)
            self.toolbar()
        }
        if let e = old.editor, e.ready { e.checkPreviewRevision(finish) } else { finish(true) }
    }

    func arrangeFolder() {
        placeViews()
        toolbar()
        root.layoutSubtreeIfNeeded()
    }
}

extension Document {
    func keepTab() {
        guard folderPreview else { return }
        folderPreview = false
        if let file { desk?.remember(file) }
        desk?.tabTitles()
    }
    var replaceablePreview: Bool {
        folderPreview && !dirty && !external && !refreshing && editor?.busy != true
            && reader?.editing != true && visiblePDF?.panels.isEmpty != false
            && editor?.markdown?.panels.isEmpty != false && editor?.markdown?.taking != true
            && reader?.organizer == nil && linkedNote == nil
    }
}
