import AppKit

// Drive key-window changes independently of the user switching applications
// during the two timed holds. This window never comes to the foreground.
private final class RecentTestWindow: NSWindow {
    var focused = true {
        didSet {
            if !focused {
                NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: self)
            }
        }
    }
    override var isKeyWindow: Bool { focused }
}

@MainActor func checkRecentGestures(_ desk: Desk, _ qa: URL, then done: @escaping () -> Void) {
    let keys = ["clioRecent", "clioRecentDates", "clioLibraryList", "clioSeededExamples"]
    let defaults = UserDefaults.standard
    let saved = keys.map { defaults.object(forKey: $0) }
    for key in keys { defaults.removeObject(forKey: key) }
    desk.layout()
    guard let home = desk.split.arrangedSubviews.first as? LibraryView else {
        trace("Expected to return to the library after closing the last tab")
        exit(8)
    }
    let window = RecentTestWindow(
        contentRect: CGRect(x: 0, y: 0, width: 1024, height: 570), styleMask: .borderless,
        backing: .buffered, defer: false)
    home.removeFromSuperview()
    window.contentView = home
    home.appearance = NSAppearance(named: .aqua)
    func find<T: NSView>(_ type: T.Type) -> T { home.subviews.compactMap { $0 as? T }.first! }
    let heading = find(RecentHeading.self)
    let undo = home.subviews.compactMap { $0 as? Tool }.first { $0.title == "撤销清空" }!
    let scroll = find(NSScrollView.self)
    let mist = find(PaperMist.self)
    let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    func buttons() -> [CloseButton] {
        scroll.documentView!.subviews.compactMap { $0 as? CloseButton }
    }
    func mouse(_ type: NSEvent.EventType, outside: Bool = false) {
        let point = NSPoint(x: heading.bounds.midX + (outside ? 100 : 0), y: heading.bounds.midY)
        let event = NSEvent.mouseEvent(
            with: type, location: heading.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        // NSWindow drops events sent to an offscreen window. Route the initial
        // press through the view hierarchy, then track drags on that control.
        switch type {
        case .leftMouseDown:
            let target = home.hitTest(heading.convert(point, to: home.superview))
            guard target === heading else {
                test(false, "press hits the section title")
                return
            }
            target?.mouseDown(with: event)
        case .leftMouseDragged: heading.mouseDragged(with: event)
        case .leftMouseUp: heading.mouseUp(with: event)
        default: break
        }
    }
    func capture(_ name: String) {
        guard let image = home.bitmapImageRepForCachingDisplay(in: home.bounds) else { return }
        home.cacheDisplay(in: home.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(
            to: qa.appendingPathComponent(name + ".png"))
    }
    func at(_ seconds: TimeInterval, _ action: @escaping () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in action() }
        RunLoop.main.add(timer, forMode: .common)
    }
    func finish() {
        window.contentView = nil
        for (key, value) in zip(keys, saved) { defaults.set(value, forKey: key) }
        desk.layout()
        done()
    }
    home.layoutSubtreeIfNeeded()
    let samples = desk.recent
    test(samples.count == 3 && undo.isHidden, "no undo control until an actual clear")
    mouse(.leftMouseDown)
    test(
        reduced || heading.layer?.animation(forKey: "hold") != nil,
        "press reaches the title and starts feedback")
    mouse(.leftMouseUp)
    test(desk.recent == samples && heading.layer?.animation(forKey: "hold") == nil, "short press cancels")
    mouse(.leftMouseDown)
    mouse(.leftMouseDragged, outside: true)
    test(heading.layer?.animation(forKey: "hold") == nil, "drag outside the title cancels the hold")
    mouse(.leftMouseUp)
    mouse(.leftMouseDown)
    window.focused = false
    test(heading.layer?.animation(forKey: "hold") == nil, "leaving the window cancels the hold")
    mouse(.leftMouseUp)
    mouse(.leftMouseDown)
    test(heading.layer?.animation(forKey: "hold") == nil, "unfocused window does not start a hold")
    mouse(.leftMouseUp)
    window.focused = true
    later(0.35) {
        capture("Recent-ready")
        let lastTile = buttons()[2]
        let startingX = lastTile.frame.midX
        buttons()[1].performClick(nil)
        let effects = mist.layer?.sublayers?.first?.sublayers ?? []
        let paper = effects.first { $0.mask != nil } ?? effects.last
        test(
            !mist.isHidden && paper != nil && mist.hitTest(.zero) == nil
                && buttons().count == 2 && desk.recent == [samples[0], samples[2]] && undo.isHidden,
            "single removal creates a non-interactive snapshot and keeps the two neighbors")
        if !reduced {
            let frames =
                (paper?.mask?.animation(forKey: "dissolve") as? CAKeyframeAnimation)?.values as? [CGImage]
            let first = frames?.first?.dataProvider?.data as Data?
            let last = frames?.last?.dataProvider?.data as Data?
            test(
                first != nil && first != last && effects.count == 4,
                "paper has changing masks, separate ink, haze and fleck layers")
            let drift = effects.last?.sublayers?.first?.mask?.animation(forKey: "drift") as? CAKeyframeAnimation
            test(
                (drift?.duration ?? 0) > 1 && (drift?.values?.count ?? 0) >= 50,
                "ink particles have a full second of gradual motion")
            at(0.83) {
                test(
                    lastTile.frame.midX == startingX,
                    "neighbors wait for the receding page before closing a gap")
            }
            if ProcessInfo.processInfo.environment["CLIO_LIBRARY_CHECKS"] == "1"
                || ProcessInfo.processInfo.environment["CLIO_CHECK_GROUP"] == "library"
            {
                for ms in [100, 380, 590, 780, 980, 1140, 1340] {
                    at(Double(ms) / 1000) {
                        guard let container = window.contentView?.superview,
                            let layer = container.layer?.presentation(),
                            let bitmap = CGContext(
                                data: nil, width: Int(container.bounds.width),
                                height: Int(container.bounds.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
                        else { return }
                        if container.isFlipped {
                            bitmap.translateBy(x: 0, y: container.bounds.height)
                            bitmap.scaleBy(x: 1, y: -1)
                        }
                        layer.render(in: bitmap)
                        if let cg = bitmap.makeImage() {
                            let image = NSBitmapImageRep(cgImage: cg)
                            try? image.representation(using: .png, properties: [:])?.write(
                                to: qa.appendingPathComponent("Recent-ink-\(ms).png"))
                        }
                    }
                }
            }
        }
        let folder = qa.folder.appendingPathComponent("LibraryChecks")
        at(PaperMist.duration + 0.32) {
            test(reduced || startingX != lastTile.frame.midX, "survivors reach their centered layout")
            test(mist.layer?.sublayers?.isEmpty != false, "mist is discarded after settling")
            desk.remember(samples[1])
            for n in 1...14 { desk.remember(folder.appendingPathComponent("试验-\(n).md")) }
            home.reloadRows()
            home.layoutSubtreeIfNeeded()
            let wrapped = buttons()[3]
            let original = wrapped.frame
            buttons()[1].performClick(nil)
            home.layoutSubtreeIfNeeded()
            test(
                reduced || wrapped.frame == original,
                "multi-row gallery does not reshuffle while the paper disperses")
            if !reduced {
                at(PaperMist.reflowDelay + 0.1) {
                    let transition = wrapped.layer?.animation(forKey: "closeGap") as? CAKeyframeAnimation
                    test(
                        wrapped.frame.minY < original.minY && transition?.calculationMode == .discrete
                            && wrapped.layer?.animation(forKey: "opacity") != nil,
                        "card wrapping up a row fades across the gap without flying across its neighbors")
                }
            }
            at(PaperMist.duration + 0.28) { checkClear() }
        }
        @MainActor func checkClear() {
            let last = buttons().last { !$0.isHidden }!
            last.scrollToVisible(last.bounds)
            let position = scroll.documentVisibleRect.origin
            let all = desk.recent
            let dates = desk.recentDates
            let visible = buttons().filter { !$0.isHidden && scroll.documentVisibleRect.intersects($0.frame) }
            test(position.y > 0 && visible.count < all.count, "hold starts in a scrolled gallery")
            mouse(.leftMouseDown)
            at(1.75) {
                test(
                    desk.recent == all && undo.isHidden,
                    "holding less than two seconds preserves every record")
            }
            at(2.12) {
                mouse(.leftMouseUp)
                test(
                    desk.recent.isEmpty && desk.recentDates.isEmpty && buttons().isEmpty
                        && !undo.isHidden && undo.frame.maxY < home.bounds.maxY,
                    "two seconds clears all records and reveals bottom undo")
                let layers = mist.layer?.sublayers?.count ?? 0
                test(reduced || (layers > 0 && layers < all.count), "only visible rows generate snapshots")
            }
            at(2.35) {
                undo.performClick(nil)
                test(
                    desk.recent == all && desk.recentDates == dates
                        && position == scroll.documentVisibleRect.origin && undo.isHidden
                        && mist.layer?.sublayers?.isEmpty != false
                        && samples.allSatisfy { fm.fileExists(atPath: $0.path) },
                    "undo restores files in order, dates, and scroll position without changing source files"
                )
                defaults.set(samples.map { "example:" + $0.name }, forKey: "clioRecent")
                home.reloadRows()
                home.layoutSubtreeIfNeeded()
                let started = CACurrentMediaTime()
                var appeared: TimeInterval?
                var dismissed: TimeInterval?
                let probe = Timer(timeInterval: 0.02, repeats: true) { timer in
                    let elapsed = CACurrentMediaTime() - started
                    if !undo.isHidden && appeared == nil { appeared = elapsed }
                    if undo.isHidden && appeared != nil {
                        dismissed = elapsed
                        timer.invalidate()
                    }
                }
                mouse(.leftMouseDown)
                RunLoop.main.add(probe, forMode: .common)
                at(2.55) {
                    test(!undo.isHidden && desk.recent.isEmpty, "hold acts once before release")
                    mouse(.leftMouseUp)
                }
                at(3.9) { capture("Recent-undo") }
                at(5.75) { test(!undo.isHidden, "undo remains available almost four seconds after clearing") }
                at(6.25) {
                    probe.invalidate()
                    trace("Undo appeared at \(appeared ?? -1)s, dismissed at \(dismissed ?? -1)s")
                    test((1.99...2.2).contains(appeared ?? 0), "undo appears two seconds after press")
                    test(
                        (3.95...4.2).contains((dismissed ?? 0) - (appeared ?? 0))
                            && undo.isHidden && desk.recent.isEmpty,
                        "dismiss undo four seconds after it appears")
                    undo.performClick(nil)
                    test(
                        desk.recent.isEmpty && !heading.canClear,
                        "expired undo cannot restore or reseed samples")
                    let other = Desk()
                    let extra = folder.appendingPathComponent("新文稿.md")
                    other.remember(extra)
                    home.layoutSubtreeIfNeeded()
                    test(buttons().count == 1 && heading.canClear, "recent changes from a second window arrive")
                    if let previous = other.clearRecentHistory() {
                        other.remember(samples[0])
                        other.restoreRecentHistory(previous)
                        test(
                            desk.recent == [samples[0], extra] && buttons().count == 2,
                            "restore preserves files opened in another window")
                    }
                    finish()
                }
            }
        }
    }
}
