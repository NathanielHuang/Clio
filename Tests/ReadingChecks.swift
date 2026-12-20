import AppKit
import PDFKit

func readingChecks(_ r: Reader, done: @escaping () -> Void) {
    r.setNavigator(true)
    r.layoutSubtreeIfNeeded()
    let tables =
        r.nav?.subviews.compactMap { $0 as? NSScrollView }.compactMap { $0.documentView as? NSTableView } ?? []
    let outline = tables.compactMap { $0 as? NSOutlineView }.first
    test(
        r.navigatorVisible && outline?.numberOfRows == 3 && r.pdf.bounds.width > 380,
        "sidebar displays all chapters and leaves room for reading")
    let initialSidebar = r.nav?.frame.width ?? 0
    r.stage.resizeSidebar(to: 290)
    r.layoutSubtreeIfNeeded()
    test(
        r.nav?.resizeHandle.cursor === NSCursor.resizeLeftRight
            && (r.nav?.frame.width ?? 0) > initialSidebar,
        "PDF sidebar resizes with horizontal cursor")
    r.stage.preferredSidebarWidth = nil
    r.stage.place()
    r.layoutSubtreeIfNeeded()
    if let document = r.current, let page = document.page(at: 1),
        let link = page.annotations.first(where: { $0.type == "Link" }), let dest = link.destination,
        let target = dest.page
    {
        let region = ReadingReference.region(
            on: target, at: dest.point, link: page.selection(for: link.bounds)?.string ?? "")
        test(
            region.rect.contains(CGPoint(x: 233, y: 345)) && region.rect.contains(CGPoint(x: 233, y: 251)),
            "reference includes both the figure and its caption")
    } else {
        test(false, "reference title")
    }
    later(0.14) {
        test(outline?.selectedRow == 1, "sidebar follows current chapter")
        if let outline {
            outline.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            _ = outline.sendAction(outline.action, to: outline.target)
        }
        later(0.12) {
            test(r.number == 2 && r.canGoBack, "chapter action reaches page 3")
            r.goBack()
            later(0.12) {
                test(r.number == 1 && r.canGoForward, "back returns to page 2")
                r.toggleThumbs()
                r.layoutSubtreeIfNeeded()
                test(!r.thumbs.isHidden && r.thumbs.pdfView === r.pdf, "page strip opens in same sidebar")
                r.setNavigator(false)
                r.find()
                r.finder.stringValue = "圆柱"
                r.search()
                func results(_ tries: Int) {
                    if r.searching, tries > 0 {
                        later(0.05) { results(tries - 1) }
                        return
                    }
                    let count = r.findHits.count
                    test(count >= 4 && r.hitIndex == 0 && !r.findBar.isHidden, "asynchronous PDF search")
                    test(
                        r.bounds.width < 730 || (r.showsResults && tables.last?.numberOfRows == count),
                        "one result row per match")
                    r.nextHit(1)
                    test(
                        r.hitIndex == 1 && r.pdf.currentSelection?.string == "圆柱",
                        "next match selected on the page")
                    r.finder.stringValue = ""
                    r.hideSearch()
                    r.setNavigator(false)
                    r.layoutSubtreeIfNeeded()
                    later(0.12) {
                        r.go(1)
                        r.pdf.clearSelection()
                        later(0.12) { done() }
                    }
                }
                later(0.1) { results(20) }
            }
        }
    }
}
