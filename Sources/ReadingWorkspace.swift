import AppKit
import UniformTypeIdentifiers

/// A layout is a tree, not a list of visible tabs. Branch weights are local
/// to each split. No PDF bytes, source text, compiler settings, drafts or
/// images are serialized into a workspace.
struct ReadingWorkspace: Codable {
    struct Entry: Codable {
        var file: URL
        var state: DocumentMemory
        var tint: Int?
    }
    indirect enum Pane: Codable {
        case group([Int], selected: Int)
        case split(across: Bool, fraction: CGFloat, first: Pane, last: Pane)

        init?(_ tree: PaneTree, _ indices: [ObjectIdentifier: Int]) {
            switch tree {
            case .tabs(let group):
                let tabs = group.documents.compactMap { indices[ObjectIdentifier($0)] }
                guard let first = tabs.first else { return nil }
                self = .group(tabs, selected: indices[ObjectIdentifier(group.selected)] ?? first)
            case .fork(let fork):
                let a = Pane(fork.a, indices)
                let b = Pane(fork.b, indices)
                if let a, let b {
                    self = .split(across: fork.across, fraction: fork.ratio, first: a, last: b)
                } else if let remaining = a ?? b {
                    self = remaining
                } else {
                    return nil
                }
            }
        }
        func indices(depth: Int = 0) throws -> [Int] {
            guard depth < 48 else { throw TeXFailure("分栏层级过多。") }
            switch self {
            case .group(let tabs, let selected):
                guard tabs.contains(selected) else { throw TeXFailure("工作空间标签信息不完整。") }
                return tabs
            case .split(_, let ratio, let a, let b):
                guard ratio > 0, ratio < 1 else { throw TeXFailure("分栏比例无效。") }
                return try a.indices(depth: depth + 1) + b.indices(depth: depth + 1)
            }
        }
        func rebuild(_ docs: [Int: Document]) -> PaneTree? {
            switch self {
            case .group(let indices, let selected):
                let tabs = indices.compactMap { docs[$0] }
                guard let first = tabs.first else { return nil }
                let group = TabGroup(first)
                group.documents = tabs
                group.selected = docs[selected] ?? first
                return .tabs(group)
            case .split(let across, let fraction, let a, let b):
                let left = a.rebuild(docs)
                let right = b.rebuild(docs)
                guard let left, let right else { return left ?? right }
                return .fork(PaneFork(left, right, across: across, fraction: min(0.99, max(0.01, fraction))))
            }
        }
    }
    let format: Int
    let layout: Pane
    let entries: [Entry]
    let active: Int
    let folder: URL?
    let folderShown: Bool
    let width: CGFloat?
    let expanded: [String]?
    let linked: Bool

    init?(_ desk: Desk) {
        let docs = desk.tabs.filter { $0.file != nil && !$0.folderPreview }
        let indices = Dictionary(
            uniqueKeysWithValues: docs.enumerated().map { (ObjectIdentifier($0.element), $0.offset) })
        guard let tree = desk.tree, let pane = Pane(tree, indices) else { return nil }
        format = 1
        layout = pane
        entries = docs.compactMap { doc in
            doc.file.map { Entry(file: $0, state: DocumentMemory(doc), tint: doc.tintIndex) }
        }
        let fallbackActive =
            desk.group(of: desk.active).flatMap { indices[ObjectIdentifier($0.selected)] }
            ?? (try? pane.indices().first) ?? 0
        active =
            desk.active.flatMap { $0.folderPreview ? nil : indices[ObjectIdentifier($0)] } ?? fallbackActive
        folder = desk.folder?.root.url
        folderShown = desk.folder?.shown == true
        width = desk.folder?.preferredWidth
        expanded = desk.folder?.expanded.sorted()
        linked = desk.linkedPDF
    }
    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL, url.ext == "cliospace", let version = FileVersion(url), version.size <= 4_000_000,
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
            values.isRegularFile == true,
            let record = try? JSONDecoder().decode(Self.self, from: Data(contentsOf: url)),
            record.format == 1, !record.entries.isEmpty, record.entries.count <= 256,
            record.entries.indices.contains(record.active),
            try record.layout.indices().sorted() == Array(record.entries.indices),
            record.entries.allSatisfy({
                local($0.file) && $0.file.ext != "cliospace" && ($0.state.note.map(local) ?? true)
            }),
            record.folder.map(local) ?? true
        else { throw TeXFailure("无法读取这个Clio工作空间，请检查文件或版本。") }
        return record
    }
    static func local(_ url: URL) -> Bool {
        url.isFileURL && (url.host ?? "").isEmpty && url.path.hasPrefix("/") && !url.path.contains("\0")
    }
    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
    func publish(_ target: URL, expected: FileVersion?, in desk: Desk) throws -> WorkspaceBinding {
        let normalizedTarget = target.folder.normalized.appendingPathComponent(target.lastPathComponent)
        guard target.ext == "cliospace", target.isFileURL,
            (try? normalizedTarget.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true,
            entries.allSatisfy({ $0.file.ext != "cliospace" })
        else {
            throw TeXFailure("请保存为.cliospace文件。")
        }
        let data = try encoded()
        guard data.count <= 4_000_000, entries.count <= 256,
            try layout.indices().sorted() == Array(entries.indices)
        else {
            throw TeXFailure("工作空间过大，请减少标签后再保存。")
        }
        guard expected == FileVersion(normalizedTarget) else { throw TeXFailure("工作空间已变更，已保留外部版本。") }
        let staged = normalizedTarget.folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        try data.write(to: staged, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: staged) }
        try FileSafety.publish(staged, to: normalizedTarget, version: expected, opened: desk.allTabs?() ?? desk.tabs)
        guard let version = FileVersion(normalizedTarget) else { throw TeXFailure("未能确认工作空间写入。") }
        return WorkspaceBinding(file: normalizedTarget, version: version, data: data)
    }
}

struct WorkspaceBinding {
    let file: URL
    let version: FileVersion
    let data: Data
    var paused = false
}

extension Desk {
    /// Re-check the version at publication. Never overwrite an externally
    /// edited/moved workspace, or silently save a partial restore over it.
    @discardableResult
    func checkpointWorkspace() -> Bool {
        guard let current = workspace, !current.paused, !arranging, let state = ReadingWorkspace(self) else {
            return true
        }
        do {
            guard try state.encoded() != current.data else { return true }
            workspace = try state.publish(current.file, expected: current.version, in: self)
            return true
        } catch {
            workspace?.paused = true
            setWindowTitle()
            #if !CLIO_QA
                alert("工作空间自动保存已暂停", "文件已移动、更改或无法写入。可在“文件”菜单中另存工作空间。")
            #endif
            return false
        }
    }
    func saveWorkspace() {
        guard active?.reader?.commitInlineIfNeeded() != false else { return }
        let scratch = tabs.filter { $0.file == nil }
        if !scratch.isEmpty {
            guard confirm("先保存未命名文档？", "工作空间只记录已保存文档的位置。", buttons: ["逐个保存", "取消"]) == 0 else { return }
            for doc in scratch where !doc.save() { return }
        }
        for doc in tabs where doc.folderPreview { doc.keepTab() }
        guard let state = ReadingWorkspace(self) else { return }
        let panel = NSSavePanel()
        panel.title = "保存工作空间"
        panel.prompt = "保存"
        panel.message = "保留文件位置和窗口布局，今后的布局调整会自动保存。"
        panel.directoryURL =
            workspace?.file.folder ?? folder?.root.url ?? (active?.sample == false ? active?.file?.folder : nil)
        panel.nameFieldStringValue =
            (workspace?.file.stem ?? folder?.root.url.name ?? active?.file?.stem ?? "阅读") + ".cliospace"
        if let type = UTType(filenameExtension: "cliospace") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, var target = panel.url else { return }
        if target.pathExtension.isEmpty { target.appendPathExtension("cliospace") }
        target = target.folder.normalized.appendingPathComponent(target.lastPathComponent)
        if let other = findWorkspace?(target), other !== self {
            alert("这个工作空间在另一个窗口中打开")
            return
        }
        do {
            let expected = FileVersion(target)
            if expected != nil { _ = try ReadingWorkspace.read(target) }
            workspace = try state.publish(target, expected: expected, in: self)
            remember(target)
            setWindowTitle()
        } catch { pretty(error) }
    }

    func closeWorkspace() {
        guard workspace != nil, allowClose() else { return }
        workspace = nil
        showingHome = false
        for doc in tabs { removeClosedDocument(doc) }
        closeFolder()
        layout()
    }
    func chooseWorkspace() {
        let p = NSOpenPanel()
        if let type = UTType(filenameExtension: "cliospace") { p.allowedContentTypes = [type] }
        p.prompt = "打开工作空间"
        if p.runModal() == .OK, let url = p.url { _ = openWorkspace(url) }
    }
    private func relink(_ file: URL, directory: Bool) -> URL? {
        let p = NSOpenPanel()
        p.title = "重新关联“\(file.name)”"
        p.message = file.path
        p.canChooseFiles = !directory
        p.canChooseDirectories = directory
        p.prompt = "重新关联"
        if !directory, let type = UTType(filenameExtension: file.ext) { p.allowedContentTypes = [type] }
        return p.runModal() == .OK ? p.url?.normalized : nil
    }
    @discardableResult func openWorkspace(_ url: URL) -> Document? {
        let normalizedURL = url.normalized
        if let old = findWorkspace?(normalizedURL) {
            old.leaveHome()
            old.window.makeKeyAndOrderFront(nil)
            return old.active
        }
        do {
            let state = try ReadingWorkspace.read(normalizedURL)
            // Reuse a window containing only members of the requested space.
            // Its live buffers take precedence over any on-disk file.
            let matches = state.entries.compactMap { findOpenDocument?($0.file) }
            let target: Desk
            if let (host, doc) = matches.first {
                guard host.workspace == nil, matches.allSatisfy({ $0.0 === host }),
                    host.tabs.allSatisfy({ tab in matches.contains { $0.1 === tab } })
                else {
                    host.window.makeKeyAndOrderFront(nil)
                    host.activate(doc)
                    alert("“\(doc.title)”已在其他布局中打开", "请先关闭重叠的文档，再打开工作空间。现有窗口和修改会保留。")
                    return nil
                }
                target = host
            } else {
                target = tabs.isEmpty && folder == nil ? self : newWorkspaceWindow?() ?? self
            }
            do {
                try target.restoreWorkspace(state, from: normalizedURL) { file, isFolder in
                    target.relink(file, directory: isFolder)
                }
                target.window.makeKeyAndOrderFront(nil)
                return target.active
            } catch {
                if target !== self && target.tabs.isEmpty { target.window.close() }
                throw error
            }
        } catch {
            pretty(error)
            return nil
        }
    }

    func restoreWorkspace(
        _ state: ReadingWorkspace, from source: URL,
        relocate: (URL, Bool) -> URL?
    ) throws {
        guard workspace == nil, let version = FileVersion(source),
            active?.reader?.commitInlineIfNeeded() != false
        else {
            throw TeXFailure("当前窗口已有文档。")
        }
        var resolved = [Int: Document]()
        var moved = [String: URL]()
        var partial = false
        func valid(_ file: URL, folder: Bool) -> Bool {
            guard ReadingWorkspace.local(file),
                let meta = try? file.resourceValues(forKeys: [
                    .isDirectoryKey, .isRegularFileKey, .isPackageKey,
                ])
            else { return false }
            return folder
                ? meta.isDirectory == true && meta.isPackage != true
                : meta.isRegularFile == true && file.ext != "cliospace"
        }
        func locate(_ file: URL, folder: Bool = false) -> URL? {
            if let url = moved[file.path] { return url }
            if valid(file, folder: folder) { return file.normalized }
            // A folder may have been moved together with all of its chapters.
            for key in moved.keys.sorted(by: { $0.count > $1.count }) where file.path.hasPrefix(key + "/") {
                guard let base = moved[key], base.hasDirectoryPath else { continue }
                let rel = String(file.path.dropFirst(key.count + 1))
                let candidate = base.appendingPathComponent(rel).normalized
                if candidate.path.hasPrefix(base.path + "/"), valid(candidate, folder: folder) {
                    return candidate
                }
            }
            guard let replacement = relocate(file, folder), valid(replacement, folder: folder) else {
                partial = true
                return nil
            }
            moved[file.path] = replacement
            return replacement
        }
        let directory = state.folder.flatMap { locate($0, folder: true) }
        for (index, entry) in state.entries.enumerated() {
            let live = tabs.first(where: { $0.matches(entry.file) })
            let url = live?.file?.normalized ?? locate(entry.file)
            guard let url else { continue }
            guard !resolved.values.contains(where: { $0.matches(url) }),
                findOpenDocument?(url).map({ $0.0 === self }) ?? true
            else {
                throw TeXFailure("“\(url.name)”已打开，未改动原窗口。")
            }
            let existing = live ?? tabs.first(where: { $0.matches(url) })
            guard
                let doc = existing
                    ?? (try? Document(self, url, savedTint: entry.tint, restoringWorkspace: true)),
                doc.kind == entry.state.kind
            else {
                partial = true
                continue
            }
            resolved[index] = doc
            moved[entry.file.path] = url
        }
        guard let next = state.layout.rebuild(resolved) else { throw TeXFailure("未能找到工作空间中的文档。") }
        guard tabs.allSatisfy({ tab in resolved.values.contains { $0 === tab } }) else {
            throw TeXFailure("当前窗口还有其他文档，已保留原布局。")
        }
        let encodedState = try state.encoded()
        guard version == FileVersion(source) else { throw TeXFailure("工作空间已在外部更改，保留当前文档。") }
        func resolveNoteURL(_ file: URL) -> URL? {
            if let mapped = moved[file.path], valid(mapped, folder: false) { return mapped }
            if valid(file, folder: false) { return file.normalized }
            for key in moved.keys.sorted(by: { $0.count > $1.count }) where file.path.hasPrefix(key + "/") {
                guard let base = moved[key], base.hasDirectoryPath else { continue }
                let rel = String(file.path.dropFirst(key.count + 1))
                let candidate = base.appendingPathComponent(rel).normalized
                if candidate.path.hasPrefix(base.path + "/"), valid(candidate, folder: false) {
                    return candidate
                }
            }
            return nil
        }
        for index in resolved.keys.sorted() {
            guard let doc = resolved[index] else { continue }
            var saved = state.entries[index].state
            if let old = saved.note, let note = resolveNoteURL(old),
                ["md", "mdown", "markdown"].contains(note.ext), !doc.matches(note)
            {
                saved.note = note
                doc.linkedNote = resolved.values.first { $0 !== doc && $0.kind == "md" && $0.matches(note) }
            } else {
                saved.note = nil
            }
            if doc.folderPreview { doc.keepTab() }
            if !tabs.contains(where: { $0 === doc }) {
                saved.apply(doc, inGroup: next.leaves.count > 1)
            } else {
                // Preserve the user's cursor, selection, IME and unsaved text in a reused tab.
                doc.editor?.panePresentation = saved.splitPresentation
                if let e = doc.editor, e.presentationBeforeComparison != nil,
                    let paneTarget = saved.splitPresentation
                {
                    e.transition(to: paneTarget)
                }
                if let note = saved.note { doc.savedNote = note }
            }
        }
        if let directory, openFolder(directory), let folder {
            folder.preferredWidth = min(400, max(196, state.width ?? 238))
            if let paths = state.expanded, let base = state.folder {
                folder.expanded = Set(
                    paths.filter { $0.hasPrefix(base.path + "/") }.map {
                        directory.path + String($0.dropFirst(base.path.count))
                    })
            } else if state.expanded == nil {
                folder.expanded = []
            }
            if !state.folderShown { folder.toggleVisibility() }
        } else if directory == nil {
            closeFolder()
        }
        tree = next
        tabs = next.leaves.flatMap(\.documents)
        active =
            resolved[state.active].flatMap { selected in visible.first { $0 === selected } } ?? visible.first
        showReading()
        let desiredLinked = state.linked
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.linkedPDF = desiredLinked && self.canLink
            if self.linkedPDF { self.toolbar() }
        }
        guard version == FileVersion(source) else { throw TeXFailure("工作空间已在外部更改，保留当前文档。") }
        workspace = WorkspaceBinding(file: source, version: version, data: encodedState, paused: partial)
        remember(source)
        setWindowTitle()
        #if !CLIO_QA
            if partial { alert("部分文件未能恢复", "已保留原工作空间。可以重新打开并定位文件，或将当前布局另存。") }
        #endif
    }
}
