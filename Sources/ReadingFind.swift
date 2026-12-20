import AppKit
import PDFKit

/// PDFKit sends incremental matches on the main run loop. Batch list and
/// highlight updates; never block typing on a full-document synchronous scan.
final class ReadingFind: NSObject, PDFDocumentDelegate {
    weak var reader: Reader?
    weak var document: PDFDocument?
    var caseSensitive = false
    private var pending: DispatchWorkItem?
    private var flush: DispatchWorkItem?
    private var highlightRange = 0..<0
    private(set) var query = ""
    private(set) var running = false

    func stop() {
        pending?.cancel()
        pending = nil
        flush?.cancel()
        flush = nil
        running = false
        highlightRange = 0..<0
        if let d = document {
            if d.isFinding { d.cancelFindString() }
        }
        document = nil
        query = ""
    }

    func schedule(immediate: Bool = false) {
        stop()
        guard let r = reader, let doc = r.current, !r.findBar.isHidden else { return }
        query = r.finder.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        r.findHits.removeAll()
        r.hitIndex = -1
        r.pdf.highlightedSelections = []
        r.clearPDFSelection()
        running = !query.isEmpty
        r.updateResults()
        guard running else { return }
        document = doc
        let task = DispatchWorkItem { [weak self] in self?.begin() }
        pending = task
        DispatchQueue.main.asyncAfter(deadline: .now() + (immediate ? 0 : 0.16), execute: task)
    }

    private func begin() {
        guard running, !query.isEmpty, let d = document else { return }
        if d.isFinding {
            let task = DispatchWorkItem { [weak self] in self?.begin() }
            pending = task
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04, execute: task)
            return
        }
        pending = nil
        d.beginFindString(query, withOptions: caseSensitive ? [] : [.caseInsensitive, .diacriticInsensitive])
    }

    func didMatchString(_ instance: PDFSelection) {
        guard running, let r = reader, instance.pages.first?.document === document else { return }
        r.findHits.append(instance)
        guard flush == nil else { return }
        let task = DispatchWorkItem { [weak self] in self?.publish() }
        flush = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: task)
    }

    func documentDidEndDocumentFind(_ notification: Notification) {
        guard let d = document, (notification.object as? PDFDocument) === d else { return }
        running = false
        flush?.cancel()
        publish()
    }

    private func publish() {
        flush = nil
        guard let r = reader, r.current === document else { return }
        syncHighlights()
        r.updateResults()
        if !r.findHits.isEmpty, r.hitIndex < 0 { r.chooseHit(0) }
    }
    func syncHighlights() {
        guard let r = reader, r.current === document else { return }
        let total = r.findHits.count
        let limit = 350
        let range: Range<Int>
        if total <= limit {
            range = 0..<total
        } else {
            let center = max(0, r.hitIndex)
            let start = max(0, min(total - limit, center - limit / 2))
            range = start..<(start + limit)
        }
        if range != highlightRange || (r.pdf.highlightedSelections?.count ?? 0) != range.count {
            highlightRange = range
            r.pdf.highlightedSelections = Array(r.findHits[range])
        }
    }
}

extension Reader {
    func configureSearch() {
        findState.reader = self
        findBar.high(39)
        findBar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        findBar.spacing = 3
        finder.placeholderString = "搜索文档"
        finder.target = self
        finder.action = #selector(search)
        finder.delegate = self
        finder.sendsWholeSearchString = true
        finder.setAccessibilityLabel("搜索文档")
        finder.setContentCompressionResistancePriority(.init(305), for: .horizontal)
        finder.widthAnchor.constraint(lessThanOrEqualToConstant: 390).isActive = true
        let ideal = finder.widthAnchor.constraint(equalToConstant: 390)
        ideal.priority = .init(270)
        ideal.isActive = true
        indicator.font = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        previousHit.handler = { [weak self] in self?.nextHit(-1) }
        followingHit.handler = { [weak self] in self?.nextHit(1) }
        previousHit.isEnabled = false
        followingHit.isEnabled = false
        resultList.handler = { [weak self] in
            guard let self else { return }
            self.searchOwnsSidebar = true
            self.setNavigator(!self.showsResults, mode: .results)
        }
        let close = Tool("xmark", "", "关闭搜索  Esc") { [weak self] in self?.hideSearch() }
        close.image = systemIcon("xmark", 12)
        let matchCase = Tool("", "Aa", "区分大小写") {}
        matchCase.handler = { [weak self, weak matchCase] in
            guard let self else { return }
            self.findState.caseSensitive.toggle()
            matchCase?.chosen = self.findState.caseSensitive
            self.findState.schedule(immediate: true)
        }
        findBar.replace([finder, matchCase, indicator, previousHit, followingHit, resultList, spacer(), close])
        findBar.isHidden = true
    }

    func find() {
        guard commitInlineIfNeeded() else { return }
        userFocused?()
        if findBar.isHidden {
            endHover()
            floatBar.isHidden = true
            restoreNavigation = navigatorVisible
            searchOwnsSidebar = bounds.width >= 730
            findBar.isHidden = false
            if searchOwnsSidebar { setNavigator(true, mode: .results) }
            if !finder.stringValue.isEmpty { findState.schedule(immediate: true) }
        }
        window?.makeFirstResponder(finder)
        finder.selectText(nil)
    }

    func hideSearch() {
        guard !findBar.isHidden else { return }
        findState.stop()
        pdf.highlightedSelections = []
        clearPDFSelection()
        findHits.removeAll()
        hitIndex = -1
        indicator.stringValue = ""
        findBar.isHidden = true
        if searchOwnsSidebar { setNavigator(restoreNavigation) }
        searchOwnsSidebar = false
        window?.makeFirstResponder(pdf)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === finder,
            (finder.currentEditor() as? NSTextView)?.hasMarkedText() != true
        else { return }
        findState.schedule()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === finder else { return false }
        switch selector {
        case #selector(NSResponder.cancelOperation(_:)):
            hideSearch()
            return true
        case #selector(NSResponder.insertNewline(_:)):
            search()
            return true
        default: return false
        }
    }

    @objc func search() {
        let text = finder.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || findState.query != text {
            findState.schedule(immediate: true)
        } else if !findHits.isEmpty {
            nextHit(NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1)
        }
    }

    func updateResults(reload: Bool = true) {
        let count = findHits.count
        previousHit.isEnabled = count > 0
        followingHit.isEnabled = count > 0
        if count > 0 {
            indicator.stringValue = " \(max(1,hitIndex+1))/\(count)"
        } else if searching {
            indicator.stringValue = " 搜索中"
        } else {
            indicator.stringValue = findState.query.isEmpty ? "" : " 无结果"
        }
        if showsResults { nav?.showResults(reload) }
    }

    func chooseHit(_ i: Int) {
        guard findHits.indices.contains(i) else { return }
        hitIndex = i
        if findHits.count > 350 { findState.syncHighlights() }
        let sel = findHits[i]
        if findHits.count > 350 {
            pdf.highlightedSelections = Array(findHits[max(0, i - 160)..<min(findHits.count, i + 190)])
        }
        if let p = sel.pages.first {
            scrollTo(page: p, rect: sel.bounds(for: p), flash: true, recordTrail: true)
        } else {
            pdf.go(to: sel)
        }
        pdf.setCurrentSelection(sel, animate: false)
        lastSelectionPages = sel.pages
        updateResults(reload: false)
    }

    func nextHit(_ direction: Int) {
        if findBar.isHidden {
            find()
            return
        }
        let count = findHits.count
        guard count > 0 else { return }
        chooseHit((hitIndex + direction + count) % count)
    }
}
