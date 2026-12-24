import AppKit
import PDFKit

func readingChecks(_ r: Reader, done: @escaping () -> Void) {
    var hits = HoverLinks()
    let page = PDFPage()
    let old = PDFAnnotation(bounds: CGRect(x: 10, y: 90, width: 100, height: 90), forType: .link, withProperties: nil)
    let top = PDFAnnotation(bounds: CGRect(x: 20, y: 120, width: 75, height: 40), forType: .link, withProperties: nil)
    page.addAnnotation(old)
    page.addAnnotation(top)
    page.addAnnotation(PDFAnnotation(bounds: top.bounds, forType: .square, withProperties: nil))
    let point = CGPoint(x: 30, y: 129)
    test(hits.link(at: point, on: page) === top
        && hits.link(at: CGPoint(x: 11, y: 170), on: page) === old
        && hits.link(at: point, on: PDFPage()) == nil, "hover preserves overlapping link order and resets on page change")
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
                        later(0.12) { checkSidebarMotion(r, done: done) }
                    }
                }
                later(0.1) { results(20) }
            }
        }
    }
}

// Use the regular three-page sample at a width where the sidebar changes
// whole-page zoom. Inspect the model immediately and again past resize debounce.
private func checkSidebarMotion(_ r: Reader, done: @escaping () -> Void) {
    guard let window = r.window, let document = r.current, let saved = ReadingState(r) else {
        test(false, "sidebar motion fixture")
        return done()
    }
    let frame = window.frame
    let minSize = window.minSize
    func resize(_ width: CGFloat) {
        window.setContentSize(CGSize(width: width, height: 790))
        window.contentView?.layoutSubtreeIfNeeded()
    }
    func sheet(_ page: Int) -> CGRect {
        guard let p = document.page(at: page) else { return .zero }
        return r.stage.convert(r.pdf.convert(p.bounds(for: r.pdf.displayBox), from: p), from: r.pdf)
    }
    func same(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.midX - b.midX) < 1 && abs(a.midY - b.midY) < 1 && abs(a.width - b.width) < 1
    }
    func details(_ expected: CGRect) -> String {
        let actual = sheet(1)
        guard !same(expected, actual) else { return "" }
        return " (expected \(expected), got \(actual), page \(r.number), scale \(r.pdf.scaleFactor), resize \(r.resizeTask != nil), bounds \(r.pdf.bounds))"
    }
    resize(720)
    r.fit("page")
    r.trail.silent { r.go(1) }
    let history = (r.trail.back.count, r.trail.forward.count)
    let original = sheet(1)
    let key = "Clio.sidebar"
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    r.setNavigator(true, mode: .chapters)
    let docked = sheet(1)
    let slide = r.nav?.layer?.animation(forKey: key)
    let paper = r.pdf.documentView?.layer?.animation(forKey: key)
    test(
        docked.width < original.width && r.resizeTask == nil && r.number == 1
            && abs((r.fitScale(for: "page") ?? 0) - r.pdf.scaleFactor) < 0.001,
        "whole-page sidebar fits the final viewport immediately")
    test(
        reduced ? slide == nil && paper == nil
            : slide != nil && paper != nil && slide?.duration == paper?.duration && (slide?.duration ?? 1) < 0.3,
        "paper and sidebar share one brief transition respecting Reduce Motion")
    later(0.09) {
        test(same(docked, sheet(1)), "no second jump after the resize debounce" + details(docked))
        r.setNavigator(false)
        r.setNavigator(true)
        r.setNavigator(false)
        later(0.36) {
            test(
                !r.navigatorVisible && same(original, sheet(1)) && r.number == 1
                    && history == (r.trail.back.count, r.trail.forward.count)
                    && r.pdf.documentView?.layer?.animation(forKey: key) == nil
                    && r.clip?.layer?.masksToBounds == true,
                "quick reversals restore clipping, page position and navigation history" + details(original))
            func roundTrip(_ page: Int, _ name: String) {
                r.trail.silent { r.go(page) }
                let before = sheet(page)
                r.setNavigator(true, animated: false)
                let stable = r.resizeTask == nil && r.nav?.layer?.animation(forKey: key) == nil
                r.setNavigator(false, animated: false)
                test(stable && same(before, sheet(page)), "sidebar round trip preserves \(name)")
            }
            roundTrip(0, "the first page")
            roundTrip(document.pageCount - 1, "the last page")
            r.setPageLayout(.twoUpContinuous)
            roundTrip(1, "a two-page spread")
            r.setPageLayout(.singlePageContinuous)
            r.fit("width")
            roundTrip(1, "fit width")
            r.zoom(2.1, absolute: true)
            roundTrip(1, "manual zoom")
            window.minSize = NSSize(width: min(minSize.width, 590), height: minSize.height)
            resize(590)
            let narrow = sheet(1)
            r.setNavigator(true)
            test(
                r.stage.railFloats && same(narrow, sheet(1)) && r.pdf.documentView?.layer?.animation(forKey: key) == nil,
                "a floating sidebar never moves the paper")
            r.setNavigator(false, animated: false)
            window.minSize = minSize
            window.setFrame(frame, display: false)
            window.contentView?.layoutSubtreeIfNeeded()
            saved.restore(r)
            later(0.12) { done() }
        }
    }
}
