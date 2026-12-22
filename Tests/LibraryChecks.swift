import AppKit

@MainActor func checkLibrary(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    let defaults = UserDefaults.standard
    let keys = ["clioRecent", "clioRecentDates", "clioLibraryList", "clioSeededExamples"]
    let previous = keys.map { defaults.object(forKey: $0) }
    let frame = desk.window.frame
    let pdf = desk.examples.appendingPathComponent("圆柱绕流.pdf")
    let tex = desk.examples.appendingPathComponent("圆柱绕流.tex")
    let md = desk.examples.appendingPathComponent("阅读笔记.md")
    let longName = qa.deletingLastPathComponent().appendingPathComponent(
        "LibraryChecks/非定常流动的试验记录及后续分析方法与修订计划-2026-12-16.md")
    try! fm.createDirectory(at: longName.folder, withIntermediateDirectories: true)
    try! Data(contentsOf: md).write(to: longName, options: .atomic)
    for key in keys { defaults.removeObject(forKey: key) }
    desk.layout()
    guard let home = desk.split.arrangedSubviews.first as? LibraryView else {
        trace("Expected the library at startup, found \(desk.tabs.count) open tab(s)")
        exit(8)
    }
    test(
        home.subviews.compactMap({ $0 as? NSImageView }).count == 1,
        "homepage displays wordmark without app logo icon")
    test(
        NSApp.helpMenu?.items.isEmpty == true,
        "help menu has no concrete tutorial or sample entries")
    let picker = home.subviews.compactMap { $0 as? NSSegmentedControl }.first!
    let scroll = home.subviews.compactMap { $0 as? NSScrollView }.first!
    func items() -> [NSButton] {
        scroll.documentView!.subviews.compactMap { $0 as? NSButton }.filter { !($0 is CloseButton) }
    }
    func removals() -> [CloseButton] { scroll.documentView!.subviews.compactMap { $0 as? CloseButton } }
    func resize(_ width: CGFloat, _ height: CGFloat) {
        desk.window.setContentSize(NSSize(width: width, height: height))
        desk.root.layoutSubtreeIfNeeded()
    }
    func choose(_ index: Int) {
        picker.selectedSegment = index
        picker.sendAction(picker.action, to: picker.target)
        home.layoutSubtreeIfNeeded()
    }
    func capture(_ name: String) {
        guard let rep = home.bitmapImageRepForCachingDisplay(in: home.bounds) else { return }
        home.cacheDisplay(in: home.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(
            to: qa.appendingPathComponent(name + ".png"))
        if name.hasPrefix("gallery") {
            let swatches = [0.02, 0.5, 0.98].flatMap { y in
                [0.02, 0.98].compactMap { x -> NSColor? in
                    rep.colorAt(x: Int(x * Double(rep.pixelsWide)), y: Int(y * Double(rep.pixelsHigh)))?
                        .usingColorSpace(.sRGB)
                }
            }
            let muted = swatches.allSatisfy { c in
                let rgb = [c.redComponent, c.greenComponent, c.blueComponent]
                return rgb.max()! - rgb.min()! < 0.022
            }
            let tones = swatches.map { ($0.redComponent + $0.greenComponent + $0.blueComponent) / 3 }
            let range = (tones.max() ?? 0) - (tones.min() ?? 0)
            test(
                swatches.count == 6 && muted && (0.025...0.085).contains(range),
                "\(name) keeps a neutral background with a gentle falloff")
        }
    }
    resize(1024, 570)
    test(
        picker.selectedSegment == 0 && items().map(\.title) == [pdf.name, tex.name, md.name]
            && desk.recent == [pdf, tex, md] && removals().count == 3,
        "bundled documents share the recent history and all have remove buttons")
    let group = DispatchGroup()
    var rendered = [Data?](repeating: nil, count: 5)
    for (i, pair) in [(pdf, 0), (pdf, 1), (tex, 0), (md, 0), (qa.appendingPathComponent("missing.pdf"), 0)]
        .enumerated()
    {
        group.enter()
        _ = LibraryPreview.request(pair.0, page: pair.1) { image in
            rendered[i] = image?.tiffRepresentation
            group.leave()
        }
    }
    group.notify(queue: .main) {
        test(
            rendered[0] != nil && rendered[1] != nil && rendered[0] != rendered[1],
            "PDF covers respect the last read page")
        test(rendered[2] == rendered[0], "bundled TeX uses its current PDF preview")
        test(
            rendered[3] != nil && rendered[4] == nil, "Markdown generates a preview and missing files fall back"
        )
        home.appearance = NSAppearance(named: .aqua)
        capture("gallery")
        resize(1800, 540)
        capture("gallery-wide")
        let wordmark = home.subviews.compactMap { $0 as? NSImageView }.first {
            $0.accessibilityLabel() == "Clio"
        }
        let lightMark = wordmark?.image
        home.appearance = NSAppearance(named: .darkAqua)
        resize(720, 470)
        test(
            items().allSatisfy { scroll.documentVisibleRect.contains($0.frame) },
            "three covers fit at minimum size")
        capture("gallery-dark")
        test(
            lightMark != nil && wordmark?.image != nil && lightMark !== wordmark?.image,
            "the labeled Clio wordmark switches artwork with the home appearance")
        choose(1)
        let list = items()
        test(
            defaults.bool(forKey: "clioLibraryList") && list.count >= 2
                && list[1].frame.minY >= list[0].frame.maxY,
            "list mode stacks thumbnails and remembers the choice")
        home.appearance = NSAppearance(named: .aqua)
        capture("list")
        let stored = [
            "example:" + tex.name, "example:" + md.name, tex.path, "example:" + tex.name, "example:" + pdf.name,
        ]
        defaults.set(stored, forKey: "clioRecent")
        test(
            desk.recent.map(\.path) == [tex.path, md.path, pdf.path],
            "old duplicate examples collapse, newest first")
        desk.remember(URL(fileURLWithPath: tex.path))
        desk.remember(tex.normalized)
        desk.remember(pdf.normalized)
        test(
            defaults.stringArray(forKey: "clioRecent")?.count == 3,
            "file URLs with different bases persist once")
        let other = longName.folder.appendingPathComponent(tex.name)
        desk.remember(other)
        test(
            desk.recent.count == 4 && desk.recent.map(\.path).contains(tex.path),
            "same file name in a different directory stays separate")
        desk.forget(other)
        let bundled = Bundle.main.resourceURL!.appendingPathComponent("Examples").appendingPathComponent(tex.name)
        test(
            desk.example(bundled) && desk.example(bundled.normalized) && !desk.example(other)
                && FileSafety.isBundled(bundled) && FileSafety.isBundled(bundled.normalized),
            "raw and resolved bundle paths identify the same sample and exclude namesakes")
        desk.remember(longName)
        desk.remember(md)
        home.reloadRows()
        home.layoutSubtreeIfNeeded()
        test(
            items().map(\.title) == [md.name, longName.name, pdf.name, tex.name],
            "reopening a sample moves it to the top of the same list")
        for _ in 0..<4 {
            removals().first?.performClick(nil)
            home.layoutSubtreeIfNeeded()
        }
        home.reloadRows()
        test(
            desk.recent.isEmpty && items().isEmpty && desk.tabs.isEmpty
                && [pdf, tex, md, longName].allSatisfy { fm.fileExists(atPath: $0.path) },
            "clearing all records keeps the originals and does not reseed the examples")
        let sectionLabel = home.subviews.compactMap { $0 as? NSTextField }.first {
            $0.stringValue == "最近打开"
        }
        resize(1200, 760)
        home.layoutSubtreeIfNeeded()
        let emptyWordmark = wordmark?.frame ?? .zero
        let emptyPicker = picker.frame
        let emptySection = sectionLabel?.frame ?? .zero
        for count in 1...2 {
            desk.remember(longName.folder.appendingPathComponent("notes-\(count).md"))
            home.reloadRows()
            choose(0)
            let strip = items().reduce(CGRect.null) { $0.union($1.frame) }
            test(
                items().count == count && abs(strip.midX - scroll.documentVisibleRect.midX) < 1,
                "center gallery with \(count) recent documents")
        }
        let twoWordmark = wordmark?.frame ?? .zero
        let twoPicker = picker.frame
        let twoSection = sectionLabel?.frame ?? .zero
        for i in 1...23 { desk.remember(longName.folder.appendingPathComponent("notes-\(i).md")) }
        desk.remember(longName)
        desk.remember(longName)
        home.reloadRows()
        choose(0)
        let fullWordmark = wordmark?.frame ?? .zero
        let fullPicker = picker.frame
        let fullSection = sectionLabel?.frame ?? .zero
        test(
            (60...110).contains(emptyWordmark.minY)
                && emptyWordmark == twoWordmark && twoWordmark == fullWordmark
                && emptyPicker == twoPicker && twoPicker == fullPicker
                && emptySection == twoSection && twoSection == fullSection,
            "homepage header stays fixed in upper-middle across 0, 2, and 20 recent documents")
        test(
            items().count == 20 && items().first?.title == longName.name && desk.recentDates.count == 20,
            "history and timestamps stay deduplicated and bounded")
        let last = items().last!
        last.scrollToVisible(last.bounds)
        test(scroll.documentVisibleRect.intersects(last.frame), "last document is reachable by scrolling")
        items().first!.scrollToVisible(items().first!.bounds)
        capture("history")
        desk.find()
        test(
            !desk.canFind && !home.subviews.contains(where: { $0 is NSSearchField })
                && items().count == 20 && items().allSatisfy { !$0.isHidden }
                && removals().count == 20,
            "all recent items stay available with no home search field or Find command")
        removals().first?.performClick(nil)
        test(
            desk.recentDates[longName.path] == nil && items().count == 19
                && fm.fileExists(atPath: longName.path),
            "removing a recent item clears its date and leaves its file alone")
        home.layoutSubtreeIfNeeded()
        items().last?.scrollToVisible(last.bounds)
        removals().last?.performClick(nil)
        home.layoutSubtreeIfNeeded()
        test(
            items().count == 18 && scroll.documentVisibleRect.minY > 0,
            "removing a lower record keeps the current scroll position")
        for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) }
        desk.window.setFrame(frame, display: false)
        desk.layout()
        @MainActor func tabButtons() -> [CloseButton] {
            desk.root.layoutSubtreeIfNeeded()
            return desk.header.first.subviews.flatMap { $0.subviews }.compactMap { $0 as? CloseButton }
        }
        let menuItems = NSApp.mainMenu?.items ?? []
        test(
            menuItems.count >= 3 && menuItems[0].submenu?.title == "Clio"
                && menuItems[1].submenu?.title == "主页" && menuItems[2].submenu?.title == "文件",
            "main menu places 主页 between Clio and 文件")
        desk.add()
        desk.add("tex")
        test(desk.canFind, "Find stays available for open documents")
        let selected = desk.active
        let docLights = desk.window.standardWindowButton(.closeButton)?.frame
        desk.toggleHome()
        let visitedHome = desk.split.arrangedSubviews.first as? LibraryView
        let resumeButton = visitedHome?.subviews.compactMap { $0 as? NSButton }.first {
            $0.title == "返回阅读"
        }
        test(
            desk.showingHome && desk.tabs.count == 2 && visitedHome != nil && desk.header.isHidden
                && !desk.canFind && resumeButton?.isHidden == false,
            "Home preserves open tabs and shows 返回阅读")
        test(
            menuItems[1].submenu?.title == "返回",
            "menu bar item switches from 主页 to 返回 on Home with open tabs")
        test(
            docLights != nil && desk.window.standardWindowButton(.closeButton)?.frame == docLights,
            "window control buttons stay aligned when switching to Home")
        resumeButton?.performClick(nil)
        test(
            !desk.showingHome && desk.tabs.count == 2 && !desk.header.isHidden && desk.canFind
                && desk.active === selected && menuItems[1].submenu?.title == "主页",
            "返回阅读 restores the active reading session and menu title")
        desk.toggleHome()
        test(desk.showingHome && menuItems[1].submenu?.title == "返回", "toggleHome enters Home from open documents")
        desk.toggleHome()
        test(!desk.showingHome && desk.active === selected && menuItems[1].submenu?.title == "主页", "toggleHome returns to reading from Home")
        desk.showHome()
        if let file = menuItems[2].submenu, let i = file.items.firstIndex(where: { $0.keyEquivalent == "w" }) {
            test(file.items[i].title == "关闭主页", "Command-W labels the visible Home action")
            file.performActionForItem(at: i)
            test(
                !desk.showingHome && desk.window.isVisible && desk.readingDocument === selected
                    && desk.tabs.count == 2 && file.items[i].title == "关闭文档",
                "Command-W leaves Home without closing any tabs")
        } else { test(false, "Command-W menu item") }
        if let source = desk.newWorkspaceWindow?() {
            source.add("txt")
            let incoming = source.active!, target = desk.group(of: selected)
            desk.showHome()
            let point = CGPoint(x: desk.root.bounds.maxX - 3, y: desk.root.bounds.midY)
            let hit = desk.dropTarget(at: point, moving: incoming)
            test(
                hit?.group === target && hit?.side == nil && hit?.index == nil
                    && desk.receive(incoming, in: hit?.group) && !desk.showingHome
                    && desk.readingDocument === incoming && incoming.body.superview === desk.split
                    && !source.window.isVisible && desk.tabs.count == 3 && desk.groups.count == 1,
                "cross-window tab drop on Home reveals the tab without splitting hidden panes")
            incoming.desk?.close(incoming)
            desk.activate(selected!)
        } else { test(false, "create window for Home tab drop") }
        desk.toggleHome()
        desk.activate(desk.tabs[0])
        test(!desk.showingHome && desk.active === desk.tabs[0], "activating a tab exits Home")
        desk.activate(selected!)
        test(tabButtons().count == 2, "both active and background tabs have close buttons")
        tabButtons().first?.performClick(nil)
        test(desk.tabs.count == 1 && desk.active === selected, "closing a background tab keeps the active one")
        tabButtons().first?.performClick(nil)
        let emptyHome = desk.split.arrangedSubviews.first as? LibraryView
        let emptyResume = emptyHome?.subviews.compactMap { $0 as? NSButton }.first {
            $0.title == "返回阅读"
        }
        test(
            desk.tabs.isEmpty && emptyHome != nil && emptyResume?.isHidden == true
                && menuItems[1].submenu?.title == "主页"
                && docLights != nil && desk.window.standardWindowButton(.closeButton)?.frame == docLights,
            "last tab closes to home without 返回阅读, restores 主页, and keeps window buttons aligned")
        done()
    }
}
