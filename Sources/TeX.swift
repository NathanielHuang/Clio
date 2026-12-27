import CoreGraphics
import Foundation

enum Compiler: String, CaseIterable {
    case xe = "XeLaTeX"
    case pdf = "pdfLaTeX"
    case lua = "LuaLaTeX"
    var flag: String {
        switch self {
        case .xe: return "-xelatex"
        case .pdf: return "-pdf"
        case .lua: return "-lualatex"
        }
    }
    static func guess(_ text: String) -> Compiler {
        let s = String(text.prefix(3000)).lowercased()
        if s.range(of: #"!\s*tex\s+program\s*=\s*lualatex"#, options: .regularExpression) != nil { return .lua }
        if s.range(of: #"!\s*tex\s+program\s*=\s*pdflatex"#, options: .regularExpression) != nil { return .pdf }
        return .xe
    }
}
struct TeXFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
    init(_ m: String) { message = m }
}
// A successful but already superseded build may never reach the screen.
// Keep the displayed PDF and its SyncTeX map together until both are released.
final class TeXSnapshot: Sendable {
    let pdf: URL
    let bibliography: Data?
    init(_ data: Data, from output: URL, name: String, in cache: URL? = nil, includeBibliography: Bool = false)
        throws
    {
        let folder = (cache ?? output.folder).appendingPathComponent(UUID().uuidString, isDirectory: true)
        pdf = folder.appendingPathComponent(name + ".pdf")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: pdf, options: .atomic)
        let sync = name + ".synctex.gz"
        try? fm.copyItem(at: output.appendingPathComponent(sync), to: folder.appendingPathComponent(sync))
        let bbl = output.appendingPathComponent(name + ".bbl")
        bibliography = includeBibliography ? try Data(contentsOf: bbl) : nil
    }
    deinit { try? fm.removeItem(at: pdf.folder) }
}
struct TeXProduct: Sendable {
    let data: Data
    let snapshot: TeXSnapshot
    var pdf: URL { snapshot.pdf }
    let directory: URL
    let staged: URL
    let root: URL
    let source: URL
    let inputs: TeXInputs
    func original(_ name: String) -> URL {
        let f = URL(fileURLWithPath: name, relativeTo: directory).normalized
        let prefix = staged.normalized.path + "/"
        if f.path.hasPrefix(prefix) {
            return directory.appendingPathComponent(String(f.path.dropFirst(prefix.count))).normalized
        }
        return f.normalized
    }
    func query(_ mode: String, _ arg: String) -> [String: String] {
        let args = mode == "edit" ? ["edit", "-o", arg + ":" + pdf.path] : ["view", "-i", arg, "-o", pdf.path]
        guard let (_, output) = try? TeXProcess.run("synctex", args, directory) else { return [:] }
        var map = [String: String]()
        for line in output.split(separator: "\n") {
            let pair = line.split(separator: ":", maxSplits: 1)
            if pair.count == 2 {
                let key = String(pair[0])
                if map[key] == nil { map[key] = String(pair[1]) }
            }
        }
        return map
    }
    func forward(_ line: Int, column: Int = 1) -> (Int, CGRect)? {
        let rel = String(source.path.dropFirst(directory.path.count + 1))
        let at = "\(max(1,line)):\(max(1,column)):"
        var result = query("view", at + staged.appendingPathComponent(rel).path)
        if result["Page"] == nil { result = query("view", at + source.path) }
        guard let i = Int(result["Page"] ?? ""), i > 0, let y = Double(result["v"] ?? result["y"] ?? "") else {
            return nil
        }
        let x = Double(result["h"] ?? "") ?? 50
        return (
            i - 1,
            CGRect(
                x: x, y: y, width: Double(result["W"] ?? "") ?? 100,
                height: max(12, Double(result["H"] ?? "") ?? 12))
        )
    }
    func backward(_ index: Int, _ x: Double, _ y: Double) -> (URL, Int)? {
        let map = query("edit", "\(index+1):\(x):\(y)")
        guard let file = map["Input"], let line = Int(map["Line"] ?? ""), line > 0 else { return nil }
        return (original(file), line)
    }
}
final class TeXProcess {
    // Keep one spelling for paths emitted by latexmk, TeX and SyncTeX.
    private static var temporaryRoot: URL {
        let temporary = fm.temporaryDirectory
        guard let absolute = realpath(temporary.path, nil) else { return temporary }
        defer { free(absolute) }
        return URL(fileURLWithPath: String(cString: absolute), isDirectory: true)
    }
    let working = TeXProcess.temporaryRoot.appendingPathComponent(
        "Clio-" + UUID().uuidString, isDirectory: true)
    let queue = DispatchQueue(label: "app.clio.tex." + UUID().uuidString, qos: .userInitiated)
    private var stagedSources = [URL: String]()
    private let outputName = "ClioBuild-" + UUID().uuidString
    private var mirrored = [URL: FileVersion]()
    private var successful = false
    private var project: URL?
    private var engine: Compiler?
    private var activeProcess: Process?
    private let processLock = NSLock()
    private var cancelled = false
    deinit {
        cancel()
        try? fm.removeItem(at: working)
    }
    func cancel() {
        let proc: Process? = processLock.withLock {
            cancelled = true
            return activeProcess
        }
        if let proc { Self.killTree(proc.processIdentifier) }
    }
    private static func childPIDs(of rootPID: pid_t) -> [pid_t] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return [] }
        let stride = MemoryLayout<kinfo_proc>.stride
        let count = size / stride + 16
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: count)
        var actualSize = count * stride
        guard sysctl(&mib, UInt32(mib.count), &procs, &actualSize, nil, 0) == 0 else { return [] }
        let found = actualSize / stride
        var children = [pid_t: [pid_t]]()
        for i in 0..<found {
            let pid = procs[i].kp_proc.p_pid
            let ppid = procs[i].kp_eproc.e_ppid
            if pid > 0 { children[ppid, default: []].append(pid) }
        }
        var order = [pid_t]()
        var stack = [rootPID]
        var visited = Set<pid_t>()
        while let current = stack.popLast(), visited.insert(current).inserted {
            order.append(current)
            if let kids = children[current] { stack.append(contentsOf: kids) }
        }
        return order
    }
    static func killTree(_ rootPID: pid_t) {
        guard rootPID > 1 else { return }
        let pids = childPIDs(of: rootPID)
        for pid in pids.reversed() { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) {
            for pid in pids.reversed() {
                if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }
    }
    static func resolveTool(_ tool: String) -> (executable: URL, directory: String)? {
        var candidates = [String]()
        if let custom = UserDefaults.standard.string(forKey: "clioTeXBin"), !custom.isEmpty {
            candidates.append(custom)
        }
        candidates.append("/Library/TeX/texbin")
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map(String.init)
        }
        candidates += ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin", "/usr/texbin"]
        var seen = Set<String>()
        for raw in candidates {
            let dir = raw.hasSuffix("/") && raw.count > 1 ? String(raw.dropLast()) : raw
            guard !dir.isEmpty, seen.insert(dir).inserted else { continue }
            let executable = URL(fileURLWithPath: dir).appendingPathComponent(tool)
            if fm.isExecutableFile(atPath: executable.path) { return (executable, dir) }
        }
        return nil
    }
    static func run(
        _ tool: String, _ args: [String], _ cwd: URL, _ extra: [String: String] = [:],
        owner: TeXProcess? = nil
    ) throws -> (Int32, String) {
        guard let found = resolveTool(tool) else {
            throw TeXFailure("未找到本机TeX工具（\(tool)）。请安装MacTeX或BasicTeX，并确认latexmk位于/Library/TeX/texbin或PATH中。")
        }
        if let owner, owner.processLock.withLock({ owner.cancelled }) {
            throw TeXFailure("编译已取消。")
        }
        let p = Process()
        let pipe = Pipe()
        p.executableURL = found.executable
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = pipe
        p.standardError = pipe
        p.arguments = args
        p.currentDirectoryURL = cwd
        var env = ProcessInfo.processInfo.environment
        var pathEntries = [
            found.directory, "/Library/TeX/texbin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin",
            "/usr/sbin", "/sbin",
        ]
        if let existing = env["PATH"] {
            pathEntries += existing.split(separator: ":").map(String.init)
        }
        var seenPath = Set<String>()
        env["PATH"] = pathEntries.filter { !$0.isEmpty && seenPath.insert($0).inserted }.joined(separator: ":")
        env["LANG"] = "en_US.UTF-8"
        env["LC_ALL"] = "en_US.UTF-8"
        env.merge(extra) { _, new in new }
        p.environment = env
        try p.run()
        if let owner {
            let abort = owner.processLock.withLock { () -> Bool in
                if owner.cancelled { return true }
                owner.activeProcess = p
                return false
            }
            if abort {
                killTree(p.processIdentifier)
                p.waitUntilExit()
                throw TeXFailure("编译已取消。")
            }
        }
        defer {
            if let owner {
                owner.processLock.withLock {
                    if owner.activeProcess === p { owner.activeProcess = nil }
                }
            }
        }
        let rootPID = p.processIdentifier
        let guardTime = DispatchWorkItem { [weak p] in
            if let p, p.isRunning { killTree(rootPID) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + (tool == "synctex" ? 5 : 180), execute: guardTime)
        let reader = pipe.fileHandleForReading
        let headLimit = 1_000_000
        let tailLimit = 1_000_000
        var head = Data()
        var tail = Data()
        var totalBytes = 0
        while true {
            let chunk = reader.availableData
            if chunk.isEmpty { break }
            totalBytes += chunk.count
            if head.count < headLimit {
                let take = min(headLimit - head.count, chunk.count)
                head.append(chunk.prefix(take))
                if take < chunk.count {
                    tail.append(chunk.suffix(chunk.count - take))
                }
            } else {
                tail.append(chunk)
            }
            if tail.count > tailLimit {
                tail.removeSubrange(0..<(tail.count - tailLimit))
            }
        }
        p.waitUntilExit()
        guardTime.cancel()
        var combined = head
        if !tail.isEmpty {
            if totalBytes > headLimit + tailLimit {
                combined.append(Data("\n...\n".utf8))
            }
            combined.append(tail)
        }
        return (p.terminationStatus, String(decoding: combined, as: UTF8.self))
    }
    static func root(_ source: URL, _ text: String) -> URL {
        for line in text.prefix(2400).split(separator: "\n").prefix(18) {
            if let r = line.range(
                of: #"^\s*%\s*!\s*tex\s+root\s*=\s*"#, options: [.regularExpression, .caseInsensitive])
            {
                let name = line[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " \r\t\"'"))
                let url = URL(fileURLWithPath: name, relativeTo: source.folder).normalized
                if ["tex", "latex"].contains(url.ext), fm.fileExists(atPath: url.path) { return url }
            }
        }
        return source
    }
    // TeX opens ./paths relative to its working directory, bypassing TEXINPUTS.
    // Give it a project view with real directories down to each draft. Only
    // link unchanged siblings; a large figures directory costs a single link.
    private func mirror(_ directory: URL, into staged: URL, files: Set<URL>) throws {
        var directories: Set<URL> = [directory]
        for file in files {
            var parent = file.folder
            while parent.path.hasPrefix(directory.path + "/"), directories.insert(parent).inserted {
                parent = parent.folder
            }
        }
        let reserved = Set(files.union(directories).map(\.path))
        for folder in directories {
            let relative = String(folder.path.dropFirst(directory.path.count + 1))
            let dest = staged.appendingPathComponent(relative, isDirectory: true)
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            guard let stamp = FileVersion(folder), mirrored[folder] != stamp else { continue }
            for name in try fm.contentsOfDirectory(atPath: folder.path) where !name.hasPrefix(".") {
                let original = folder.path + "/" + name
                guard !reserved.contains(original), original != working.path else { continue }
                let link = dest.path + "/" + name
                if (try? fm.destinationOfSymbolicLink(atPath: link)) == original { continue }
                try fm.createSymbolicLink(atPath: link, withDestinationPath: original)
            }
            mirrored[folder] = stamp
        }
    }
    func build(
        source file: URL, text: String, compiler: Compiler, main: URL? = nil, others: [URL: String] = [:]
    ) throws -> TeXProduct {
        let source = file.normalized
        let root = (main ?? Self.root(source, text)).normalized
        let dir = root.folder
        guard source.path.hasPrefix(dir.path + "/") else { throw TeXFailure("请将主文件设在当前章节所在的项目目录中。") }
        let name = root.name
        guard !name.hasPrefix("-"),
            name.range(of: #"^[\p{L}\p{M}\p{N} _().+-]+$"#, options: .regularExpression) != nil
        else { throw TeXFailure("主文件名含有特殊字符，请使用中英文、数字或常用分隔符。") }
        let started = Date()
        let staged = working.appendingPathComponent("sources", isDirectory: true)
        let out = staged.appendingPathComponent(outputName, isDirectory: true)
        var changes = [URL: String]()
        for (u, body) in others {
            let url = u.normalized
            if url.path.hasPrefix(dir.path + "/") { changes[url] = body }
        }
        changes[source] = text
        let files = Set(changes.keys).union([root])
        let switched = project != root || engine != compiler
        let rebuild = switched || !successful || files != Set(stagedSources.keys).union([root])
        let force = rebuild || changes.count != stagedSources.count
        successful = false
        // Never write through a link when a previously clean sibling becomes
        // editable. Published snapshots live outside this disposable tree.
        if rebuild {
            if switched {
                if fm.fileExists(atPath: staged.path) { try fm.removeItem(at: staged) }
            } else if fm.fileExists(atPath: staged.path) {
                // Keep latexmk's dependency graph and LuaTeX's font cache
                // across saves and when another tab first becomes dirty.
                for entry in try fm.contentsOfDirectory(atPath: staged.path) where entry != outputName {
                    try fm.removeItem(at: staged.appendingPathComponent(entry))
                }
            }
            stagedSources.removeAll()
            mirrored.removeAll()
        }
        project = root
        engine = compiler
        try fm.createDirectory(at: out, withIntermediateDirectories: true)
        try mirror(dir, into: staged, files: files)
        let stagingPrefix = staged.normalized.path + "/"
        for (u, body) in changes {
            let relative = String(u.path.dropFirst(dir.path.count + 1))
            let dest = staged.appendingPathComponent(relative)
            guard (dest.folder.normalized.path + "/").hasPrefix(stagingPrefix),
                (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil
            else {
                throw TeXFailure("无法安全创建“\(relative)”的编译副本。")
            }
            try fm.createDirectory(
                at: out.appendingPathComponent(relative).folder, withIntermediateDirectories: true)
            if !SourceFile.same(stagedSources[u], body) || !fm.fileExists(atPath: dest.path) {
                try body.write(to: dest, atomically: true, encoding: .utf8)
            }
        }
        let active = staged.appendingPathComponent(name)
        stagedSources = changes
        if changes[root] == nil {
            let disk = try Data(contentsOf: root)
            if (try? Data(contentsOf: active)) != disk { try disk.write(to: active, options: .atomic) }
        }
        // Keep BibTeX in the same working directory as TeX. A relative
        // output path lets it write the .bbl with openout_any=p.
        let opts =
            ["-norc", "-cd-", "-bibtexfudge-", compiler.flag] + (force ? ["-g"] : []) + [
                "-recorder", "-synctex=1", "-interaction=nonstopmode",
                "-file-line-error", "-halt-on-error", "-no-shell-escape", "-outdir=" + outputName, active.path,
            ]
        let search = staged.path + ":" + dir.path + ":"
        var env = [
            "TEXINPUTS": search, "BIBINPUTS": search, "BSTINPUTS": search,
            "openout_any": "p", "TEXMFOUTPUT": outputName,
        ]
        if compiler == .lua {
            // Luaotfload needs one writable directory even with a populated
            // font database. Keep the fallback inside TeX's allowed output.
            let cache = out.appendingPathComponent("font-cache", isDirectory: true)
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            let configured = ProcessInfo.processInfo.environment["TEXMFCACHE"] ?? "$TEXMFSYSVAR:$TEXMFVAR"
            env["TEXMFCACHE"] = configured + ":" + outputName + "/font-cache"
        }
        processLock.withLock { cancelled = false }
        let file = out.appendingPathComponent(root.stem + ".pdf")
        let aux = out.appendingPathComponent(root.stem + ".aux")
        let hadCache = fm.fileExists(atPath: aux.path)
        var (status, log) = try Self.run("latexmk", opts, staged, env, owner: self)
        // Changing bibliography backends can fail while processing a previous
        // .aux or .bbl, before latexmk gets to regenerate it. Retry once with
        // only the private job files cleared, keeping the font cache.
        if hadCache, status != 0,
            log.contains("not created by biblatex")
                || log.range(of: #"\.(aux|bbl):\d+:"#, options: .regularExpression) != nil
        {
            for entry in try fm.contentsOfDirectory(atPath: out.path) where entry.hasPrefix(root.stem + ".") {
                try fm.removeItem(at: out.appendingPathComponent(entry))
            }
            (status, log) = try Self.run("latexmk", opts, staged, env, owner: self)
        }
        guard status == 0, let data = try? Data(contentsOf: file), data.starts(with: Data("%PDF".utf8)) else {
            let lines = log.components(separatedBy: "\n")
            let i = lines.firstIndex(where: {
                $0.hasPrefix("!") || $0.contains(" Error:")
                    || $0.range(of: #"(?i)\.(?:tex|latex|sty|cls|bib):\d+:"#, options: .regularExpression)
                        != nil
            })
            let notice =
                i.map { lines[$0..<min($0 + 8, lines.count)].joined(separator: "\n") }
                ?? String(log.suffix(1300))
            throw TeXFailure(notice.replacingOccurrences(of: staged.path, with: dir.path))
        }
        let inputs = try TeXInputs(
            source: source, root: root, compiler: compiler, changes: changes,
            staged: staged, out: out, started: started)
        if let file = inputs.unsavedExternal(in: others) {
            throw TeXFailure("请先保存工程外的“\(file.name)”，再重新编译。")
        }
        let snapshot = try TeXSnapshot(
            data, from: out, name: root.stem, in: working, includeBibliography: inputs.usedBibliography)
        if !inputs.usedBibliography {
            try? fm.removeItem(at: out.appendingPathComponent(root.stem + ".bbl"))
        }
        successful = true
        return TeXProduct(
            data: data, snapshot: snapshot, directory: dir, staged: staged, root: root, source: source,
            inputs: inputs)
    }
}

// Keep the actual inputs of a successful run together with its PDF. A child
// buffer may subsequently be saved (same content) or discarded (different).
struct TeXInputs {
    private struct Dependency {
        let contents: String?
        let stamp: FileVersion?

        func matches(_ path: URL, buffer: String?) -> Bool {
            if let buffer {
                guard SourceFile.same(contents, buffer) else { return false }
                if FileVersion(path) == stamp { return true }
            }
            if contents == nil, let stamp, FileVersion(path) == stamp { return true }
            guard let contents, let bytes = try? Data(contentsOf: path),
                let disk = try? SourceFile(bytes) else { return false }
            return SourceFile.same(contents, disk.text)
        }
    }
    private let dependencies: [URL: Dependency]
    private let recordedInputs: Set<URL>
    // Watch local inputs outside the submission tree without reading or
    // archiving their contents. Keep the logical path so retargeted links expire.
    private let external: [URL: FileVersion]
    var externalInputs: [URL] { external.keys.sorted { $0.path < $1.path } }
    private var changedExternal: URL? { external.first { FileVersion($0.key) != $0.value }?.key }
    func unsavedExternal(in buffers: [URL: String]) -> URL? {
        guard !external.isEmpty, !buffers.isEmpty else { return nil }
        let pending = Set(buffers.keys.map(\.normalized))
        return external.keys.first { pending.contains($0.normalized) }
    }
    private let root: URL
    private let source: URL
    private let compiler: Compiler
    private let editedDuringRun: Bool
    let usedBibliography: Bool

    init(
        source: URL, root: URL, compiler: Compiler, changes: [URL: String],
        staged: URL, out: URL, started: Date
    ) throws {
        self.source = source
        self.root = root
        self.compiler = compiler

        let directory = root.folder
        let stagingPrefix = staged.standardizedFileURL.path + "/"
        let outputPrefix = out.standardizedFileURL.path + "/"
        let projectPrefix = directory.path + "/"
        let bbl = outputPrefix + root.stem + ".bbl"
        var paths = Set([root])
        var outside = [URL: FileVersion]()
        var readFromDisk = Set<URL>()
        var usedBBL = false

        // Both recorders now describe paths relative to the same working
        // directory. Keep their logical names for the ZIP, even for links.
        func record(_ name: String) {
            if name.hasPrefix("/usr/") || name.hasPrefix("/System/") { return }
            let input = URL(fileURLWithPath: name, relativeTo: staged).standardizedFileURL
            if input.path.hasPrefix(outputPrefix) {
                if input.path == bbl { usedBBL = true }
                return
            }
            let url: URL
            if input.path.hasPrefix(stagingPrefix) {
                let relative = String(input.path.dropFirst(stagingPrefix.count))
                url = directory.appendingPathComponent(relative).standardizedFileURL
            } else {
                url = input
            }
            let resolved = url.normalized
            guard url.path.hasPrefix(projectPrefix), resolved.path.hasPrefix(projectPrefix) else {
                guard !["/usr/", "/System/", "/Library/TeX/", "/opt/homebrew/Cellar/", "/opt/local/share/texmf"]
                    .contains(where: { resolved.path.hasPrefix($0) }),
                    !resolved.path.contains("/texmf-dist/"),
                    !resolved.path.hasPrefix(staged.normalized.path + "/"),
                    ["tex", "ltx", "latex", "sty", "cls", "bst", "bib", "bbx", "cbx", "bbl", "cfg", "def",
                     "tikz", "pgf", "pdf", "png", "jpg", "jpeg", "eps", "svg", "csv", "dat", "txt", "tsv"]
                        .contains(url.ext),
                    (try? resolved.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                    let stamp = FileVersion(url)
                else { return }
                outside[url] = stamp
                return
            }
            paths.insert(url)
            if changes[resolved] != nil && !input.normalized.path.hasPrefix(staged.normalized.path + "/") {
                readFromDisk.insert(url)
            }
        }

        // Only the final TeX run determines whether this PDF used the .bbl.
        // latexmk can leave a previous file in its cache even after removing
        // the bibliography from the manuscript.
        let recorder = out.appendingPathComponent(root.stem + ".fls")
        guard let list = try? String(contentsOf: recorder, encoding: .utf8) else {
            throw TeXFailure("未能读取本次编译的文件清单。")
        }
        for line in Set(list.split(separator: "\n")) where line.hasPrefix("INPUT ") {
            record(String(line.dropFirst(6)))
        }
        usedBibliography = usedBBL
        let database = out.appendingPathComponent(root.stem + ".fdb_latexmk")
        if usedBBL, let records = try? String(contentsOf: database, encoding: .utf8) {
            for line in records.split(separator: "\n") {
                let parts = line.split(separator: "\"", maxSplits: 2)
                guard parts.count >= 2,
                    [".bib", ".bst", ".bbx", ".cbx"].contains(where: { parts[1].lowercased().hasSuffix($0) })
                else { continue }
                record(String(parts[1]))
            }
        }
        recordedInputs = paths.filter { url in
            changes[url.normalized] != nil
                || (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }
        paths.insert(source)
        var dependencies = [URL: Dependency]()
        external = outside
        var changed = outside.values.contains { $0.modified > started && $0.modified <= Date() }
        for url in paths {
            let norm = url.normalized
            let stamp = FileVersion(url)
            let contents = changes[norm]
            if readFromDisk.contains(url), let contents,
                !Dependency(contents: contents, stamp: stamp).matches(url, buffer: nil)
            {
                throw TeXFailure("编译器读取了“\(url.name)”的磁盘版本。请保存该文件后再编译。")
            }
            if contents == nil, let modified = stamp?.modified, modified > started, modified <= Date() {
                changed = true
            }
            dependencies[url] = Dependency(contents: contents, stamp: stamp)
        }
        self.dependencies = dependencies
        editedDuringRun = changed
    }

    var submissionFiles: [URL] {
        let ignored: Set<String> = [
            "aux", "log", "fls", "out", "toc", "bcf", "blg", "fdb_latexmk", "nav", "snm", "xdv", "lof",
            "lot", "synctex",
        ]
        return recordedInputs.filter { url in
            let name = url.path.dropFirst(root.folder.path.count + 1)
            return !name.split(separator: "/").contains(where: { $0.hasPrefix(".") })
                && !url.name.lowercased().hasSuffix(".synctex.gz")
                && !ignored.contains(url.ext)
                && url.normalized != root.deletingPathExtension().appendingPathExtension("pdf")
        }.sorted { $0.path < $1.path }
    }

    func stageSubmission(at directory: URL) throws {
        guard !editedDuringRun else { throw TeXFailure("编译期间工程已更改，请重新编译。") }
        if let file = changedExternal { throw TeXFailure("工程外的“\(file.name)”已更新，请重新编译。") }
        let files = submissionFiles
        guard files.contains(root) else { throw TeXFailure("主文件不在工程中。") }
        for url in files {
            guard let entry = dependencies[url], url.normalized.path.hasPrefix(root.folder.path + "/") else {
                throw TeXFailure("依赖路径已变化。")
            }
            let relative = String(url.path.dropFirst(root.folder.path.count + 1))
            let target = directory.appendingPathComponent(relative)
            try fm.createDirectory(at: target.folder, withIntermediateDirectories: true)
            if let buffer = entry.contents {
                try Data(buffer.utf8).write(to: target, options: .withoutOverwriting)
            } else {
                guard let stamp = entry.stamp, FileVersion(url) == stamp else {
                    throw TeXFailure("“\(relative)”已更新，请重新编译。")
                }
                let content = try Data(contentsOf: url, options: .mappedIfSafe)
                guard FileVersion(url) == stamp else { throw TeXFailure("打包期间文档发生变化。") }
                try content.write(to: target, options: .withoutOverwriting)
            }
        }
        if changedExternal != nil { throw TeXFailure("打包期间工程外的文件发生变化。") }
    }

    func reads(_ target: URL) -> Bool {
        guard let version = FileVersion(target) else { return false }
        return recordedInputs.contains { $0.ext == "pdf" && FileVersion($0) == version }
    }
    var sourceText: String? { dependencies[source]?.contents }
    func matchesSource(_ text: String) -> Bool { SourceFile.same(sourceText, text) }

    func matches(source: URL, text: String, compiler: Compiler, main: URL?, others: [URL: String]) -> Bool {
        // A keypress normally differs from the staged buffer. Reject it
        // before touching the filesystem or walking unordered dependencies.
        guard !editedDuringRun, self.compiler == compiler, matchesSource(text),
            self.source == source.normalized,
            root == (main ?? TeXProcess.root(source, text)).normalized,
            changedExternal == nil, unsavedExternal(in: others) == nil
        else { return false }
        var buffers = [URL: String]()
        for (url, body) in others { buffers[url.normalized] = body }
        for (url, dependency) in dependencies {
            let name = url.normalized
            let buffer = (name == self.source) ? text : buffers[name]
            if !dependency.matches(url, buffer: buffer) { return false }
        }
        return true
    }
}
