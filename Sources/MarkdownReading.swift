import AppKit
import WebKit

/// Markdown coordinates live in CSS points, measured from the top of the
/// preview viewport. NSView's shelf and the PDF canvas use a bottom origin.
final class MarkdownReading: NSObject, NSWindowDelegate {
    weak var editor: Editor?
    weak var document: Document?
    let pins = PinBoard()
    let selectionBar = SelectionBar()
    var panels = [ClippingPanel]()
    var crop: MarkdownCrop?
    var viewport = CGRect.zero
    var starting: UUID?
    var taking = false
    private var pictures = [UUID: Data]()
    private var persistent = Set<UUID>()
    static var storage: URL { Draft.directory.folder.appendingPathComponent("Selections", isDirectory: true) }
    var previewFrame: CGRect {
        guard let e = editor else { return .zero }
        return CGRect(
            x: viewport.minX, y: e.bounds.height - viewport.maxY,
            width: viewport.width, height: viewport.height
        ).intersection(e.bounds)
    }
    init(_ editor: Editor) {
        self.editor = editor
        super.init()
        selectionBar.isHidden = true
        selectionBar.connect(self)
        selectionBar.wantsLayer = true
        selectionBar.layer?.borderColor = NSColor.separatorColor.cgColor
        selectionBar.layer?.borderWidth = 0.7
        editor.addSubview(selectionBar)
        editor.addSubview(pins)
        pins.markdown = self
        pins.onChange = { [weak self] in
            guard let self else { return }
            let ids = Set(self.pins.cards.compactMap(\.imageID))
            self.pictures = self.pictures.filter { ids.contains($0.key) }
            self.place()
            self.document?.rememberPins()
        }
    }
    func boundsChanged(_ info: [String: Any]) {
        guard let r = Self.rect(info), r != viewport else { return }
        viewport = r
        selectionBar.isHidden = true
        if crop != nil { cancel() }
        place()
    }
    func showSelection(_ info: [String: Any]) {
        selectionBar.isHidden = true
        guard crop == nil, editor?.mode != 0, let region = Self.rect(info), let editor else { return }
        let area = previewFrame.insetBy(dx: 5, dy: 5)
        let box = CGRect(
            x: region.minX, y: editor.bounds.height - region.maxY, width: region.width, height: region.height)
        guard area.intersects(box), area.width >= 90, area.height >= 53 else { return }
        let w = selectionBar.arrange(allowed: true, canMark: false, width: area.width)
        let y = box.minY - 42 >= area.minY ? box.minY - 42 : min(area.maxY - 36, box.maxY + 6)
        selectionBar.frame =
            CGRect(x: max(area.minX, min(area.maxX - w, box.midX - w / 2)), y: y, width: w, height: 36).integral
        selectionBar.isHidden = false
    }
    func place() {
        if editor?.mode == 0 || crop != nil { selectionBar.isHidden = true }
        let rect = previewFrame
        guard !rect.isEmpty else {
            pins.isHidden = true
            return
        }
        _ = pins.place(in: rect, hidden: editor?.mode == 0 || crop != nil)
    }
    func use(_ data: Data, line: Int, rect: CGRect, action: CropAction) {
        switch action {
        case .copy:
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(data, forType: .png)
        case .note: document?.excerptImage(data, page: line - 1, fragment: "#L\(line)")
        case .pin:
            guard let image = NSImage(data: data) else { return }
            document?.keepTab()
            let id = UUID()
            pictures[id] = data
            image.size = rect.size
            pins.add(image, page: line - 1, title: "截图", rect: rect, imageID: id)
        case .cancel: break
        }
    }
    func configure(_ card: PinCard) {
        let line = card.page + 1
        card.jump.title = "第\(line)行"
        card.jump.toolTip = "返回原文 · 第\(line)行"
        card.jump.style()
        card.jump.setAccessibilityLabel("返回第\(line)行")
        card.close.setAccessibilityLabel("取消固定第\(line)行的选区")
        card.paper.setAccessibilityLabel("放大查看第\(line)行的截图")
        card.jump.handler = { [weak self] in self?.returnTo(line) }
        card.expand.handler = { [weak self, weak card] in if let card { self?.popOut(card) } }
        let menu = NSMenu()
        menu.addItem(Choice("在独立浮窗中打开") { [weak card] in card?.expand.handler?() })
        for (title, action) in [("复制截图", CropAction.copy), ("摘录到笔记", .note)] {
            menu.addItem(
                Choice(title) { [weak self, weak card] in
                    guard let self, let card, let id = card.imageID, let data = self.pictures[id] else {
                        return
                    }
                    self.use(data, line: line, rect: card.rect, action: action)
                })
        }
        card.paper.menu = menu
    }
    func popOut(_ card: PinCard) {
        guard let e = editor, let window = e.window, let id = card.imageID, let data = pictures[id] else {
            return
        }
        if let panel = panels.first(where: { $0.key == id }) {
            panel.orderFront(nil)
            return
        }
        let panel = ClippingPanel.floatingImage()
        panel.key = id
        let line = card.page + 1
        let rect = card.rect
        panel.displayMarkdown(
            card, jump: { [weak self] in self?.returnTo(line) },
            copy: { [weak self] in self?.use(data, line: line, rect: rect, action: .copy) },
            note: { [weak self] in self?.use(data, line: line, rect: rect, action: .note) })
        panel.placeImage(e, pins: pins, window: window)
        panels.append(panel)
        panel.delegate = self
        panel.orderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if let p = notification.object as? ClippingPanel { panels.removeAll { $0 === p } }
    }
    func close() {
        for panel in panels {
            panel.delegate = nil
            panel.close()
        }
        panels.removeAll()
    }
    func returnTo(_ line: Int) {
        guard let doc = document, let desk = doc.desk, let editor else { return }
        #if !CLIO_QA
            NSApp.activate()
        #endif
        desk.window.makeKeyAndOrderFront(nil)
        desk.activate(doc)
        guard desk.active === doc else { return }
        editor.revealLine(line)
    }
    func selection(_ action: CropAction) {
        editor?.web.evaluateJavaScript("window.clio.selectionInfo()") { [weak self] value, _ in
            guard let self, let d = self.document else { return }
            guard let info = value as? [String: Any],
                let text = info["text"] as? String, let line = info["line"] as? Int
            else {
                if action == .note { d.desk?.openNotes(d, "", 0) } else { self.toggleCrop() }
                return
            }
            self.selectionBar.isHidden = true
            if action == .copy {
                Self.copyText(text)
            } else if action == .note {
                guard d.file != nil || d.save() else { return }
                d.desk?.openNotes(d, text, max(0, line - 1))
            } else if let rect = Self.rect(info) {
                self.snapshot(rect.insetBy(dx: -2, dy: -2), action)
            }
        }
    }
    func context(_ info: [String: Any]) {
        guard let web = editor?.web, let box = Self.rect(info), let x = info["xAt"] as? CGFloat,
            let y = info["yAt"] as? CGFloat
        else { return }
        let menu = NSMenu()
        for (key, name) in [("text", "复制文字"), ("formula", "复制LaTeX源码"), ("table", "复制为Markdown表格")] {
            if let text = info[key] as? String, !text.isEmpty {
                menu.addItem(Choice(name) { Self.copyText(text) })
            }
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let area = box.insetBy(dx: -3, dy: -3)
        let clipped = area.intersection(viewport)
        let hasText = (info["text"] as? String)?.isEmpty == false
        if !clipped.isNull && clipped.width >= 2 && clipped.height >= 2 {
            for (title, action) in [("复制截图", CropAction.copy), ("摘录到笔记", .note), ("固定选区", .pin)] {
                menu.addItem(
                    Choice(title) { [weak self] in
                        if action == .note && hasText {
                            self?.selection(.note)
                        } else {
                            self?.snapshot(clipped, action)
                        }
                    })
            }
        } else if hasText {
            menu.addItem(Choice("摘录到笔记") { [weak self] in self?.selection(.note) })
        }
        menu.addItem(Choice("框选截图") { [weak self] in self?.toggleCrop() })
        menu.popUp(positioning: nil, at: CGPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), in: web)
    }
    static func copyText(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    // Only the captured pixels are saved. They never enter UserDefaults or
    // a workspace file. UUIDs keep untrusted document names out of paths.
    func detachSavedImages() {
        // A Save As must leave the old file's pinned images independent.
        var copies = [UUID: Data]()
        for card in pins.cards {
            guard let id = card.imageID, let data = pictures[id] else { continue }
            let newID = UUID()
            card.imageID = newID
            for panel in panels where panel.key == id { panel.key = newID }
            copies[newID] = data
        }
        pictures = copies
        persistent = []
    }
    func persist(_ state: SavedPinBoard) throws {
        let wanted = Set(state.items.compactMap(\.imageID))
        let storage = Self.storage
        if !wanted.isEmpty {
            try fm.createDirectory(
                at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        for id in wanted.subtracting(persistent) {
            if let data = pictures[id] {
                try data.write(to: storage.appendingPathComponent(id.uuidString + ".png"), options: .atomic)
            }
        }
        for id in persistent.subtracting(wanted) {
            try? fm.removeItem(at: storage.appendingPathComponent(id.uuidString + ".png"))
        }
        pictures = pictures.filter { wanted.contains($0.key) }
        persistent = wanted
    }
    func restore(_ state: SavedPinBoard) {
        var images = [UUID: NSImage]()
        for item in state.items {
            guard let id = item.imageID,
                let data = try? Data(
                    contentsOf: Self.storage.appendingPathComponent(id.uuidString + ".png"),
                    options: .mappedIfSafe),
                let image = NSImage(data: data), item.width > 0, item.height > 0
            else { continue }
            image.size = item.rect.size
            images[id] = image
            pictures[id] = data
            persistent.insert(id)
        }
        pins.restoreMarkdown(state, images: images)
    }
}

extension Document {
    func excerptImage(_ data: Data, page: Int, fragment: String) {
        guard let desk, file != nil || save(), let file else { return }
        desk.openNotes(self, "", page, force: true)
        guard let note = linkedNote, note !== self, let editor = note.editor,
            (note.file != nil && !note.sample) || note.save(), let url = note.file
        else { return }
        do {
            let expected = url.folder.normalized.appendingPathComponent("Clio-Images", isDirectory: true)
            let folder = expected
            if fm.fileExists(atPath: folder.path) {
                let vals = try folder.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
                guard vals.isSymbolicLink != true, vals.isDirectory == true,
                    folder.normalized.path == expected.path
                else {
                    throw TeXFailure("图片目录不在笔记旁。")
                }
            } else {
                guard folder.normalized.path == expected.path else {
                    throw TeXFailure("图片目录不在笔记旁。")
                }
            }
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let asset = folder.appendingPathComponent(
                "p\(page+1)-\(UUID().uuidString.prefix(8).lowercased()).png")
            try data.write(to: asset, options: .withoutOverwriting)
            let heading = editor.text.isEmpty ? "# " + file.stem : ""
            let name = kind == "md" ? "第\(page+1)行" : "p.\(page+1)"
            editor.append(
                heading + "\n\n![\(name)](Clio-Images/\(asset.name))\n"
                    + noteReference(page, fragment: fragment, note: note) + "\n")
            desk.rememberNotes()
        } catch { pretty(error) }
    }
    func noteReference(_ page: Int, fragment: String, note: Document) -> String {
        let label = (file?.stem ?? title).replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(
            of: "]", with: "\\]")
        let name = kind == "md" ? "第\(page+1)行" : "p.\(page+1)"
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        var path = (file?.name ?? title).addingPercentEncoding(withAllowedCharacters: safe) ?? ""
        if let file, let other = note.file, other.folder.normalized.path != file.folder.normalized.path {
            let src = file.normalized.pathComponents
            let dst = other.folder.normalized.pathComponents
            let common = zip(src, dst).prefix(while: { $0 == $1 }).count
            path =
                String(repeating: "../", count: dst.count - common)
                + src.dropFirst(common).map { $0.addingPercentEncoding(withAllowedCharacters: safe) ?? "" }
                .joined(separator: "/")
        }
        return "[\(label) \(name)](\(path)\(fragment))"
    }
}
