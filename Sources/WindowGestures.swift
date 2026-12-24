import AppKit
import PDFKit

final class DesktopFill {
    let expanding: Bool
    var anchors = [ObjectIdentifier: ReadingPosition]()
    init(expanding: Bool) { self.expanding = expanding }
}

extension Desk {
    // AppKit's zoom and tiling can leave margins, and fullscreen creates a new Space.
    // The visible frame already excludes the Dock and menu bar on the current display.
    func toggleDesktopFill() {
        guard !window.styleMask.contains(.fullScreen), !window.isMiniaturized,
            let area = window.screen?.visibleFrame
        else { return }
        let current = window.frame
        func fillsScreen(_ frame: CGRect) -> Bool {
            abs(frame.minX - area.minX) < 1 && abs(frame.maxX - area.maxX) < 1
                && abs(frame.minY - area.minY) < 1 && abs(frame.maxY - area.maxY) < 1
        }
        // The animator can reverse in flight. Never save a midway frame as the restore size.
        let filled = desktopFill?.expanding ?? fillsScreen(current)
        let target: CGRect
        if filled {
            let fallback = area.insetBy(
                dx: min(130, max(0, (area.width - window.minSize.width) / 2)),
                dy: min(76, max(0, (area.height - window.minSize.height) / 2)))
            let candidate = WindowLayout.fitted(frameBeforeFill ?? fallback, in: area)
            target = fillsScreen(candidate) ? fallback : candidate
        } else {
            if desktopFill == nil { frameBeforeFill = current }
            target = area
        }
        let motion = DesktopFill(expanding: !filled)
        if !showingHome {
            for reader in visible.compactMap(\.visiblePDF) {
                let key = ObjectIdentifier(reader)
                motion.anchors[key] = desktopFill?.anchors[key] ?? reader.windowResizeAnchor()
            }
        }
        desktopFill = motion
        let finish = { [weak self] in
            guard let self, self.desktopFill === motion else { return }
            self.fitWindowOnScreen()
            self.placeViews()
            self.root.layoutSubtreeIfNeeded()
            self.desktopFill = nil
            if filled { self.frameBeforeFill = nil }
        }
        guard window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            window.setFrame(target, display: true)
            finish()
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.08, 0.25, 1)
            window.animator().setFrame(target, display: true)
        } completionHandler: { finish() }
    }

    func isWindowChrome(_ point: CGPoint) -> Bool {
        let local = root.convert(point, from: nil)
        guard root.bounds.contains(local), let parent = root.superview else { return false }
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let b = window.standardWindowButton(type), !b.isHidden,
                b.bounds.insetBy(dx: -5, dy: -5).contains(b.convert(point, from: nil))
            {
                return false
            }
        }
        let hit = root.hitTest(parent.convert(point, from: nil))
        if hit is PaneBar { return true }
        return local.y >= root.bounds.maxY - 32 && (hit is LibraryView || hit === root || hit === split)
    }

    func wheelEvent(_ event: NSEvent) -> NSEvent? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
            let parent = root.superview,
            let hit = root.hitTest(parent.convert(event.locationInWindow, from: nil)),
            !(hit is NSScroller)
        else { return event }
        for doc in visible {
            if let reader = doc.visiblePDF, hit === reader.pdf || hit.isDescendant(of: reader.pdf) {
                let mode = reader.pdf.displayMode
                let single = mode == .singlePage || mode == .singlePageContinuous
                let overflow = (reader.clip.map { $0.documentRect.width - $0.bounds.width } ?? 0) > 3
                let vertical =
                    single && (!overflow || abs(event.scrollingDeltaX) <= 2.5 * abs(event.scrollingDeltaY))
                return ReadingWheel.adjust(event, vertical: vertical)
            }
            if let web = doc.editor?.web, hit === web || hit.isDescendant(of: web) {
                return ReadingWheel.adjust(event, vertical: false)
            }
        }
        return event
    }
}

enum ReadingWheel {
    static func gain(_ amount: CGFloat, precise: Bool) -> CGFloat {
        if !precise { return 2 }
        // Leave small corrections alone. A fast flick carries farther while
        // preserving AppKit's original timestamps, momentum and phase changes.
        let t = min(1, max(0, (abs(amount) - 4) / 42))
        return 1 + 0.95 * t * t * (3 - 2 * t)
    }

    static func adjust(_ event: NSEvent, vertical: Bool) -> NSEvent? {
        let dy = event.scrollingDeltaY
        let scale = dy == 0 ? 1 : gain(dy, precise: event.hasPreciseScrollingDeltas)
        let lock = vertical && event.scrollingDeltaX != 0
        guard scale != 1 || lock, let source = event.cgEvent, let cg = source.copy() else { return event }
        if lock {
            for key in [
                CGEventField.scrollWheelEventDeltaAxis2, .scrollWheelEventPointDeltaAxis2,
                .scrollWheelEventFixedPtDeltaAxis2,
            ] {
                cg.setIntegerValueField(key, value: 0)
            }
        }
        if scale != 1 && (lock || abs(dy) >= abs(event.scrollingDeltaX)) {
            for key in [
                CGEventField.scrollWheelEventDeltaAxis1, .scrollWheelEventPointDeltaAxis1,
                .scrollWheelEventFixedPtDeltaAxis1,
            ] {
                // Setting one field can also update the other two. Never multiply an adjusted value twice.
                let old = source.getDoubleValueField(key)
                cg.setDoubleValueField(key, value: old * scale)
            }
        }
        return NSEvent(cgEvent: cg) ?? event
    }
}
