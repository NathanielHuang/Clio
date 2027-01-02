import AppKit
import WebKit

// Exercise the actual WKWebView and the source → Swift change bridge.
@MainActor func checkSourceMove(_ desk: Desk, _ qa: URL, kind: String) async throws {
    let file = qa.appendingPathComponent("source-move.\(kind)")
    let phrase = "二阶时间推进格式"
    let prefix = "时间离散采用"
    let lines = [
        "\\documentclass{article}", "\\begin{document}", "\\section{计算方法}",
        "本节讨论\(phrase)误差的来源。", "计算域为二维矩形，边界条件保持不变。",
        "记相邻两步的时间间隔为 $\\Delta t$。", "\(prefix)，空间离散采用中心差分。",
        "在每一层网格上，比较离散误差随时间的变化。", "", "\\subsection{误差估计}",
        "令 $h$ 表示网格间距，$u_h$ 表示数值解。", "\\begin{equation}",
        "  E(h) = \\|u_h-u\\|_2", "\\end{equation}", ""
    ]
    // Above the threshold for the incremental UTF-16 bridge to Swift.
    let original = lines.joined(separator: "\n") + (1...(kind == "tex" ? 1600 : 4)).map {
        "Sample \($0). The error decreases as the grid is refined.\\par\n"
    }.joined() + "\\end{document}"
    let moved = original.replacingOccurrences(of: phrase, with: "")
        .replacingOccurrences(of: prefix, with: prefix + phrase)
    try original.write(to: file, atomically: true, encoding: .utf8)
    guard let doc = desk.open(file), let editor = doc.editor else { throw TeXFailure("open source drag fixture") }
    defer { desk.removeClosedDocument(doc) }
    let web = editor.web
    web.appearance = NSAppearance(named: kind == "md" ? .darkAqua : .aqua)
    func pause(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
    for _ in 0..<100 where !editor.ready { await pause(50) }
    guard editor.ready else { throw TeXFailure("editor did not load") }
    editor.setMode(kind == "tex" ? 1 : 0)
    editor.setSourceZoom(1)
    desk.root.layoutSubtreeIfNeeded()
    _ = try await web.evaluateJavaScript("clio.resumeView(0,0,0,50,0,0); clio.command('focus'); true")
    await pause(200)
    // Use the bounds of rendered glyphs instead of assuming a particular font or zoom.
    func point(_ line: Int, _ index: Int) async throws -> CGPoint {
        let result = try await web.evaluateJavaScript("""
            (()=>{
              const el=document.querySelectorAll('.cm-line')[\(line-1)]
              const walk=document.createTreeWalker(el,NodeFilter.SHOW_TEXT)
              let n,at=\(index)
              while(n=walk.nextNode()) {
                if(at>=n.length){at-=n.length; continue}
                const r=document.createRange()
                r.setStart(n,at); r.setEnd(n,at+1)
                const b=r.getBoundingClientRect()
                return [b.left+1,(b.top+b.bottom)*.5]
              }
            })()
            """)
        guard let p = result as? [Double], p.count == 2 else { throw TeXFailure("source glyph position") }
        return CGPoint(x: p[0], y: p[1])
    }
    func mouse(_ type: NSEvent.EventType, at point: CGPoint) {
        let p = CGPoint(x: point.x, y: web.isFlipped ? point.y : web.bounds.height - point.y)
        if let event = NSEvent.mouseEvent(with: type, location: web.convert(p, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: desk.window.windowNumber,
            context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseUp ? 0 : 1) {
            switch type {
            case .leftMouseDown: web.mouseDown(with: event)
            case .leftMouseUp: web.mouseUp(with: event)
            default: break
            }
        }
    }
    // The QA window ignores hardware events. WebKit gets the buttons mask
    // from the physical mouse, so synthesize just the held movement in-page.
    func drag(to p: CGPoint) async throws {
        _ = try await web.evaluateJavaScript("""
            document.elementFromPoint(\(p.x),\(p.y)).dispatchEvent(new MouseEvent('mousemove',{
                clientX:\(p.x),clientY:\(p.y),buttons:1,bubbles:true,cancelable:true,view:window
            }))
            """)
    }
    func selected() async throws -> String {
        try await web.evaluateJavaScript("String(window.getSelection())") as? String ?? ""
    }
    let a = try await point(4, 4), b = try await point(4, 4 + phrase.utf16.count)
    let grip = try await point(4, 7), target = try await point(7, prefix.utf16.count)
    mouse(.leftMouseDown, at: a)
    await pause(40)
    try await drag(to: b)
    await pause(40)
    mouse(.leftMouseUp, at: b)
    await pause(130)
    let before = try await selected()
    guard before == phrase else { throw TeXFailure("select source, got \(before)") }
    let revision = editor.contentVersion
    mouse(.leftMouseDown, at: grip)
    await pause(410)
    try await drag(to: target)
    await pause(160)
    let lifted = try await web.evaluateJavaScript("""
        (()=>{
          const caret=document.querySelector('.cm-move-layer.lifted .cm-move-caret:not([hidden])')
          const card=document.querySelector('.cm-move-card span')
          if(!caret || !card || card.textContent!=='\(phrase)') return false
          const c=caret.getBoundingClientRect(), b=card.getBoundingClientRect()
          return Math.abs(c.left+c.width/2-\(target.x))<=2 && c.top<\(target.y) && c.bottom>\(target.y)
            && (b.bottom<c.top || b.top>c.bottom)
            && (!matchMedia('(prefers-reduced-motion: reduce)').matches || getComputedStyle(card).transitionDuration==='0s')
        })()
        """) as? Bool
    if kind != "txt" {
        let configuration = WKSnapshotConfiguration()
        configuration.rect = CGRect(x: 0, y: 0, width: web.bounds.width, height: min(240, web.bounds.height))
        let image = try await web.takeSnapshot(configuration: configuration)
        if let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data: data) {
            try rep.representation(using: .png, properties: [:])?.write(
                to: qa.appendingPathComponent("Source-move-\(kind).png"))
        }
    }
    test(lifted == true && editor.contentVersion == revision && !doc.dirty,
        "\(kind) hold shows the exact insertion point and keeps the lifted text clear of it without editing")
    mouse(.leftMouseUp, at: target)
    await pause(180)
    let after = try await selected()
    test(after == phrase && editor.text == moved && doc.dirty && editor.contentVersion == revision + 1,
        "\(kind) drop moves only the selected text in a single revision and retains selection")
    _ = try await web.evaluateJavaScript("clio.command('undo'); true")
    await pause(100)
    let restored = try await selected()
    test(restored == phrase && editor.text == original && !doc.dirty, "one undo restores the exact \(kind) source")
    let clean = editor.contentVersion
    guard kind == "tex" else {
        mouse(.leftMouseDown, at: grip)
        mouse(.leftMouseUp, at: grip)
        await pause(100)
        let clicked = try await selected()
        test(clicked.isEmpty && editor.contentVersion == clean, "\(kind) quick click still places a cursor")
        return
    }
    mouse(.leftMouseDown, at: grip)
    await pause(380)
    try await drag(to: target)
    mouse(.leftMouseUp, at: CGPoint(x: 2, y: target.y))
    await pause(100)
    let cancelled = try await selected()
    test(cancelled == phrase && editor.contentVersion == clean, "releasing over the gutter cancels a move")

    mouse(.leftMouseDown, at: grip)
    await pause(380)
    try await drag(to: CGPoint(x: a.x + 4, y: a.y))
    mouse(.leftMouseUp, at: CGPoint(x: a.x + 4, y: a.y))
    await pause(100)
    let unchanged = try await selected()
    test(unchanged == phrase && editor.contentVersion == clean, "dropping back into the selection does nothing")

    mouse(.leftMouseDown, at: grip)
    await pause(35)
    try await drag(to: b)
    mouse(.leftMouseUp, at: b)
    await pause(100)
    let shorter = try await selected()
    test(shorter == String(phrase.dropFirst(3)) && editor.contentVersion == clean,
        "a quick drag inside selected text changes only the selection")

    let edge = CGPoint(x: target.x, y: web.bounds.height - 3)
    mouse(.leftMouseDown, at: CGPoint(x: grip.x + 10, y: grip.y))
    await pause(400)
    try await drag(to: edge)
    await pause(280)
    let scrolled = try await web.evaluateJavaScript("""
        document.querySelector('.cm-content').dispatchEvent(
          new KeyboardEvent('keydown',{key:'Escape',bubbles:true,cancelable:true}));
        document.querySelector('.cm-scroller').scrollTop
        """) as? Double
    test((scrolled ?? 0) > 30, "holding at the bottom of the source scrolls a long document")
    mouse(.leftMouseUp, at: target)
    await pause(120)
    let stopped = try await web.evaluateJavaScript("""
        !document.querySelector('.cm-move-layer') && document.querySelector('.cm-scroller').scrollTop
        """) as? Double
    test(stopped == scrolled && editor.contentVersion == clean && !doc.dirty,
        "Escape stops auto-scroll and cancels the drag without touching the source")
}
