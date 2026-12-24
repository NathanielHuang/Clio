import AppKit
import PDFKit
import WebKit

final class HomeMenuController: NSObject, NSMenuDelegate {
    private weak var mainMenu: NSMenu?
    private weak var homeMenu: NSMenu?
    private var onTrigger: () -> Void
    private var openedOtherMenu = false
    private var lastEventTime: TimeInterval = -1
    private var observers = [NSObjectProtocol]()

    init(mainMenu: NSMenu, homeMenu: NSMenu, onTrigger: @escaping () -> Void) {
        self.mainMenu = mainMenu
        self.homeMenu = homeMenu
        self.onTrigger = onTrigger
        super.init()
        let center = NotificationCenter.default
        observers.append(
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let self, let menu = note.object as? NSMenu else { return }
                if menu === self.mainMenu {
                    self.openedOtherMenu = false
                } else if menu !== self.homeMenu {
                    self.openedOtherMenu = true
                }
            })
        observers.append(
            center.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) {
                [weak self] note in
                guard let self, let menu = note.object as? NSMenu, menu === self.mainMenu else { return }
                self.openedOtherMenu = false
            })
    }
    deinit {
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
    }
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === homeMenu, !openedOtherMenu, let event = NSApp.currentEvent,
            event.type == .leftMouseDown, event.timestamp != lastEventTime
        else { return }
        lastEventTime = event.timestamp
        menu.cancelTrackingWithoutAnimation()
        mainMenu?.cancelTrackingWithoutAnimation()
        DispatchQueue.main.async { [weak self] in self?.onTrigger() }
    }
}

final class App: NSObject, NSApplicationDelegate {
    var desks = [Desk]()
    var refreshCommands: (() -> Void)?
    private var homeMenuController: HomeMenuController?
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
    func toggleHome() {
        if let current = activeDesk {
            current.toggleHome()
        } else {
            let d = createDesk(primary: true)
            d.window.makeKeyAndOrderFront(nil)
        }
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
        let home = group("主页")
        let homeAction = Choice("回到主页") { self.toggleHome() }
        homeAction.image = systemIcon("house", 14)
        home.addItem(homeAction)
        homeMenuController = HomeMenuController(mainMenu: bar, homeMenu: home) { [weak self] in
            self?.toggleHome()
        }
        home.delegate = homeMenuController
        let file = group("文件")
        let current: () -> Desk? = { [weak self] in self?.activeDesk }
        let reading: () -> Document? = { current()?.readingDocument }
        let hasReading = { reading() != nil }
        let hasTabs = { current()?.tabs.isEmpty == false }
        let canWrite = { reading() != nil && reading()?.kind != "image" }
        let isPDF = { reading()?.kind == "pdf" }
        let showsPDF = {
            guard let pdf = reading()?.visiblePDF else { return false }
            return pdf.organizer == nil
        }
        let isMD = { reading()?.kind == "md" }
        let isTeX = { reading()?.kind == "tex" }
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
        let saveSpace = Choice("保存工作空间…") { current()?.saveWorkspace() }.when(hasTabs)
        let closeSpace = Choice("关闭工作空间") { current()?.closeWorkspace() }
        file.addItem(saveSpace)
        file.addItem(closeSpace)
        file.addItem(.separator())
        let close = Choice("关闭文档", "w") {
            if let key = NSApp.keyWindow, !(key.delegate is Desk) {
                key.performClose(nil)
            } else {
                current()?.closeActive()
            }
        }
        file.addItem(close)
        file.addItem(
            Choice("刷新文档", "r") { reading()?.refreshDocument() }.when {
                reading()?.canRefresh == true
            })
        file.addItem(Choice("保存", "s") { reading()?.saveInteractive() }.when(canWrite))
        file.addItem(
            Choice("另存为…", "s", [.command, .shift]) { reading()?.saveInteractive(as: true) }.when(canWrite))
        file.addItem(
            Choice("导出…", "e", [.command, .shift]) { current()?.exportPDF() }.when {
                isPDF() || isTeX() || isMD()
            })
        let build = Choice("编译TeX", "b") { reading()?.compile() }.when(isTeX)
        file.addItem(build)
        let edit = group("编辑")
        func nativeInput() -> NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }
        func step(_ redo: Bool) {
            if let manager = nativeInput()?.undoManager {
                if redo { manager.redo() } else { manager.undo() }
            } else if let p = reading()?.reader {
                p.undo(redo)
            } else {
                reading()?.editor?.command(redo ? "redo" : "undo")
            }
        }
        edit.addItem(
            Choice("撤销", "z") { step(false) }.when {
                nativeInput()?.undoManager?.canUndo
                    ?? (reading()?.reader.map { !$0.history.isEmpty } ?? canWrite())
            })
        edit.addItem(
            Choice("重做", "z", [.command, .shift]) { step(true) }.when {
                nativeInput()?.undoManager?.canRedo
                    ?? (reading()?.reader.map { !$0.future.isEmpty } ?? canWrite())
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
            Choice("框选截图", "a", [.command, .shift]) { reading()?.capture() }.when {
                reading()?.canCapture == true
            })
        edit.addItem(
            Choice("固定选区", "p", [.command, .shift]) { reading()?.clipAction(.pin) }.when {
                guard let doc = reading() else { return false }
                return doc.cropping || doc.markdownPreview != nil || doc.visiblePDF?.pdf.currentSelection != nil
            })
        edit.addItem(
            Choice("摘录到笔记", "m", [.command, .shift]) { reading()?.clipAction(.note) }.when {
                reading()?.canCapture == true
            })
        let markdownStart = edit.items.count
        edit.addItem(.separator())
        for (title, key, command) in [("加粗", "b", "bold"), ("斜体", "i", "italic"), ("插入链接…", "k", "insertLink")]
        {
            edit.addItem(
                Choice(title, key) { reading()?.editor?.command(command) }.when {
                    isMD() && reading()?.editor?.mode != 2
                })
        }
        for (title, command) in [("删除线", "strike"), ("行内代码", "inlineCode")] {
            edit.addItem(
                Choice(title) { reading()?.editor?.command(command) }.when {
                    isMD() && reading()?.editor?.mode != 2
                })
        }
        let insertSubmenu = NSMenu()
        insertSubmenu.addItem(
            Choice("表格…") { reading()?.editor?.showTableDialog() }.when {
                isMD() && reading()?.editor?.mode != 2
            })
        insertSubmenu.addItem(
            Choice("图片…") { if let d = reading() { MarkdownAssets.chooseAndInsertImages(into: d) } }.when {
                isMD() && reading()?.editor?.mode != 2
            })
        for (title, cmd) in [
            ("行内公式", "inlineMath"), ("独立公式", "displayMath"),
            ("任务列表", "taskList"), ("代码块", "codeBlock"),
        ] {
            insertSubmenu.addItem(
                Choice(title) { reading()?.editor?.command(cmd) }.when {
                    isMD() && reading()?.editor?.mode != 2
                })
        }
        let insertMenuItem = NSMenuItem(title: "插入", action: nil, keyEquivalent: "")
        insertMenuItem.submenu = insertSubmenu
        edit.addItem(insertMenuItem)
        let view = group("显示")
        let writingItem = Choice("写作模式", "/") { reading()?.editor?.toggleWritingOrSource() }.when {
            isMD() && WritingFeature.enabled
        }
        view.addItem(writingItem)
        let split = Choice("拆分文档", "\\") { current()?.toggleSplit() }.when(hasReading)
        view.addItem(split)
        view.addItem(
            Choice("同步滚动两份PDF", "l", [.command, .shift]) { current()?.toggleLinked() }.when {
                current()?.showingHome == false && current()?.canLink == true
            })
        view.addItem(
            Choice("在预览中定位", "j") { reading()?.editor?.command("jump") }.when {
                isMD() || isTeX()
            })
        let projectFiles = Choice("文件夹", "p", [.command, .option]) {
            current()?.toggleFiles()
        }
        view.addItem(projectFiles)
        view.addItem(
            Choice("文档侧栏", "s", [.command, .option]) {
                if let pdf = reading()?.visiblePDF, pdf.organizer == nil {
                    pdf.toggleNavigator()
                } else if reading()?.kind == "md" {
                    reading()?.editor?.toggleOutline()
                }
            }.when { showsPDF() || isMD() })
        view.addItem(.separator())
        view.addItem(Choice("放大", "=") { current()?.zoom(1) }.when(hasReading))
        view.addItem(Choice("缩小", "-") { current()?.zoom(-1) }.when(hasReading))
        view.addItem(Choice("实际大小", "0") { current()?.zoom(0) }.when(hasReading))
        view.addItem(Choice("全屏", "f", [.control, .command]) { current()?.window.toggleFullScreen(nil) })
        let pdf = group("PDF")
        pdf.addItem(
            Choice("缩略图", "l", [.command, .option]) { reading()?.visiblePDF?.toggleThumbs() }.when(
                showsPDF))
        pdf.addItem(
            Choice("前往页面…", "g", [.command, .option]) { reading()?.visiblePDF?.pickPage() }.when(
                showsPDF))
        pdf.addItem(Choice("添加或移除书签", "d") { reading()?.visiblePDF?.toggleBookmark() }.when(showsPDF))
        pdf.addItem(
            Choice("书签列表") { reading()?.visiblePDF?.setNavigator(true, mode: .bookmarks) }.when(
                showsPDF))
        pdf.addItem(
            Choice("适合宽度", "1", [.command, .option]) { reading()?.visiblePDF?.fit("width") }.when(
                showsPDF))
        pdf.addItem(
            Choice("整页显示", "0", [.command, .option]) { reading()?.visiblePDF?.fit("page") }.when(
                showsPDF))
        let standaloneStart = pdf.items.count
        let organize = Choice("组织页面") { reading()?.reader?.toggleOrganizer() }.when(isPDF)
        pdf.addItem(organize)
        pdf.addItem(.separator())
        pdf.addItem(
            Choice("返回上一阅读位置", "[") { reading()?.reader?.goBack() }.when {
                guard let r = reading()?.reader, r.organizer == nil else { return false }
                return r.canGoBack
            })
        pdf.addItem(
            Choice("前往下一阅读位置", "]") { reading()?.reader?.goForward() }.when {
                guard let r = reading()?.reader, r.organizer == nil else { return false }
                return r.canGoForward
            })
        pdf.addItem(.separator())
        pdf.addItem(
            Choice("编辑PDF", "e") { reading()?.reader?.toggleEditing() }.when {
                isPDF() && reading()?.reader?.organizer == nil
            })
        pdf.addItem(
            Choice("高亮选中内容", "h", [.command, .shift]) { reading()?.reader?.highlight() }.when {
                guard let r = reading()?.reader, r.organizer == nil else { return false }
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
                if let d = current(), let doc = d.readingDocument { d.onDetachToNewWindow?(doc) }
            }.when {
                current()?.readingDocument != nil
                    && (current()?.tabs.count ?? 0) > 1
            })
        window.addItem(
            Choice("下一标签页", "]", [.command, .shift]) { current()?.cycle(1) }.when {
                current()?.showingHome == false
                    && ((current()?.tabs.count ?? 0) > 1 || current()?.right != nil)
            })
        window.addItem(
            Choice("上一标签页", "[", [.command, .shift]) { current()?.cycle(-1) }.when {
                current()?.showingHome == false
                    && ((current()?.tabs.count ?? 0) > 1 || current()?.right != nil)
            })
        let help = group("帮助")
        NSApp.helpMenu = help
        let formats = Array(edit.items.dropFirst(markdownStart))
        refreshCommands = {
            let d = current()
            let kind = d?.readingDocument?.kind
            let canReturn = d?.showingHome == true && d?.tabs.isEmpty == false
            close.title = canReturn ? "关闭主页" : (d?.readingDocument == nil ? "关闭窗口" : "关闭文档")
            home.title = canReturn ? "返回" : "主页"
            homeAction.title = canReturn ? "返回当前阅读" : "回到主页"
            homeAction.image = systemIcon(canReturn ? "arrow.uturn.backward" : "house", 14)
            closeSpace.isHidden = d?.workspace == nil
            closeSpace.title = "关闭工作空间“" + (d?.workspace?.file.stem ?? "") + "”"
            saveSpace.title =
                d?.workspace == nil
                ? "保存工作空间…" : (d?.workspace?.paused == true ? "自动保存已暂停 · 另存工作空间…" : "工作空间另存为…")
            split.title = d?.right == nil ? "拆分文档" : "合并所有分栏"
            organize.title = d?.readingDocument?.reader?.organizer == nil ? "组织页面" : "返回阅读"
            pdf.supermenu?.items.first(where: { $0.submenu === pdf })?.isHidden = d?.readingDocument?.visiblePDF == nil
            standalone.forEach { $0.isHidden = kind != "pdf" }
            build.isHidden = kind != "tex"
            projectFiles.isHidden = d?.folder == nil && kind != "tex"
            projectFiles.title = d?.folder == nil ? "项目文件" : (d?.folder?.shown == true ? "收起文件夹" : "展开文件夹")
            formats.forEach { $0.isHidden = kind != "md" }
            writingItem.isHidden = kind != "md" || !WritingFeature.enabled
            writingItem.state = (d?.readingDocument?.editor?.isWriting == true) ? .on : .off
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
