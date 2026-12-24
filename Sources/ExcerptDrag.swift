import AppKit

final class ExcerptDragRegistry {
    static let pasteboardType = NSPasteboard.PasteboardType("local.nate.clio.excerpt")

    struct Payload {
        weak var source: Document?
        let page: Int
        let fragment: String
        let alt: String
        let exportPNG: () -> Data?
    }

    private static var items = [String: Payload]()

    static func register(_ payload: Payload) -> String {
        let token = UUID().uuidString
        items[token] = payload
        return token
    }

    static func payload(for token: String) -> Payload? {
        items[token]
    }

    static func consume(_ token: String) -> Payload? {
        items.removeValue(forKey: token)
    }

    static func clear(_ token: String) {
        items.removeValue(forKey: token)
    }

    static func pasteboardItem(for payload: Payload) -> (token: String, item: NSPasteboardItem) {
        let token = register(payload)
        let item = NSPasteboardItem()
        item.setString(token, forType: pasteboardType)
        return (token, item)
    }

    static func dragImage(from source: NSImage) -> NSImage {
        let maxEdge: CGFloat = 140
        let size = source.size
        let scale = min(1, maxEdge / max(1, max(size.width, size.height)))
        let target = NSSize(width: max(24, round(size.width * scale)), height: max(24, round(size.height * scale)))
        let img = NSImage(size: target)
        img.lockFocus()
        let rect = NSRect(origin: .zero, size: target)
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).addClip()
        source.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.9)
        img.unlockFocus()
        return img
    }

    @discardableResult
    static func dropExcerpt(token: String, into doc: Document, at offset: Int) -> Bool {
        guard doc.kind == "md", doc.editor?.mode != 2,
            let payload = consume(token),
            let source = payload.source,
            let png = payload.exportPNG()
        else { return false }
        return MarkdownAssets.importImages(
            [.pngData(png, alt: payload.alt, prefix: "p\(payload.page + 1)")],
            into: doc,
            at: offset,
            backlinkBuilder: { target in
                source.noteReference(payload.page, fragment: payload.fragment, note: target)
            })
    }
}
