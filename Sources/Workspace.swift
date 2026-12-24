import AppKit
import PDFKit

struct ReadingState: Codable {
    let position: ReadingPosition
    let layout: Int, fitting: String, factor: CGFloat
    init?(_ r: Reader) {
        guard let pos = ReadingPosition(r) else { return nil }
        position = pos
        layout = r.pdf.displayMode.rawValue
        fitting = r.fitting
        factor = r.pdf.scaleFactor
    }
    func restore(_ r: Reader) {
        guard let mode = PDFDisplayMode(rawValue: layout), factor.isFinite, factor > 0 else { return }
        r.trail.silent {
            r.setPageLayout(mode)
            if fitting == "manual" { r.zoom(factor, absolute: true) } else { r.fit(fitting) }
            position.restore(in: r)
        }
    }
}

extension Desk {
    var canLink: Bool { groups.count == 2 && left?.reader != nil && right?.reader != nil }
    func toggleLinked() {
        guard canLink else { return }
        linkedPDF.toggle()
        if linkedPDF, let r = active?.reader { syncView(from: r) }
        toolbar()
    }
    func syncView(from r: Reader) {
        guard linkedPDF, desktopFill == nil, !syncingViews, !arranging, r === active?.reader, canLink,
            let other = (r === left?.reader ? right : left)?.reader, r !== other,
            let count = other.current?.pageCount, count > 0
        else { return }
        syncingViews = true
        defer { syncingViews = false }
        let continuous: [PDFDisplayMode] = [.singlePageContinuous, .twoUpContinuous]
        if continuous.contains(r.pdf.displayMode), continuous.contains(other.pdf.displayMode),
            let viewport = r.viewport, viewport.ratio < 1
        {
            other.scrollPreview(to: viewport.progress)
        } else if other.number != min(r.number, count - 1) {
            other.go(min(r.number, count - 1))
        }
    }
    func cycle(_ direction: Int) {
        guard !showingHome, let active, !tabs.isEmpty else { return }
        let order = focusedTabs.count > 1 ? focusedTabs : visible
        guard let i = order.firstIndex(where: { $0 === active }) else { return }
        activate(order[(i + order.count + direction) % order.count])
    }
}

extension Reader {
    var bookmarkedPages: [Int] { bookmarks.keys.sorted() }
    func toggleBookmark() {
        let page = number
        if bookmarks[page] != nil {
            bookmarks[page] = nil
        } else {
            let first = visiblePage?.string?.split(whereSeparator: \.isNewline).first?.prefix(72)
            bookmarks[page] = first.map(String.init) ?? "第\(page+1)页"
        }
        persistBookmarks()
        if nav?.mode == .bookmarks { nav?.show(.bookmarks) }
        refresh?()
    }
    func removeBookmark(at page: Int) {
        guard bookmarks[page] != nil else { return }
        bookmarks[page] = nil
        persistBookmarks()
        if nav?.mode == .bookmarks { nav?.show(.bookmarks) }
        refresh?()
    }
    func persistBookmarks() {
        guard !dirty, let d = owner, !d.sample, let path = d.file?.path else { return }
        let key = "marks:" + path
        if bookmarks.isEmpty { UserDefaults.standard.removeObject(forKey: key) }
        else if let data = try? JSONEncoder().encode(bookmarks) { UserDefaults.standard.set(data, forKey: key) }
    }
    func restoreState(_ url: URL, skipReading: Bool = false) {
        let db = UserDefaults.standard
        if let data = db.data(forKey: "groups:" + url.path),
            let grouped = try? JSONDecoder().decode([[ObjectStamp]].self, from: data)
        {
            groups = grouped
        }
        if let data = db.data(forKey: "marks:" + url.path),
            let marks = try? JSONDecoder().decode([Int: String].self, from: data)
        {
            bookmarks = marks.filter { $0.key >= 0 && $0.key < (current?.pageCount ?? 0) }
        }
        guard !skipReading, let data = db.data(forKey: "reading:" + url.path),
            let state = try? JSONDecoder().decode(ReadingState.self, from: data)
        else { return }
        let id = refreshID
        DispatchQueue.main.async { [weak self] in
            guard let self, id == self.refreshID else { return }
            state.restore(self)
        }
    }
    func turn(_ direction: Int) {
        let spread = pdf.displayMode == .twoUp || pdf.displayMode == .twoUpContinuous
        let last = max(0, (current?.pageCount ?? 1) - 1)
        let target = number + direction * (spread ? 2 : 1)
        go(max(0, min(last, target)))
    }
}
