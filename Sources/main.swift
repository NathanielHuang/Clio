import AppKit
import PDFKit
import WebKit

final class App: NSObject, NSApplicationDelegate {
    var desks = [Desk]()
    var refreshCommands: (() -> Void)?
    private var activeDesk: Desk? {
        if let key = desks.first(where: { $0.window.isKeyWindow }) { return key }
        if let main = desks.first(where: { $0.window.isMainWindow }) { return main }
        if let ordered = NSApp.orderedWindows.compactMap({ $0.delegate as? Desk }).first(where: {
            !$0.window.isMiniaturized
        }) {
            return ordered
        }
        return desks.first
    }
    var desk: Desk {
        if let active = activeDesk { return active }
        return createDesk(primary: true)
    }
    var pending = [URL](), launched = false

    @discardableResult
    func createDesk(primary: Bool = false) -> Desk {
        let d = Desk()
        d.isPrimary = primary && desks.isEmpty
        #if CLIO_QA
            // Automated gestures are delivered directly. Never accept real
            // clicks or wheel events meant for the user's foreground window.
            d.window.ignoresMouseEvents = true
            d.window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            d.window.collectionBehavior.insert(.ignoresCycle)
        #endif
        d.setup()
        if !d.isPrimary, let anchor = (desks.first(where: { $0.window.isKeyWindow }) ?? desks.last)?.window {
            let target = anchor.frame.offsetBy(dx: 26, dy: -26)
            let area = anchor.screen?.visibleFrame ?? WindowLayout.visible
            d.window.setFrame(WindowLayout.fitted(target, in: area), display: false)
        }
        d.updateCommands = { [weak self] in self?.refreshCommands?() }
        d.findOpenDocument = { [weak self] url in
            let target = url.normalized
            for candidate in self?.desks ?? [] {
                if let doc = candidate.tabs.first(where: { $0.matches(target) }) {
                    return (candidate, doc)
                }
            }
            return nil
        }
        d.allTabs = { [weak self] in (self?.desks ?? []).flatMap(\.tabs) }
        d.newWorkspaceWindow = { [weak self] in self?.createDesk() }
        d.findWorkspace = { [weak self] file in
            self?.desks.first { desk in
                desk.workspace.map { FileSafety.same($0.file, file) } ?? false
            }
        }
        d.onDetachToNewWindow = { [weak self, weak d] doc in
            guard let self, let d, d.detach(doc) else { return }
            let target = self.createDesk(primary: false)
            target.adopt(doc)
            target.window.makeKeyAndOrderFront(nil)
        }
        d.onClosed = { [weak self, weak d] _ in
            guard let self, let d else { return }
            self.desks.removeAll { $0 === d }
            self.refreshCommands?()
        }
        desks.append(d)
        d.window.makeKeyAndOrderFront(nil)
        refreshCommands?()
        return d
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeMenus()
        let first = createDesk(primary: true)
        launched = true
        first.window.makeKeyAndOrderFront(nil)
        #if !CLIO_QA
            NSApp.activate(ignoringOtherApps: true)
        #endif
        for u in pending { first.open(u) }
        pending = []
        #if !CLIO_QA
            Draft.recover(in: first)
        #endif
        if CommandLine.arguments.contains("--demo") { first.sample("pdf") }
        #if CLIO_QA
            if CommandLine.arguments.contains("--checks") { runChecks(first) }
        #endif
    }
    func application(_ sender: NSApplication, open urls: [URL]) {
        if launched {
            let target = desk
            target.window.makeKeyAndOrderFront(nil)
            for file in urls { target.open(file) }
        } else {
            pending += urls
        }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if desks.isEmpty {
            _ = createDesk(primary: true)
        } else {
            desk.window.makeKeyAndOrderFront(nil)
        }
        return true
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if FileSafety.pendingExports > 0 {
            alert("正在导出，请完成后再退出。")
            return .terminateCancel
        }
        guard desks.allSatisfy({ $0.allowClose() }) else { return .terminateCancel }
        for tab in desks.flatMap(\.tabs) {
            tab.editor?.runner.cancel()
            tab.clearDraft()
        }
        Draft.queue.sync {}
        return .terminateNow
    }
    func applicationWillTerminate(_ notification: Notification) {
        for tab in desks.flatMap(\.tabs) { tab.editor?.runner.cancel() }
    }
    func makeMenus() {
        let bar = NSMenu()
        func group(_ name: String) -> NSMenu {
            let m = NSMenu(title: name)
            let i = NSMenuItem()
            bar.addItem(i)
            i.submenu = m
            return m
        }
        let app = group("Clio")
        app.addItem(Choice("关于Clio") { NSApp.orderFrontStandardAboutPanel(nil) })
        app.addItem(.separator())
        app.addItem(Choice("隐藏Clio", "h") { NSApp.hide(nil) })
        app.addItem(Choice("退出Clio", "q") { NSApp.terminate(nil) })
        let file = group("文件")
        let current: () -> Desk? = { [weak self] in self?.activeDesk }
        let hasFile = { current()?.active != nil }
        let canWrite = { current()?.active != nil && current()?.active?.kind != "image" }
        let isPDF = { current()?.active?.kind == "pdf" }
        let showsPDF = {
            guard let pdf = current()?.active?.visiblePDF else { return false }
            return pdf.organizer == nil
        }
        let isMD = { current()?.active?.kind == "md" }
        let isTeX = { current()?.active?.kind == "tex" }
        file.addItem(Choice("新建笔记", "n") { self.desk.add() })
        file.addItem(Choice("新建TeX文档", "n", [.command, .shift]) { self.desk.add("tex") })
        file.addItem(Choice("新建纯文本") { self.desk.add("txt") })
        file.addItem(
            Choice("新建窗口", "n", [.command, .option]) {
                _ = self.createDesk(primary: self.desks.isEmpty)
            })
        file.addItem(Choice("打开…", "o") { self.desk.choose() })
        file.addItem(Choice("打开文件夹…", "o", [.command, .shift]) { self.desk.chooseFolder() })
        file.addItem(Choice("打开工作空间…") { self.desk.chooseWorkspace() })
        let saveSpace = Choice("保存工作空间…") { current()?.saveWorkspace() }.when(hasFile)
        let closeSpace = Choice("关闭工作空间") { current()?.closeWorkspace() }
        file.addItem(saveSpace)
        file.addItem(closeSpace)
        file.addItem(.separator())
        file.addItem(
            Choice("关闭文档", "w") {
                if let key = NSApp.keyWindow, !(key.delegate is Desk) {
                    key.performClose(nil)
                } else {
                    current()?.closeActive()
                }
            })
        file.addItem(
            Choice("刷新文档", "r") { current()?.active?.refreshDocument() }.when {
                current()?.active?.canRefresh == true
            })
        file.addItem(Choice("保存", "s") { current()?.active?.save() }.when(canWrite))
        file.addItem(
            Choice("另存为…", "s", [.command, .shift]) { current()?.active?.save(as: true) }.when(canWrite))
        file.addItem(
            Choice("导出…", "e", [.command, .shift]) { current()?.exportPDF() }.when {
                isPDF() || isTeX() || isMD()
            })
        let build = Choice("编译TeX", "b") { current()?.active?.compile() }.when(isTeX)
        file.addItem(build)
        let edit = group("编辑")
        func nativeInput() -> NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }
        func step(_ redo: Bool) {
            if let manager = nativeInput()?.undoManager {
                if redo { manager.redo() } else { manager.undo() }
            } else if let p = current()?.active?.reader {
                p.undo(redo)
            } else {
                current()?.active?.editor?.command(redo ? "redo" : "undo")
            }
        }
        edit.addItem(
            Choice("撤销", "z") { step(false) }.when {
                nativeInput()?.undoManager?.canUndo
                    ?? (current()?.active?.reader.map { !$0.history.isEmpty } ?? canWrite())
            })
        edit.addItem(
            Choice("重做", "z", [.command, .shift]) { step(true) }.when {
                nativeInput()?.undoManager?.canRedo
                    ?? (current()?.active?.reader.map { !$0.future.isEmpty } ?? canWrite())
            })
        edit.addItem(.separator())
        for (title, key, action) in [
            ("剪切", "x", "cut:"), ("复制", "c", "copy:"), ("粘贴", "v", "paste:"), ("全选", "a", "selectAll:"),
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        edit.addItem(.separator())
        edit.addItem(Choice("查找", "f") { current()?.find() }.when { current()?.canFind == true })
        edit.addItem(Choice("下一个结果", "g") { current()?.nextHit(1) }.when(canWrite))
        edit.addItem(Choice("上一个结果", "g", [.shift, .command]) { current()?.nextHit(-1) }.when(canWrite))
        edit.addItem(.separator())
        edit.addItem(
            Choice("框选截图", "a", [.command, .shift]) { current()?.active?.capture() }.when {
                current()?.active?.canCapture == true
            })
        edit.addItem(
            Choice("固定选区", "p", [.command, .shift]) { current()?.active?.clipAction(.pin) }.when {
                guard let doc = current()?.active else { return false }
                return doc.cropping || doc.markdownPreview != nil || doc.visiblePDF?.pdf.currentSelection != nil
            })
        edit.addItem(
            Choice("摘录到笔记", "m", [.command, .shift]) { current()?.active?.clipAction(.note) }.when {
                current()?.active?.canCapture == true
            })
        let markdownStart = edit.items.count
        edit.addItem(.separator())
        for (title, key, command) in [("加粗", "b", "bold"), ("斜体", "i", "italic"), ("插入链接…", "k", "insertLink")]
        {
            edit.addItem(
                Choice(title, key) { current()?.active?.editor?.command(command) }.when {
                    isMD() && current()?.active?.editor?.mode != 2
                })
        }
        let view = group("显示")
        let split = Choice("拆分文档", "\\") { current()?.toggleSplit() }.when(hasFile)
        view.addItem(split)
        view.addItem(
            Choice("同步滚动两份PDF", "l", [.command, .shift]) { current()?.toggleLinked() }.when {
                current()?.canLink == true
            })
        view.addItem(
            Choice("在预览中定位", "j") { current()?.active?.editor?.command("jump") }.when {
                isMD() || isTeX()
            })
        let projectFiles = Choice("文件夹", "p", [.command, .option]) {
            current()?.toggleFiles()
        }
        view.addItem(projectFiles)
        view.addItem(.separator())
        view.addItem(Choice("放大", "=") { current()?.zoom(1) }.when(hasFile))
        view.addItem(Choice("缩小", "-") { current()?.zoom(-1) }.when(hasFile))
        view.addItem(Choice("实际大小", "0") { current()?.zoom(0) }.when(hasFile))
        view.addItem(Choice("全屏", "f", [.control, .command]) { current()?.window.toggleFullScreen(nil) })
        let pdf = group("PDF")
        pdf.addItem(
            Choice("文档侧栏", "s", [.command, .option]) { current()?.active?.visiblePDF?.toggleNavigator() }.when(
                showsPDF))
        pdf.addItem(
            Choice("缩略图", "l", [.command, .option]) { current()?.active?.visiblePDF?.toggleThumbs() }.when(
                showsPDF))
        pdf.addItem(
            Choice("前往页面…", "g", [.command, .option]) { current()?.active?.visiblePDF?.pickPage() }.when(
                showsPDF))
        pdf.addItem(Choice("添加或移除书签", "d") { current()?.active?.visiblePDF?.toggleBookmark() }.when(showsPDF))
        pdf.addItem(
            Choice("书签列表") { current()?.active?.visiblePDF?.setNavigator(true, mode: .bookmarks) }.when(
                showsPDF))
        pdf.addItem(
            Choice("适合宽度", "1", [.command, .option]) { current()?.active?.visiblePDF?.fit("width") }.when(
                showsPDF))
        pdf.addItem(
            Choice("整页显示", "0", [.command, .option]) { current()?.active?.visiblePDF?.fit("page") }.when(
                showsPDF))
        let standaloneStart = pdf.items.count
        let organize = Choice("组织页面") { current()?.active?.reader?.toggleOrganizer() }.when(isPDF)
        pdf.addItem(organize)
        pdf.addItem(.separator())
        pdf.addItem(
            Choice("返回上一阅读位置", "[") { current()?.active?.reader?.goBack() }.when {
                guard let r = current()?.active?.reader, r.organizer == nil else { return false }
                return r.canGoBack
            })
        pdf.addItem(
            Choice("前往下一阅读位置", "]") { current()?.active?.reader?.goForward() }.when {
                guard let r = current()?.active?.reader, r.organizer == nil else { return false }
                return r.canGoForward
            })
        pdf.addItem(.separator())
        pdf.addItem(
            Choice("编辑PDF", "e") { current()?.active?.reader?.toggleEditing() }.when {
                isPDF() && current()?.active?.reader?.organizer == nil
            })
        pdf.addItem(
            Choice("高亮选中内容", "h", [.command, .shift]) { current()?.active?.reader?.highlight() }.when {
                guard let r = current()?.active?.reader, r.organizer == nil else { return false }
                return r.pdf.currentSelection != nil
            })
        let standalone = Array(pdf.items.dropFirst(standaloneStart))
        let window = group("窗口")
        window.addItem(
            Choice("显示Clio") {
                (current() ?? self.createDesk(primary: self.desks.isEmpty)).window.makeKeyAndOrderFront(nil)
            })
        window.addItem(
            Choice("最小化", "m") {
                if let key = NSApp.keyWindow, !(key.delegate is Desk) {
                    key.performMiniaturize(nil)
                } else {
                    current()?.window.miniaturize(nil)
                }
            })
        window.addItem(
            Choice("移至新窗口") {
                if let d = current(), let doc = d.active { d.onDetachToNewWindow?(doc) }
            }.when {
                current()?.active != nil
                    && (current()?.tabs.count ?? 0) > 1
            })
        window.addItem(
            Choice("下一标签页", "]", [.command, .shift]) { current()?.cycle(1) }.when {
                (current()?.tabs.count ?? 0) > 1 || current()?.right != nil
            })
        window.addItem(
            Choice("上一标签页", "[", [.command, .shift]) { current()?.cycle(-1) }.when {
                (current()?.tabs.count ?? 0) > 1 || current()?.right != nil
            })
        let help = group("帮助")
        NSApp.helpMenu = help
        let formats = Array(edit.items.dropFirst(markdownStart))
        refreshCommands = {
            let d = current()
            let kind = d?.active?.kind
            closeSpace.isHidden = d?.workspace == nil
            closeSpace.title = "关闭工作空间“" + (d?.workspace?.file.stem ?? "") + "”"
            saveSpace.title =
                d?.workspace == nil
                ? "保存工作空间…" : (d?.workspace?.paused == true ? "自动保存已暂停 · 另存工作空间…" : "工作空间另存为…")
            split.title = d?.right == nil ? "拆分文档" : "合并所有分栏"
            organize.title = d?.active?.reader?.organizer == nil ? "组织页面" : "返回阅读"
            pdf.supermenu?.items.first(where: { $0.submenu === pdf })?.isHidden = d?.active?.visiblePDF == nil
            standalone.forEach { $0.isHidden = kind != "pdf" }
            build.isHidden = kind != "tex"
            projectFiles.isHidden = d?.folder == nil && kind != "tex"
            projectFiles.title = d?.folder == nil ? "项目文件" : (d?.folder?.shown == true ? "收起文件夹" : "展开文件夹")
            formats.forEach { $0.isHidden = kind != "md" }
        }
        NSApp.mainMenu = bar
    }
}
let app = NSApplication.shared
#if CLIO_QA
    app.setActivationPolicy(.accessory)
#else
    app.setActivationPolicy(.regular)
#endif
let delegate = App()
app.delegate = delegate
app.run()
