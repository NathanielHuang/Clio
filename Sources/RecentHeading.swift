import AppKit

/// Keeps the title's hit area stationary while its lettering trembles.
final class RecentHeading: NSTextField {
    static let holdDuration: TimeInterval = 2
    var onHold: (() -> Void)?
    var canClear = false {
        didSet {
            guard canClear != oldValue else { return }
            if !canClear { cancelHold() }
            toolTip = canClear ? "按住\(Int(Self.holdDuration))秒清空全部最近记录，松开或移开可取消" : nil
            setAccessibilityHelp(toolTip)
            window?.invalidateCursorRects(for: self)
        }
    }

    private var timer: Timer?
    private var original: NSAttributedString?
    private var heldKey: UInt16?
    override var acceptsFirstResponder: Bool { canClear }
    override var mouseDownCanMoveWindow: Bool { false }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        cancelHold()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didResignKeyNotification, object: window)
        center.removeObserver(self, name: NSMenu.didBeginTrackingNotification, object: nil)
        if let newWindow {
            center.addObserver(
                self, selector: #selector(cancelHold), name: NSWindow.didResignKeyNotification,
                object: newWindow)
            center.addObserver(
                self, selector: #selector(cancelHold), name: NSMenu.didBeginTrackingNotification,
                object: nil)
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resetCursorRects() {
        if canClear { addCursorRect(bounds, cursor: .pointingHand) }
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        !isHidden && frame.contains(point) ? self : nil
    }
    override func mouseDown(with event: NSEvent) {
        guard canClear else { return }
        window?.makeFirstResponder(self)
        beginHold()
    }
    override func mouseDragged(with event: NSEvent) {
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { cancelHold() }
    }
    override func mouseUp(with event: NSEvent) { cancelHold() }
    override func cancelOperation(_ sender: Any?) { cancelHold() }
    override func resignFirstResponder() -> Bool {
        cancelHold()
        return super.resignFirstResponder()
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 49 where !event.isARepeat:
            if canClear && timer == nil {
                heldKey = event.keyCode
                beginHold()
            }
        case 49: break
        case 53: cancelHold()
        default: super.keyDown(with: event)
        }
    }
    override func keyUp(with event: NSEvent) {
        if event.keyCode == heldKey { cancelHold() } else { super.keyUp(with: event) }
    }

    private func beginHold() {
        guard canClear, timer == nil, let window, window.isKeyWindow else { return }
        let pending = Timer(timeInterval: Self.holdDuration, repeats: false) { [weak self] _ in
            guard let self, self.timer != nil else { return }
            self.cancelHold()
            guard self.canClear, self.window?.isKeyWindow == true, !self.isHiddenOrHasHiddenAncestor else {
                return
            }
            self.feedback(.generic)
            self.onHold?()
        }
        timer = pending
        RunLoop.main.add(pending, forMode: .default)
        original = attributedStringValue
        let tinted = NSMutableAttributedString(attributedString: attributedStringValue)
        tinted.addAttribute(
            .foregroundColor, value: irisInk, range: NSRange(location: 0, length: tinted.length))
        attributedStringValue = tinted
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self, weak pending] in
            guard let self, let pending, self.timer === pending else { return }
            self.feedback(.alignment)
        }
        let shake = CAKeyframeAnimation(keyPath: "transform.translation.x")
        shake.values = (0...120).map { index -> Double in
            let t = Double(index) / 120
            let amplitude = min(1, max(0, (t - 0.08) * 12)) * (0.32 + 0.48 * t)
            return amplitude * sin(2 * .pi * (3 * t + 10 * t * t))
        }
        shake.duration = Self.holdDuration
        layer?.add(shake, forKey: "hold")
    }

    private func feedback(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        #if !CLIO_QA
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
            }
        #endif
    }

    @objc func cancelHold() {
        timer?.invalidate()
        timer = nil
        heldKey = nil
        layer?.removeAnimation(forKey: "hold")
        if let original {
            attributedStringValue = original
            self.original = nil
        }
    }
}
