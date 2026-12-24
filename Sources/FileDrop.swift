import AppKit
import WebKit

/// A file opens in the pane under the pointer, even if a different pane has
/// keyboard focus. Tracking never changes the active document or reads a file.
final class DropRoot: Surface {
    static let fileTypes: [NSPasteboard.PasteboardType] = [.fileURL, .init("NSFilenamesPboardType")]
    weak var desk: Desk?
    private let outline = DropOutline()
    var dropFrame: CGRect? { outline.superview == nil ? nil : outline.frame }

    override func layout() {
        super.layout()
        desk?.placeViews()
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        // PDFThumbnailView creates its image cells lazily. They register for
        // Finder images even when read-only, hiding drops from their ancestors.
        if let image = hit as? NSImageView, !image.isEditable, !image.registeredDraggedTypes.isEmpty {
            image.unregisterDraggedTypes()
        }
        return hit
    }
    private func target(_ sender: NSDraggingInfo) -> TabGroup? {
        if desk?.showingHome == true { return nil }
        let point = convert(sender.draggingLocation, from: nil)
        return desk?.groups.first { $0.frame.contains(point) } ?? desk?.group(of: desk?.active)
    }
    private func folderTarget(_ sender: NSDraggingInfo) -> TabDestination? {
        guard let source = sender.draggingSource as? FolderOutline, let desk else { return nil }
        if let file = source.draggedURL, desk.visible.contains(where: { $0.file?.path == file.path }) {
            return nil
        }
        let p = convert(sender.draggingLocation, from: nil)
        guard desk.folder?.frame.contains(p) != true, let group = target(sender), group.frame.contains(p) else {
            return nil
        }
        return desk.dropTarget(at: p, moving: nil)
    }
    static func containsFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: fileTypes) != nil
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Self.containsFiles(sender.draggingPasteboard) else { return [] }
        return draggingUpdated(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let allowed = sender.draggingSourceOperationMask
        guard let op = [NSDragOperation.copy, .link, .generic].first(where: { allowed.contains($0) })
        else {
            outline.removeFromSuperview()
            return []
        }
        let destination = folderTarget(sender)
        if sender.draggingSource is FolderOutline,
            desk?.folder?.frame.contains(convert(sender.draggingLocation, from: nil)) == true
        {
            outline.removeFromSuperview()
            return []
        }
        let rect: CGRect
        if let destination, destination.side != nil {
            rect = destination.highlight
        } else {
            rect = target(sender)?.frame ?? bounds
        }
        if outline.frame != rect { outline.frame = rect }
        if outline.superview == nil { addSubview(outline, positioned: .above, relativeTo: nil) }
        return op
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { outline.removeFromSuperview() }
    override func draggingEnded(_ sender: NSDraggingInfo) { outline.removeFromSuperview() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        outline.removeFromSuperview()
        let board = sender.draggingPasteboard
        guard let desk, Self.containsFiles(board) else { return false }
        let files =
            board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
            ?? []
        let group = target(sender)
        if sender.draggingSource is FolderOutline {
            if desk.folder?.frame.contains(convert(sender.draggingLocation, from: nil)) == true { return false }
            let destination = folderTarget(sender)
            if let folder = desk.folder, folder.floating { folder.toggleVisibility() }
            if let side = destination?.side, let file = files.first {
                return desk.openForComparison(file, side: side, in: destination?.group) != nil
            }
        }
        var openedFolder = false
        var seen = Set<URL>()
        var accepted = false
        for file in files where file.isFileURL {
            let url = file.normalized
            guard seen.insert(url).inserted,
                let flags = try? url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            else { continue }
            if flags.isDirectory == true {
                if !openedFolder { openedFolder = desk.openFolder(url) }
                continue
            }
            guard flags.isRegularFile == true else { continue }
            if !accepted, desk.active?.reader?.commitInlineIfNeeded() == false { return false }
            if desk.open(url, in: group.flatMap { g in desk.groups.contains { $0 === g } ? g : nil }) != nil {
                accepted = true
            }
        }
        return accepted || openedFolder
    }
}

private final class DropOutline: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 4), xRadius: 8, yRadius: 8)
        irisInk.withAlphaComponent(0.04).setFill()
        path.fill()
        irisInk.withAlphaComponent(0.78).setStroke()
        path.lineWidth = 1.5
        path.stroke()
    }
}

/// WebKit accepts URLs as editor content and as navigation requests. Forward
/// Finder drags to the same destination as the rest of the window, but leave
/// text selections and links with WebKit.
final class DocumentWebView: WKWebView {
    weak var editor: Editor?
    private weak var fileTarget: DropRoot?
    private enum LocalDropKind { case none, excerpt, images }
    private var localDrop: LocalDropKind = .none

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        registerForDraggedTypes(registeredDraggedTypes + [ExcerptDragRegistry.pasteboardType])
    }
    required init?(coder: NSCoder) { fatalError() }

    private static func imageFileURLs(_ pasteboard: NSPasteboard) -> [URL]? {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
            !urls.isEmpty,
            urls.allSatisfy(MarkdownAssets.isSupportedImage)
        else { return nil }
        return urls
    }

    private func webCSSPoint(for sender: NSDraggingInfo) -> CGPoint {
        let p = convert(sender.draggingLocation, from: nil)
        return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pb = sender.draggingPasteboard
        if pb.availableType(from: [ExcerptDragRegistry.pasteboardType]) != nil {
            fileTarget = nil
            guard let ed = editor, ed.kind == "md", ed.mode != 2 else {
                localDrop = .none
                return []
            }
            localDrop = .excerpt
            let pt = webCSSPoint(for: sender)
            ed.js("showDropCaret(\(pt.x),\(pt.y))")
            return .copy
        }
        if let ed = editor, ed.isWriting, Self.imageFileURLs(pb) != nil {
            fileTarget = nil
            localDrop = .images
            let pt = webCSSPoint(for: sender)
            ed.js("showDropCaret(\(pt.x),\(pt.y))")
            return .copy
        }
        localDrop = .none
        fileTarget = DropRoot.containsFiles(pb) ? window?.contentView as? DropRoot : nil
        return fileTarget?.draggingEntered(sender) ?? super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if localDrop != .none, let ed = editor {
            let pt = webCSSPoint(for: sender)
            ed.js("showDropCaret(\(pt.x),\(pt.y))")
            return .copy
        }
        return fileTarget?.draggingUpdated(sender) ?? super.draggingUpdated(sender)
    }
    override func draggingExited(_ sender: NSDraggingInfo?) {
        if localDrop != .none {
            editor?.js("clearDropCaret()")
            localDrop = .none
            return
        }
        guard let fileTarget else {
            super.draggingExited(sender)
            return
        }
        fileTarget.draggingExited(sender)
        self.fileTarget = nil
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        localDrop != .none || fileTarget != nil || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if localDrop != .none, let ed = editor, let doc = ed.markdown?.document {
            let kind = localDrop
            localDrop = .none
            let pb = sender.draggingPasteboard
            let pt = webCSSPoint(for: sender)
            let token = kind == .excerpt ? pb.string(forType: ExcerptDragRegistry.pasteboardType) : nil
            let images = kind == .images ? Self.imageFileURLs(pb) : nil
            evaluateJavaScript("window.clio.finishDropCaret(\(pt.x),\(pt.y))") { value, _ in
                let offset = value as? Int ?? 0
                if let token {
                    ExcerptDragRegistry.dropExcerpt(token: token, into: doc, at: offset)
                } else if let images {
                    MarkdownAssets.importImages(
                        images.map(ImageImportSource.fileURL), into: doc, at: offset)
                }
            }
            return true
        }
        return fileTarget?.performDragOperation(sender) ?? super.performDragOperation(sender)
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if localDrop == .none && fileTarget == nil,
            WKWebView.instancesRespond(to: #selector(NSDraggingDestination.concludeDragOperation(_:)))
        {
            super.concludeDragOperation(sender)
        }
        editor?.js("clearDropCaret()")
        localDrop = .none
        fileTarget = nil
    }
    override func draggingEnded(_ sender: NSDraggingInfo) {
        editor?.js("clearDropCaret()")
        localDrop = .none
        fileTarget?.draggingEnded(sender)
        fileTarget = nil
    }
}
