import AppKit
import PDFKit
import Synchronization

/// Keep the last visible PDFKit tiles on screen while a changed TeX product
/// lays out and paints at the restored reading position. No bitmap capture or
/// second rendering of the paper on the main thread.
final class TeXPreviewCanvas: PageCanvas {
    private var previous: PageCanvas?
    private var painted = [ObjectIdentifier: [CGRect]]()
    private var check: DispatchWorkItem?
    private nonisolated let waiting = Atomic(false)

    func prepare(behind old: PageCanvas) {
        // If another build won the race, keep the last *painted* canvas.
        if let pending = old as? TeXPreviewCanvas, let visible = pending.takePrevious() {
            retire(pending)
            previous = visible
        } else {
            previous = old
        }
        waiting.store(true, ordering: .relaxed)
        // A hidden window or a page with no drawing callbacks must not
        // retain an obsolete document indefinitely.
        later(2) { [weak self] in self?.reveal() }
    }

    func reveal() {
        if let old = takePrevious() { retire(old) }
    }

    private func takePrevious() -> PageCanvas? {
        waiting.store(false, ordering: .relaxed)
        check?.cancel()
        check = nil
        painted.removeAll()
        defer { previous = nil }
        return previous
    }

    private func retire(_ canvas: PageCanvas) {
        canvas.removeFromSuperview()
        // AppKit can keep a detached view alive. Release the manuscript now.
        canvas.document = nil
    }

    override func drawPagePost(_ page: PDFPage, to context: CGContext) {
        super.drawPagePost(page, to: context)
        // PDFKit draws tiles off the main thread. Only pass back their
        // geometry, and stop posting work once this canvas is visible.
        guard waiting.load(ordering: .relaxed) else { return }
        let id = ObjectIdentifier(page), tile = context.boundingBoxOfClipPath
        DispatchQueue.main.async { [weak self] in
            guard let self, self.previous != nil else { return }
            self.painted[id, default: []].append(tile)
            self.check?.cancel()
            // Coalesce the tiles and let Core Animation commit their pixels.
            // Recheck the live viewport because SyncTeX can move it after layout.
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.hasVisibleTiles else { return }
                self.reveal()
            }
            self.check = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.034, execute: work)
        }
    }

    private var hasVisibleTiles: Bool {
        guard let clip = documentView?.enclosingScrollView?.contentView else { return false }
        let scope = convert(clip.bounds, from: clip).intersection(visibleRect)
        var visible = false
        for page in visiblePages {
            let box = convert(scope, to: page).intersection(page.bounds(for: displayBox))
            guard !box.isEmpty else { continue }
            visible = true
            guard let tiles = painted[ObjectIdentifier(page)] else { return false }
            // A union of bounding boxes would count the unpainted gaps
            // between diagonal tiles. Subtract only the actual painted area.
            var missing = CGPath(rect: box, transform: nil)
            for tile in tiles {
                missing = missing.subtracting(CGPath(rect: tile, transform: nil))
                if missing.isEmpty { break }
            }
            if !missing.isEmpty { return false }
        }
        return visible
    }
}
