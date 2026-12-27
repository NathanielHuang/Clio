import AppKit
import PDFKit
import WebKit

@MainActor func checkTeXSave(_ desk: Desk, _ qa: URL) async throws {
    let folder = qa.appendingPathComponent(UUID().uuidString, isDirectory: true)
    let chapter = folder.appendingPathComponent("chapters", isDirectory: true)
    try fm.createDirectory(at: chapter, withIntermediateDirectories: true)
    let main = folder.appendingPathComponent("paper.tex")
    let source = chapter.appendingPathComponent("part.tex")
    let output = folder.appendingPathComponent("paper.pdf")
    defer {
        UserDefaults.standard.removeObject(forKey: "tex-pdf:" + output.path)
        try? fm.removeItem(at: folder)
    }
    try "\\documentclass{article}\n\\begin{document}\n\\input{chapters/part}\n\\end{document}\n"
        .write(to: main, atomically: true, encoding: .utf8)
    func text(_ body: String) -> String { "% !TEX root = ../paper.tex\n\(body)\n" }
    try text("Alpha").write(to: source, atomically: true, encoding: .utf8)
    guard let doc = desk.open(source), let editor = doc.editor else {
        throw TeXFailure("open chapter")
    }
    defer { desk.removeClosedDocument(doc) }
    func wait(_ label: String, until condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        throw TeXFailure("timeout \(label) \(editor.issue)")
    }
    func change(_ body: String) async throws {
        let value = text(body)
        _ = try await editor.web.evaluateJavaScript(
            "clio.replaceRangeText(0,\(editor.text.utf16.count),\(json(value)))")
        try await wait("editor change") { editor.text == value }
    }
    func contains(_ body: String) -> Bool {
        guard let data = try? Data(contentsOf: output) else { return false }
        return PDFDocument(data: data)?.string?.contains(body) == true
    }
    func finished() -> Bool { !doc.dirty && !editor.busy && editor.pdfSave == nil }
    func startSave(_ body: String) async throws {
        try await change(body)
        doc.saveInteractive()
        try await wait("save \(body)") { !doc.dirty && doc.savedText == text(body) }
    }

    editor.compiler = .pdf
    editor.live = true
    editor.build()
    try await wait("initial build") { editor.ready && !editor.busy }
    guard let first = editor.product else { throw TeXFailure("compile chapter \(editor.issue)") }
    test(FileVersion(output) == nil, "ordinary TeX builds leave the project PDF alone")
    doc.saveInteractive()
    try await wait("cached save") { finished() && FileVersion(output) != nil }
    test(contains("Alpha") && editor.product?.snapshot === first.snapshot &&
        !fm.fileExists(atPath: chapter.appendingPathComponent("part.pdf").path),
        "⌘S reuses the matching preview and publishes only the main PDF")
    let version = FileVersion(output)
    doc.saveInteractive()
    try await Task.sleep(nanoseconds: 200_000_000)
    try await wait("unchanged save") { finished() }
    test(FileVersion(output) == version, "saving an identical PDF preserves its file identity")

    let project = try String(contentsOf: main, encoding: .utf8)
    try project.replacingOccurrences(of: "\\input", with: "Updated \\input")
        .write(to: main, atomically: true, encoding: .utf8)
    doc.saveInteractive()
    try await wait("changed main file") { finished() && contains("Updated") }
    test(contains("Alpha"), "a saved chapter rebuilds when another project input changes")

    try await change("InFlight")
    editor.runner.queue.suspend()
    editor.build()
    let token = editor.buildToken
    doc.saveInteractive()
    do { try await wait("join live build") { !doc.dirty && editor.pdfSave != nil } }
    catch { editor.runner.queue.resume(); throw error }
    editor.runner.queue.resume()
    try await wait("shared build") { finished() }
    test(contains("InFlight") && editor.buildToken == token, "⌘S shares a matching build in progress")

    // Hold the actual compiler queue until the next edit has reached Swift.
    editor.runner.queue.suspend()
    do {
        try await startSave("Bravo")
        try await change("Charlie")
    } catch { editor.runner.queue.resume(); throw error }
    editor.runner.queue.resume()
    try await wait("snapshot, then live build") {
        editor.pdfSave == nil && editor.exportReady && editor.product?.inputs.matchesSource(text("Charlie")) == true
    }
    test(contains("Bravo") && (try? String(contentsOf: source, encoding: .utf8)) == text("Bravo")
        && doc.dirty, "typing during a save changes the preview but never the saved PDF")
    let beforeFailure = FileVersion(output)
    try await startSave("\\undefinedCommandForClio")
    try await wait("failed build") { finished() && !editor.issue.isEmpty }
    test(FileVersion(output) == beforeFailure && contains("Bravo")
        && (try? String(contentsOf: source, encoding: .utf8)) == text("\\undefinedCommandForClio"),
        "TeX failure saves the source and keeps the last successful PDF")
    try await change("Delta")
    try await wait("live recovery") { editor.exportReady }
    test(FileVersion(output) == beforeFailure, "a live recovery cannot publish a failed save")

    editor.runner.queue.suspend()
    do {
        try await startSave("Echo")
        try await startSave("Foxtrot")
    } catch { editor.runner.queue.resume(); throw error }
    editor.runner.queue.resume()
    try await wait("newest save") { finished() }
    test(contains("Foxtrot") && editor.exportReady, "newest ⌘S wins over an older queued compile")

    let beforeRapidFailure = FileVersion(output)
    editor.runner.queue.suspend()
    do {
        try await startSave("Obsolete")
        try await startSave("\\undefinedNewerSave")
    } catch { editor.runner.queue.resume(); throw error }
    editor.runner.queue.resume()
    try await wait("failed newer save") { finished() && !editor.issue.isEmpty }
    test(FileVersion(output) == beforeRapidFailure && contains("Foxtrot"),
        "a superseded result stays unpublished even if the newest compile fails")

    guard let view = desk.open(output), let reader = view.reader else { throw TeXFailure("open saved PDF") }
    defer { desk.removeClosedDocument(view) }
    desk.activate(doc)
    try await startSave("Golf")
    try await wait("refresh open PDF") { finished() && !view.refreshing }
    test(reader.current?.string?.contains("Golf") == true && !view.changedOnDisk,
        "a clean open PDF reloads the new project version")
    guard let stamp = doc.diskVersion else { throw TeXFailure("missing chapter version") }
    let request = TeXPDFSave(TeXBuild(editor, source: source), in: doc, version: stamp)
    reader.identity = UUID()
    test((try? request.protectedTabs()) == nil, "a dirty PDF in another tab blocks publication")
    reader.identity = reader.savedID
    try first.data.write(to: output, options: .atomic)
    test((try? request.protectedTabs()) == nil && contains("Alpha"),
        "a replacement on disk wins over a pending PDF save")
    let files = try fm.contentsOfDirectory(atPath: folder.path)
    test(Set(files) == ["paper.tex", "paper.pdf", "chapters"], "save leaves no auxiliary or staged project files")
}
