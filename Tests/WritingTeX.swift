// ./build.sh --check tex
#if CLIO_TEX_TESTS
    import Foundation
    import PDFKit

    @main struct WritingTeXChecks {
        // Check the bytes in the actual ZIP against the displayed PDF. A successful
        // compiler exit or a matching buffer stamp alone cannot establish that.
        static func checkSubmission(_ compiler: Compiler, in directory: URL) throws {
            let engine = TeXProcess()
            let main = directory.appendingPathComponent("paper.tex")
            let chapter = directory.appendingPathComponent("chapters/body.tex")
            let peer = chapter.folder.appendingPathComponent("peer.tex")
            let bib = directory.appendingPathComponent("refs.bib")
            let archive = directory.appendingPathComponent("paper.zip")
            let disk = "% !TEX root = ../paper.tex\nOriginal."
            let draft = disk.replacingOccurrences(of: "Original", with: "Newest")
            let library = #"@book{item,author={Name, X.},title={Orange},year={2025},publisher={Press}}"#
            let updated = library.replacingOccurrences(of: "Orange", with: "Pear")
            let text = #"""
                \documentclass{article}
                \begin{document}
                \input{./chapters/body}
                \input{./chapters/peer}
                See \cite{item}.
                \bibliographystyle{plain}
                \bibliography{refs}
                \end{document}
                """#
            try text.write(to: main, atomically: true, encoding: .utf8)
            try disk.write(to: chapter, atomically: true, encoding: .utf8)
            try "Sibling.".write(to: peer, atomically: true, encoding: .utf8)
            try library.write(to: bib, atomically: true, encoding: .utf8)
            func require(_ ok: Bool, _ description: String) throws {
                if !ok { throw TeXFailure("\(compiler.rawValue) · \(description)") }
            }
            func contents(_ name: String) throws -> String {
                let bytes = try ProjectArchive.run("/usr/bin/unzip", ["-p", archive.path, name], in: directory)
                return String(decoding: bytes, as: UTF8.self)
            }
            func verify(_ product: TeXProduct, _ title: String, _ chapterText: String) throws {
                let pdf = PDFDocument(data: product.data)?.string ?? ""
                try ProjectArchive.archive(product, to: archive)
                try require(pdf.contains(title), "PDF参考文献与当前文献库不一致")
                try require(pdf.contains(chapterText.components(separatedBy: "\n").last!), "PDF未使用当前章节")
                try require(pdf.contains("Sibling."), "相邻的磁盘章节未读取")
                try require(try contents("chapters/body.tex") == chapterText, "ZIP中的章节与预览不一致")
                try require(try contents("chapters/peer.tex") == "Sibling.", "ZIP缺少相邻章节")
                try require(try contents("refs.bib").contains(title), "ZIP文献库未更新")
                try require(try contents("paper.bbl").contains(title), "ZIP参考文献未更新")
            }
            let initial = try engine.build(source: main, text: text, compiler: compiler)
            try verify(initial, "Orange", disk)
            let drafts = [chapter: draft, bib: updated]
            let child = try engine.build(source: chapter, text: draft, compiler: compiler, others: drafts)
            try verify(child, "Pear", draft)
            try require(
                child.inputs.matches(
                    source: chapter, text: draft, compiler: compiler, main: nil, others: drafts), "子文件被误判为过期")
            try require(
                child.forward(2)?.0 == 0 && child.backward(0, 150, 130)?.0 == chapter.normalized,
                "相对路径SyncTeX跳转")
            let parent = try engine.build(source: main, text: text, compiler: compiler, others: drafts)
            try verify(parent, "Pear", draft)
            try require(
                parent.inputs.matches(source: main, text: text, compiler: compiler, main: nil, others: drafts),
                "主文件被误判为过期")
            let next = updated.replacingOccurrences(of: "Pear", with: "Plum")
            let modified = [chapter: draft, bib: next]
            try require(
                !parent.inputs.matches(
                    source: main, text: text, compiler: compiler, main: nil, others: modified), "旧文献预览仍允许导出")
            let revised = try engine.build(source: main, text: text, compiler: compiler, others: modified)
            try verify(revised, "Plum", draft)
            try require(try String(contentsOf: chapter, encoding: .utf8) == disk, "编译改写了章节原件")
            try require(try String(contentsOf: bib, encoding: .utf8) == library, "编译改写了文献库原件")
            let restored = try engine.build(source: main, text: text, compiler: compiler)
            try verify(restored, "Orange", disk)
            let without = #"\documentclass{article}\begin{document}Removed.\end{document}"#
            let removed = try engine.build(source: main, text: without, compiler: compiler)
            try ProjectArchive.archive(removed, to: archive)
            let files = try ProjectArchive.run("/usr/bin/unzip", ["-Z1", archive.path], in: directory)
            try require(
                removed.snapshot.bibliography == nil
                    && String(decoding: files, as: UTF8.self).split(separator: "\n") == ["paper.tex"],
                "删除文献后首次打包仍含旧文件")
            print("\(compiler.rawValue) 章节草稿、文献连续更新、回退、SyncTeX和ZIP内容验证通过。")
            if compiler == .pdf {
                let relative = text.replacingOccurrences(of: "{refs}", with: "{./refs}")
                let explicit = try engine.build(
                    source: main, text: relative, compiler: compiler, others: drafts)
                try verify(explicit, "Pear", draft)
                if TeXProcess.resolveTool("biber") != nil,
                    try TeXProcess.run("kpsewhich", ["biblatex.sty"], directory).0 == 0
                {
                    let biber = #"""
                        \documentclass{article}
                        \usepackage[backend=biber]{biblatex}
                        \addbibresource{refs.bib}
                        \begin{document}
                        \input{./chapters/body}
                        \input{./chapters/peer}
                        See \cite{item}.
                        \printbibliography
                        \end{document}
                        """#
                    let result = try engine.build(
                        source: main, text: biber, compiler: compiler, others: modified)
                    try verify(result, "Plum", draft)
                    let again = try engine.build(source: main, text: biber, compiler: compiler, others: drafts)
                    try verify(again, "Pear", draft)
                    print("Biber文献草稿、预览和ZIP内容验证通过。")
                }
                // An absolute path bypasses the working copy. A successful TeX
                // exit must not allow the mismatched draft to enter a ZIP.
                let absolute = #"\documentclass{article}\begin{document}\input{\#(chapter.path)}\end{document}"#
                do {
                    _ = try engine.build(source: main, text: absolute, compiler: compiler, others: drafts)
                    throw TeXFailure("引用磁盘章节时仍接受了不匹配的草稿")
                } catch let failure as TeXFailure where failure.message.contains("磁盘版本") {
                    print("绕过草稿的绝对路径已拦截。")
                }
            }
        }
        static func main() {
            do { try run() } catch {
                print("TeX检查未通过", error.localizedDescription)
                exit(1)
            }
        }
        static func run() throws {
            let directory = URL(fileURLWithPath: fm.currentDirectoryPath)
                .normalized.appendingPathComponent(".build/writelab/fixture-" + UUID().uuidString)
            let chapter = directory.appendingPathComponent("chapters/part.tex")
            let main = directory.appendingPathComponent("main.tex")
            let sibling = directory.appendingPathComponent("other.tex")
            try fm.createDirectory(at: chapter.folder, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: directory) }
            for compiler in Compiler.allCases {
                try checkSubmission(compiler, in: directory)
            }
            let text = #"""
                \documentclass{article}
                \begin{document}
                \input{chapters/part}
                \end{document}
                """#
            let body = "% !TEX root = ../main.tex\nLocal changes in the child file."
            try text.write(to: main, atomically: true, encoding: .utf8)
            try "% !TEX root = ../main.tex\nSaved text.".write(to: chapter, atomically: true, encoding: .utf8)
            let engine = TeXProcess()
            let child = try engine.build(source: chapter, text: body, compiler: .xe)
            precondition(child.root == main.normalized)
            precondition(
                child.inputs.matches(source: chapter, text: body, compiler: .xe, main: nil, others: [:]))
            precondition(
                !child.inputs.matches(source: chapter, text: body + "!", compiler: .xe, main: nil, others: [:]))
            precondition(
                !child.inputs.matches(source: chapter, text: body, compiler: .pdf, main: nil, others: [:]))

            let disk = try engine.build(source: main, text: text, compiler: .xe)
            let edit = try engine.build(source: main, text: text, compiler: .xe, others: [chapter: body])
            func current(_ product: TeXProduct, _ buffers: [URL: String] = [:], root: URL? = nil) -> Bool {
                product.inputs.matches(source: main, text: text, compiler: .xe, main: root, others: buffers)
            }
            precondition(current(disk))
            precondition(!current(disk, [chapter: body]))
            precondition(current(edit, [chapter: body]))
            let package = directory.appendingPathComponent("package")
            try edit.inputs.stageSubmission(at: package)
            let stagedChapter = try String(
                contentsOf: package.appendingPathComponent("chapters/part.tex"), encoding: .utf8)
            precondition(
                stagedChapter == body
                    && !fm.fileExists(atPath: package.appendingPathComponent("other.tex").path))
            let incremental = try engine.build(source: main, text: text, compiler: .xe, others: [chapter: body])
            precondition(incremental.data == edit.data)
            let changedText = body + "\nIncremental update."
            let changed = try engine.build(
                source: main, text: text, compiler: .xe, others: [chapter: changedText])
            precondition(changed.data != incremental.data)
            precondition(!current(edit))
            try body.write(to: chapter, atomically: true, encoding: .utf8)
            precondition(current(edit))
            precondition(!current(disk))
            precondition(current(edit, [sibling: "unrelated text"]))
            precondition(!current(edit, root: sibling))
            try (text + "\n% External change").write(to: main, atomically: true, encoding: .utf8)
            precondition(!current(edit))
            try text.write(to: main, atomically: true, encoding: .utf8)
            precondition(current(edit))

            for compiler in [Compiler.pdf, Compiler.lua] {
                let other = try engine.build(source: main, text: text, compiler: compiler)
                precondition(
                    other.inputs.matches(source: main, text: text, compiler: compiler, main: nil, others: [:]))
                precondition(other.forward(2)?.0 == 0)
            }
            precondition(edit.pdf != disk.pdf && (try? Data(contentsOf: disk.pdf)) == disk.data)
            precondition(disk.forward(2)?.0 == 0)
            let demo = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Examples/圆柱绕流.tex")
            let source = try String(contentsOf: demo, encoding: .utf8)
            let last = try engine.build(source: demo, text: source, compiler: .xe)
            precondition(last.inputs.matches(source: demo, text: source, compiler: .xe, main: nil, others: [:]))
            precondition(last.forward(42)?.0 == 1)
            precondition(last.backward(1, 135, 118)?.0 == demo.normalized)
            do {
                _ = try engine.build(source: demo, text: "\\invalidClioControl\n" + source, compiler: .xe)
                preconditionFailure("invalid command unexpectedly compiled")
            } catch is TeXFailure {
                precondition((try? Data(contentsOf: last.pdf)) == last.data)
            }
            // A real submission includes referenced assets and bibliography files,
            // even when the command was issued from another tab in this folder.
            let figure = directory.appendingPathComponent("figure.pdf")
            let bib = directory.appendingPathComponent("references.bib")
            let author = #"""
                \documentclass{article}
                \usepackage{graphicx}
                \begin{document}
                \includegraphics[width=2cm]{figure.pdf}
                \cite{ref1}
                \bibliographystyle{plain}
                \bibliography{references}
                \end{document}
                """#
            try author.write(to: main, atomically: true, encoding: .utf8)
            try last.data.write(to: figure)
            try "@book{ref1, author={A. Author}, title={Testing}, year={2026}, publisher={Press}}".write(
                to: bib, atomically: true, encoding: .utf8)
            try "Do not include".write(to: sibling, atomically: true, encoding: .utf8)
            let packageRun = try engine.build(
                source: sibling, text: "Unrelated draft", compiler: .pdf, main: main)
            let names = packageRun.inputs.submissionFiles.map(\.name)
            print("投稿文件", names)
            precondition(names.contains(main.name) && names.contains(bib.name) && names.contains(figure.name))
            precondition(!names.contains(sibling.name) && !names.contains(chapter.name))
            precondition(packageRun.snapshot.bibliography?.isEmpty == false)
            let stage = directory.appendingPathComponent("submission")
            try packageRun.inputs.stageSubmission(at: stage)
            let mainCopy = stage.appendingPathComponent(main.name)
            let again = try engine.build(source: mainCopy, text: author, compiler: .pdf)
            precondition(!again.data.isEmpty)
            // The compiler follows a project link to a file outside the root.
            // Its version must affect export, but its bytes never enter a ZIP.
            let linked = stage.appendingPathComponent("linked.tex")
            try fm.createSymbolicLink(at: linked, withDestinationURL: sibling)
            let withLink = #"\documentclass{article}\begin{document}\input{linked.tex}\end{document}"#
            let tracked = try engine.build(source: mainCopy, text: withLink, compiler: .pdf).inputs
            func matchesLink(_ buffers: [URL: String] = [:]) -> Bool {
                tracked.matches(source: mainCopy, text: withLink, compiler: .pdf, main: nil, others: buffers)
            }
            precondition(matchesLink() && !matchesLink([sibling: "changed draft"]))
            precondition(tracked.externalInputs.map(\.normalized) == [sibling.normalized])
            let copy = directory.appendingPathComponent("copy")
            try tracked.stageSubmission(at: copy)
            precondition((try? fm.contentsOfDirectory(atPath: copy.path)) == [mainCopy.name])
            try "Revised external source".write(to: sibling, atomically: true, encoding: .utf8)
            precondition(!matchesLink())
            let stale = directory.appendingPathComponent("stale")
            precondition((try? tracked.stageSubmission(at: stale)) == nil && !fm.fileExists(atPath: stale.path))
            print("外部文件变更与打包隔离检查通过")
            let latexRoot = directory.appendingPathComponent("paper.latex")
            try text.write(to: latexRoot, atomically: true, encoding: .utf8)
            precondition(
                TeXProcess.root(chapter, "% !TEX root = ../paper.latex\nBody") == latexRoot.normalized)
            precondition(TeXProcess.resolveTool("latexmk") != nil)
            precondition(TeXProcess.resolveTool("nonexistent_clio_tex_tool_xyz") == nil)
            do {
                _ = try TeXProcess.run("nonexistent_clio_tex_tool_xyz", [], directory)
                preconditionFailure("missing tool unexpectedly executed")
            } catch let error as TeXFailure {
                precondition(error.message.contains("TeX"))
            }
            print("三种TeX引擎、多文件版本、双向SyncTeX和上次有效预览验证通过。")
        }
    }
#endif
