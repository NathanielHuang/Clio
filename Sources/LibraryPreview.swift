import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Small, in-memory paper previews. No editor, WebKit process or TeX compiler is started here.
enum LibraryPreview {
    private static let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "Clio.LibraryPreview"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()
    private static let cache: NSCache<NSString, CGImage> = {
        let cache = NSCache<NSString, CGImage>()
        cache.totalCostLimit = 16 * 1024 * 1024
        return cache
    }()
    private static let paper = CGRect(x: 0, y: 0, width: 320, height: 442)

    static func request(_ file: URL, page: Int, completion: @escaping (NSImage?) -> Void) -> Operation {
        let task = BlockOperation()
        task.addExecutionBlock { [weak task] in
            guard task?.isCancelled == false else { return }
            let bitmap = autoreleasepool { render(file, page: page) }
            DispatchQueue.main.async {
                completion(bitmap.map { NSImage(cgImage: $0, size: paper.size) })
            }
        }
        queue.addOperation(task)
        return task
    }

    private static func localDate(_ url: URL) -> Date? {
        guard
            let info = try? url.resourceValues(forKeys: [
                .isRegularFileKey, .volumeIsLocalKey, .ubiquitousItemDownloadingStatusKey,
                .contentModificationDateKey,
            ]), info.isRegularFile == true, info.volumeIsLocal != false,
            info.ubiquitousItemDownloadingStatus != .notDownloaded
        else { return nil }
        return info.contentModificationDate
    }

    private static func render(_ file: URL, page: Int) -> CGImage? {
        guard var date = localDate(file) else { return nil }
        var source = file
        if ["tex", "latex"].contains(file.ext) {
            let pdf = file.deletingPathExtension().appendingPathExtension("pdf")
            if let compiled = localDate(pdf), compiled >= date {
                source = pdf
                date = compiled
            }
        }
        let key = "\(file.ext):\(source.path):\(date.timeIntervalSinceReferenceDate):\(page)" as NSString
        if let cached = cache.object(forKey: key) { return cached }
        guard
            let cg = CGContext(
                data: nil, width: Int(paper.width), height: Int(paper.height), bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        cg.setFillColor(CGColor(gray: 1, alpha: 1))
        cg.fill(paper)
        cg.interpolationQuality = .high
        if source.ext == "pdf" {
            guard let pdf = CGPDFDocument(source as CFURL), pdf.isUnlocked,
                let sheet = pdf.page(at: min(max(page, 0), max(pdf.numberOfPages - 1, 0)) + 1)
            else { return nil }
            cg.concatenate(
                sheet.getDrawingTransform(.cropBox, rect: paper, rotate: 0, preserveAspectRatio: true))
            cg.clip(to: sheet.getBoxRect(.cropBox))
            cg.drawPDFPage(sheet)
        } else if UTType(filenameExtension: source.ext)?.conforms(to: .image) == true {
            let settings: [CFString: Any] = [
                kCGImageSourceThumbnailMaxPixelSize: Int(paper.height),
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ]
            guard let data = CGImageSourceCreateWithURL(source as CFURL, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(data, 0, settings as CFDictionary)
            else { return nil }
            let w = CGFloat(image.width)
            let h = CGFloat(image.height)
            let ratio = min(paper.width / w, paper.height / h)
            cg.draw(
                image, in: paper.insetBy(dx: (paper.width - ratio * w) / 2, dy: (paper.height - ratio * h) / 2))
        } else {
            guard let handle = try? FileHandle(forReadingFrom: source) else { return nil }
            defer { try? handle.close() }
            guard let prefix = try? handle.read(upToCount: 8192), !prefix.contains(0) else { return nil }
            drawText(
                String(decoding: prefix, as: UTF8.self),
                markdown: ["md", "markdown", "mdown"].contains(source.ext), in: cg)
        }
        guard let result = cg.makeImage() else { return nil }
        cache.setObject(result, forKey: key, cost: result.bytesPerRow * result.height)
        return result
    }

    // Use a short typeset excerpt for Markdown, and monospaced lines for other text.
    private static func drawText(_ source: String, markdown: Bool, in cg: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        cg.translateBy(x: 0, y: paper.height)
        cg.scaleBy(x: 1, y: -1)
        let inset = paper.insetBy(dx: 32, dy: 36)
        cg.clip(to: inset)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        let ink = NSColor(srgbRed: 0.15, green: 0.17, blue: 0.16, alpha: 1)
        let iris = NSColor(srgbRed: 0.43, green: 0.39, blue: 0.54, alpha: 1)
        let body = NSFont(name: "STSongti-SC-Regular", size: 10) ?? .systemFont(ofSize: 10)
        let mono = NSFont.monospacedSystemFont(ofSize: 8, weight: .regular)
        var y = inset.minY
        var equation = false
        for raw in source.components(separatedBy: .newlines) {
            if y >= inset.maxY { break }
            var line = raw
            var font = markdown ? body : mono
            var indent: CGFloat = 0
            if markdown {
                line = line.trimmingCharacters(in: .whitespaces)
                if line == "$$" {
                    equation.toggle()
                    y += 3
                    continue
                }
                let level = line.prefix { $0 == "#" }.count
                if equation {
                    font = NSFont(name: "Baskerville-Italic", size: 12) ?? body
                } else if (1...6).contains(level) && line.dropFirst(level).first == " " {
                    line = String(line.dropFirst(level + 1))
                    font = NSFont(name: "STSongti-SC-Bold", size: level == 1 ? 22 : 15) ?? body
                    if y > inset.minY { y += 5 }
                } else if line.hasPrefix(">") {
                    indent = 13
                    line = String(line.dropFirst()).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    line = "•   " + line.dropFirst(2)
                } else if line.hasPrefix("|") && line.hasSuffix("|") && line.count > 2 {
                    if line.allSatisfy({ "|-: ".contains($0) }) {
                        iris.withAlphaComponent(0.4).setFill()
                        NSRect(x: inset.minX, y: y, width: inset.width, height: 1).fill()
                        y += 4
                        continue
                    }
                    let cells = line.dropFirst().dropLast().split(
                        separator: "|", omittingEmptySubsequences: false)
                    let column = inset.width / CGFloat(cells.count)
                    for (i, cell) in cells.enumerated() {
                        let frame = NSRect(
                            x: inset.minX + CGFloat(i) * column, y: y, width: column - 2, height: 13)
                        let value = cell.trimmingCharacters(in: .whitespaces) as NSString
                        value.draw(in: frame, withAttributes: [.font: body, .foregroundColor: ink])
                    }
                    y += 15
                    continue
                }
                line = line.replacingOccurrences(of: "**", with: "").replacingOccurrences(
                    of: "\u{feff}", with: "")
            }
            if line.isEmpty {
                y += 7
                continue
            }
            let style = NSMutableParagraphStyle()
            if equation { style.alignment = .center }
            let text = NSAttributedString(
                string: line, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: style])
            let width = inset.width - indent
            let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let h = ceil(
                text.boundingRect(with: NSSize(width: width, height: inset.height), options: options).height)
            if y + h > inset.maxY && h < inset.height / 2 { break }
            if indent > 0 {
                iris.setFill()
                NSRect(x: inset.minX, y: y, width: 2.5, height: h).fill()
            }
            text.draw(with: NSRect(x: inset.minX + indent, y: y, width: width, height: h), options: options)
            y += h + (markdown ? 3 : 1)
        }
    }
}
