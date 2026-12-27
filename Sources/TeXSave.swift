import AppKit
import CoreGraphics

// A save and a live build can share a run, but an edit after ⌘S must
// never change which revision is allowed to reach the project folder.
struct TeXBuild {
    let source: URL, text: String, compiler: Compiler
    let main: URL?, root: URL
    let buffers: [URL: String]

    @MainActor init(_ editor: Editor, source: URL) {
        self.source = source
        text = editor.text
        compiler = editor.compiler
        main = editor.root
        root = (main ?? TeXProcess.root(source, text)).normalized
        var other = editor.projectBuffers?() ?? [:]
        other.removeValue(forKey: source)
        buffers = other
    }

    func same(as other: TeXBuild) -> Bool {
        source == other.source && root == other.root && compiler == other.compiler
            && SourceFile.same(text, other.text) && SourceFile.same(buffers, other.buffers)
    }

    func matches(_ product: TeXProduct) -> Bool {
        product.inputs.matches(source: source, text: text, compiler: compiler, main: root, others: buffers)
    }
}

@MainActor final class TeXPDFSave {
    let job: TeXBuild
    let target: URL
    private weak var document: Document?
    private let sourceVersion: FileVersion, expected: FileVersion?
    private(set) var needsBuild = false

    private var current: Bool { document?.editor?.pdfSave === self }
    private var tabs: [Document] { document?.desk?.allTabs?() ?? document?.desk?.tabs ?? [] }

    init(_ job: TeXBuild, in document: Document, version: FileVersion) {
        self.job = job
        self.document = document
        sourceVersion = version
        target = job.root.deletingPathExtension().appendingPathExtension("pdf")
        expected = FileVersion(target)
    }

    func start() {
        guard let editor = document?.editor else { return }
        // A main file and several chapter tabs can all save to the same PDF.
        for tab in tabs where tab.editor?.pdfSave?.target == target {
            tab.editor?.pdfSave = nil
        }
        editor.pdfSave = self
        if !editor.busy, editor.issue.isEmpty, let product = editor.product, product.root == job.root,
            product.inputs.matchesSource(job.text) {
            publish(product, cached: true)
        } else {
            compile()
        }
    }

    private func compile() {
        guard let editor = document?.editor, editor.allowBuildOnSave(job.root), current else {
            finish()
            return
        }
        needsBuild = true
        if !editor.busy { editor.build() }
    }

    // Remember only the exact version last produced by Clio. A later annotation
    // or an external replacement requires a new decision before overwriting.
    private var key: String { "tex-pdf:" + target.path }
    private var knownVersion: FileVersion? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(FileVersion.self, from: data)
    }
    private func remember() {
        if let version = FileVersion(target), let data = try? PropertyListEncoder().encode(version) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func checkFiles() throws {
        guard document?.file == job.source, FileVersion(job.source) == sourceVersion else {
            throw TeXFailure("源码已在磁盘上变化，请核对后重新保存。")
        }
        guard target.normalized.path == target.path, (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil,
            !FileSafety.same(target, job.source), !FileSafety.same(target, job.root)
        else { throw TeXFailure("同名PDF指向了其他文件，已保留原件。") }
        guard FileVersion(target) == expected else {
            throw TeXFailure("保存期间“\(target.name)”已变化，已保留磁盘版本。")
        }
    }

    // A clean PDF viewer will be refreshed after publication. Block even
    // uncommitted annotation text, in any window, before replacing its file.
    func protectedTabs() throws -> [Document] {
        try checkFiles()
        let opened = tabs
        for tab in opened where tab.matches(target) {
            guard tab.kind == "pdf", tab.file == target, !tab.dirty, !tab.external,
                !tab.refreshing, !tab.changedOnDisk
            else { throw TeXFailure("“\(target.name)”正在编辑或已变化，请先处理该文档的修改。") }
        }
        return opened.filter { $0.file != target }
    }

    private enum Preparation { case stale, unchanged, staged }

    func publish(_ product: TeXProduct, cached: Bool = false) {
        needsBuild = false
        do {
            try FileSafety.check(target, opened: protectedTabs())
        } catch { finish(error); return }
        let job = job, target = target, expected = expected
        let stage = target.folder.appendingPathComponent(".clio-\(UUID().uuidString).pdf")
        DispatchQueue.global(qos: .userInitiated).async {
            // A cached preview may predate an edit to a chapter or figure.
            // Check the complete dependency graph off the input thread.
            let prepared = Result { () -> Preparation in
                guard product.root == job.root, job.matches(product) else {
                    if cached { return .stale }
                    throw TeXFailure("工程文件已变化，请核对后重新保存。")
                }
                guard !product.inputs.reads(target) else {
                    throw TeXFailure("同名PDF是本次编译的输入文件，已保留原件。")
                }
                guard let pdf = CGPDFDocument(product.pdf as CFURL), pdf.numberOfPages > 0 else {
                    throw TeXFailure("生成的PDF无法打开。")
                }
                if expected?.size == UInt64(product.data.count),
                    fm.contentsEqual(atPath: target.path, andPath: product.pdf.path) { return .unchanged }
                try product.data.write(to: stage, options: .withoutOverwriting)
                return .staged
            }
            DispatchQueue.main.async {
                defer { if case .success(.staged) = prepared { try? fm.removeItem(at: stage) } }
                guard self.current else { return }
                do {
                    try self.checkFiles()
                    switch try prepared.get() {
                    case .stale:
                        self.compile()
                        return
                    case .unchanged:
                        self.remember()
                    case .staged:
                        if let expected, expected != self.knownVersion {
                            guard confirm("更新“\(target.name)”？",
                                "同名PDF已有内容，替换后其中的批注和修改会丢失。以后保存时将自动更新，直至该PDF被其他操作修改。\n\n\(target.path)",
                                buttons: ["保留原件", "替换并自动更新"]) == 1, self.current
                            else { self.finish(); return }
                        }
                        try FileSafety.publish(stage, to: target, version: expected, opened: self.protectedTabs())
                        self.remember()
                        for tab in self.tabs where tab.file == target { tab.reloadIfChanged() }
                    }
                    self.finish()
                } catch { self.finish(error) }
            }
        }
    }

    func finish(_ error: Error? = nil) {
        guard current else { return }
        document?.editor?.pdfSave = nil
        if let error { alert("源码已保存，工程PDF未更新", error.localizedDescription) }
    }
}
