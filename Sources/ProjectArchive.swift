import AppKit
import UniformTypeIdentifiers

enum ProjectArchive {
    static func run(_ executable: String, _ args: [String], in folder: URL) throws
        -> Data
    {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["COPYFILE_DISABLE"] = "1"
        process.environment = environment
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw TeXFailure("打包失败，请检查文件和磁盘空间。")
        }
        return data
    }
    static func temporary<T>(_ work: (URL) throws -> T) throws -> T {
        let url = fm.temporaryDirectory.appendingPathComponent("Clio-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(
            at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: url) }
        return try work(url)
    }
    static func archive(_ product: TeXProduct, to destination: URL) throws {
        try temporary { folder in
            let stage = folder.appendingPathComponent("contents", isDirectory: true)
            try product.inputs.stageSubmission(at: stage)
            let bbl = product.root.stem + ".bbl"
            if let data = product.snapshot.bibliography {
                try data.write(to: stage.appendingPathComponent(bbl), options: .atomic)
            }
            let zip = folder.appendingPathComponent("submission.zip")
            _ = try run("/usr/bin/zip", ["-q", "-X", "-r", zip.path, "."], in: stage)
            _ = try run("/usr/bin/unzip", ["-tq", zip.path], in: folder)
            try Data(contentsOf: zip, options: .mappedIfSafe).write(to: destination, options: .atomic)
        }
    }
}

#if !CLIO_TEX_TESTS
extension Document {
    func packageProject() {
        guard let editor, editor.exportReady, let product = editor.product, let desk else {
            alert("请先成功编译当前工程")
            return
        }
        var list = product.inputs.submissionFiles.map {
            String($0.path.dropFirst(product.directory.path.count + 1))
        }
        let references = product.root.stem + ".bbl"
        if product.snapshot.bibliography != nil && !list.contains(references) { list.append(references) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = product.root.stem + ".zip"
        panel.prompt = "打包工程"
        panel.directoryURL = sample ? nil : product.directory
        let outside = product.inputs.externalInputs
        panel.message = outside.isEmpty
            ? "共\(list.count)个文件，仅包含工程目录内的依赖。"
            : "共\(list.count)个文件，另有\(outside.count)个工程外依赖不会打包。"
        if !outside.isEmpty {
            list.append("\n未打包的工程外依赖")
            list += outside.map { ($0.normalized.path as NSString).abbreviatingWithTildeInPath }
        }
        let visible = desk.window.screen?.visibleFrame ?? WindowLayout.visible
        panel.accessoryView = WindowLayout.details(
            list.joined(separator: "\n"),
            width: min(390, visible.width * 0.6), height: min(130, max(46, visible.height - 530)))
        guard panel.runModal() == .OK, let target = panel.url else { return }
        guard editor.exportReady, editor.product?.snapshot === product.snapshot else {
            alert("请重新编译后打包")
            return
        }
        do {
            let output = try ExportDestination(target, in: desk)
            output.start(in: desk) { stage in
                try ProjectArchive.archive(product, to: stage)
            } completion: { saved in
                if saved { NSWorkspace.shared.activateFileViewerSelecting([target]) }
            }
        } catch { pretty(error) }
    }
}
#endif
