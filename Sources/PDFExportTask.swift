import AppKit
import PDFKit

extension Document {
    func exportCopy(pages: IndexSet? = nil) {
        guard let r = reader, r.commitInlineIfNeeded(), let pdf = r.current, let desk else { return }
        let name: String
        if let pages {
            guard let first = pages.first, pdf.allowsCopying, !pdf.isEncrypted else {
                alert("该文档限制页面导出")
                return
            }
            name = pages.count == 1 ? "第\(first + 1)页.pdf" : "所选\(pages.count)页.pdf"
        } else {
            name = (file?.stem ?? title) + "-副本.pdf"
        }
        let count = pages?.count ?? pdf.pageCount
        let currentPage = pages == nil ? r.number : 0
        let revision = r.identity
        guard
            let (url, options) = choosePDFSave(
                name, folder: sample ? nil : file?.folder, pageCount: count,
                currentPage: currentPage, defaultAllPages: pages != nil && count > 1)
        else { return }
        guard revision == r.identity, r.current === pdf else {
            alert("文稿已更新，请检查后重新导出")
            return
        }
        let snapshot = r.drawing
        let batch = options.allPages && count > 1 && [.png, .jpeg].contains(options.format)
        let target = batch ? url.deletingPathExtension() : url
        let output: ExportDestination
        do {
            guard url.ext == options.format.ext || (options.format == .jpeg && url.ext == "jpeg")
            else { throw TeXFailure("扩展名与所选格式不匹配。") }
            output = try ExportDestination(target, in: desk, directory: batch)
            try FileSafety.validateExport(options, for: pdf, bytes: snapshot.base)
        } catch {
            pretty(error)
            return
        }

        let progress = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 310, height: 16))
        progress.isIndeterminate = !batch
        progress.maxValue = Double(count)
        let panel = PromptDialog(
            "正在导出" + target.name, "", buttons: ["在后台继续"], visible: WindowLayout.visible,
            accessory: progress)
        desk.window.beginSheet(panel.window)
        progress.startAnimation(nil)
        output.start(in: desk) { stage in
            let bytes = try snapshot.exportBytes(pages: pages)
            // A password-protected original must stay byte-for-byte intact.
            // Reopening it here would produce a locked, zero-page document.
            if pages == nil, options.format == .pdf, options.quality == .original {
                try bytes.write(to: stage, options: .withoutOverwriting)
                return
            }
            guard let copy = PDFDocument(data: bytes), copy.pageCount == count else {
                throw TeXFailure("导出页数与选择不符。")
            }
            try PDFExporter.write(
                bytes: bytes, document: copy, currentPage: currentPage, to: stage, options: options
            ) { n in
                DispatchQueue.main.async { progress.doubleValue = Double(n) }
            }
        } completion: { _ in
            if let parent = panel.window.sheetParent { parent.endSheet(panel.window) }
            progress.stopAnimation(nil)
        }
    }
}

extension DrawingSnapshot {
    /// Copy only selected pages from a private PDF. Pending marks are immutable
    /// and keep the page indices of the snapshot, even if editing continues.
    func exportBytes(pages: IndexSet?) throws -> Data {
        guard let pages else { return try encoded() }
        guard !pages.isEmpty, let doc = PDFDocument(data: base), doc.allowsCopying, !doc.isEncrypted,
            let last = pages.last, last < doc.pageCount
        else { throw TeXFailure("无法导出所选页面。") }
        for mark in marks where pages.contains(mark.page) {
            guard mark.apply(to: doc) != nil else { throw TeXFailure("无法导出新增图形。") }
        }
        let selection = PDFDocument()
        for index in pages {
            guard let page = doc.page(at: index), let copy = page.copy() as? PDFPage,
                copy.annotations.count == page.annotations.count
            else { throw TeXFailure("无法复制第\(index + 1)页。") }
            selection.insert(copy, at: selection.pageCount)
        }
        guard let bytes = selection.dataRepresentation() else { throw TeXFailure("页面导出失败。") }
        return bytes
    }
}
