import AppKit
import ImageIO
import PDFKit
import Quartz
import UniformTypeIdentifiers

enum PDFExportFormat: Int, CaseIterable {
    case pdf = 0
    case png = 1
    case jpeg = 2
    case txt = 3

    var title: String {
        switch self {
        case .pdf: return "PDF文档"
        case .png: return "PNG图片"
        case .jpeg: return "JPEG图片"
        case .txt: return "纯文本"
        }
    }
    var ext: String {
        switch self {
        case .pdf: return "pdf"
        case .png: return "png"
        case .jpeg: return "jpg"
        case .txt: return "txt"
        }
    }
    var utType: UTType {
        switch self {
        case .pdf: return .pdf
        case .png: return .png
        case .jpeg: return .jpeg
        case .txt: return .plainText
        }
    }
}

enum PDFExportQuality: Int, CaseIterable {
    case original = 0
    case balanced = 1
    case compact = 2

    var title: String {
        switch self {
        case .original: return "原始PDF"
        case .balanced: return "均衡压缩"
        case .compact: return "高压缩"
        }
    }
}

struct PDFExportOptions {
    var format: PDFExportFormat = .pdf
    var quality: PDFExportQuality = .original
    var allPages: Bool = false
}

enum PDFExporter {
    private static func makeCompressionFilter(quality: Double, dpi: Int, maxPixels: Int) -> QuartzFilter? {
        let props: [String: Any] = [
            "Domains": ["Applications": true, "Printing": true],
            "FilterType": 1,
            "Name": "ClioCompress",
            "FilterData": [
                "ColorSettings": [
                    "ImageSettings": [
                        "Compression Quality": quality,
                        "ImageCompression": "ImageJPEGCompress",
                        "ImageScaleSettings": [
                            "ImageResolution": dpi,
                            "ImageScaleInterpolate": true,
                            "ImageSizeMax": maxPixels,
                            "ImageSizeMin": 0,
                        ],
                    ]
                ]
            ],
        ]
        return QuartzFilter(properties: props)
    }

    static func exportPDF(_ sourceBytes: Data, quality: PDFExportQuality) -> Data {
        guard quality != .original, let doc = PDFDocument(data: sourceBytes) else { return sourceBytes }
        var best = sourceBytes
        func pick(_ candidate: Data?) {
            guard let candidate, !candidate.isEmpty,
                PDFDocument(data: candidate)?.pageCount == doc.pageCount,
                candidate.count < best.count
            else { return }
            best = candidate
        }
        autoreleasepool {
            var balancedOpts: [AnyHashable: Any] = [PDFDocumentWriteOption.saveImagesAsJPEGOption: true]
            if let f = makeCompressionFilter(quality: 0.72, dpi: 150, maxPixels: 2000) {
                balancedOpts["QuartzFilter"] = f
            }
            pick(doc.dataRepresentation(options: balancedOpts))
        }
        if quality == .compact {
            autoreleasepool {
                var compactOpts: [AnyHashable: Any] = [PDFDocumentWriteOption.saveImagesAsJPEGOption: true]
                if let f = makeCompressionFilter(quality: 0.38, dpi: 96, maxPixels: 1200) {
                    compactOpts["QuartzFilter"] = f
                }
                pick(doc.dataRepresentation(options: compactOpts))
            }
        }
        return best
    }

    static func exportImage(
        _ doc: PDFDocument, page index: Int, format: PDFExportFormat, quality: PDFExportQuality,
        region: CGRect? = nil
    ) -> Data? {
        guard format == .png || format == .jpeg, index >= 0, index < doc.pageCount,
            let page = doc.page(at: index)
        else { return nil }

        let targetScale: CGFloat
        switch (format, quality) {
        case (.png, .original): targetScale = 4.0
        case (.png, .balanced): targetScale = 2.0
        case (.png, .compact): targetScale = 1.33
        case (.jpeg, .original): targetScale = 3.0
        case (.jpeg, .balanced): targetScale = 2.0
        case (.jpeg, .compact): targetScale = 1.5
        default: targetScale = 2.0
        }

        let bounds = page.bounds(for: .cropBox)
        let paper = (region?.intersection(bounds) ?? bounds).applying(page.transform(for: .cropBox))
        guard !paper.isEmpty, paper.width.isFinite, paper.height.isFinite else { return nil }
        let maxSide = max(paper.width, paper.height, 1)
        let scale = min(targetScale, 8192 / maxSide)
        let width = max(1, Int((paper.width * scale).rounded()))
        let height = max(1, Int((paper.height * scale).rounded()))

        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: CGFloat(width) / max(paper.width, 1), y: CGFloat(height) / max(paper.height, 1))
        ctx.translateBy(x: -paper.minX, y: -paper.minY)
        page.draw(with: .cropBox, to: ctx)

        guard let cgImage = ctx.makeImage(),
            let out = CFDataCreateMutable(nil, 0),
            let dest = CGImageDestinationCreateWithData(out, format.utType.identifier as CFString, 1, nil)
        else { return nil }

        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale, kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format == .jpeg {
            let compression: CGFloat = quality == .original ? 0.92 : quality == .balanced ? 0.75 : 0.52
            props[kCGImageDestinationLossyCompressionQuality] = compression
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    static func exportText(_ doc: PDFDocument) -> Data {
        var data = Data()
        for index in 0..<doc.pageCount {
            autoreleasepool {
                guard let text = doc.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                    !text.isEmpty else { return }
                if !data.isEmpty { data.append(contentsOf: [10, 10]) }
                data.append(contentsOf: text.utf8)
            }
        }
        return data
    }

    static func write(
        bytes: Data, document: PDFDocument, currentPage: Int, to url: URL, options: PDFExportOptions,
        progress: (Int) -> Void = { _ in }
    ) throws {
        switch options.format {
        case .pdf:
            try exportPDF(bytes, quality: options.quality).write(to: url, options: .atomic)
        case .txt:
            try exportText(document).write(to: url, options: .atomic)
        case .png, .jpeg:
            if document.pageCount <= 1 || !options.allPages {
                guard
                    let data = exportImage(
                        document, page: currentPage, format: options.format, quality: options.quality)
                else { throw TeXFailure("无法渲染当前页面图片。") }
                try data.write(to: url, options: .atomic)
            } else {
                let folder = url
                guard !fm.fileExists(atPath: folder.path) else {
                    throw TeXFailure("“\(folder.name)”已存在，请为整组图片选择新名称。")
                }
                let temp = url.folder.appendingPathComponent(".clio-" + UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: temp, withIntermediateDirectories: false)
                defer { try? fm.removeItem(at: temp) }
                let digits = max(2, String(document.pageCount).count)
                for index in 0..<document.pageCount {
                    try autoreleasepool {
                        guard
                            let data = exportImage(
                                document, page: index, format: options.format, quality: options.quality)
                        else { throw TeXFailure("无法渲染第\(index + 1)页图片。") }
                        let fileName = String(format: "%0*d.%@", digits, index + 1, options.format.ext)
                        try data.write(to: temp.appendingPathComponent(fileName), options: .withoutOverwriting)
                        progress(index + 1)
                    }
                }
                try fm.moveItem(at: temp, to: folder)
            }
        }
    }
}

final class PDFExportAccessory: NSView {
    let formatPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let qualityPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    let rangePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let qualityRow: NSStackView
    private let rangeRow: NSStackView
    private let stack = column([], gap: 6)
    weak var panel: NSSavePanel?
    let pageCount: Int
    let currentPage: Int

    init(panel: NSSavePanel?, pageCount: Int, currentPage: Int, defaultAllPages: Bool = false) {
        self.panel = panel
        self.pageCount = max(1, pageCount)
        self.currentPage = max(0, min(max(1, pageCount) - 1, currentPage))

        for item in PDFExportFormat.allCases { formatPopup.addItem(withTitle: item.title) }
        for item in PDFExportQuality.allCases { qualityPopup.addItem(withTitle: item.title) }
        rangePopup.addItem(withTitle: "当前页（第\(self.currentPage + 1)页）")
        rangePopup.addItem(withTitle: "全部页面（共\(self.pageCount)页）")
        if defaultAllPages && self.pageCount > 1 { rangePopup.selectItem(at: 1) }

        func makeRow(_ title: String, _ control: NSView) -> NSStackView {
            let lbl = label(title, 12.5, .medium, .secondaryLabelColor)
            lbl.alignment = .right
            lbl.wide(44)
            control.wide(230)
            return row([lbl, control], gap: 10)
        }
        let formatRow = makeRow("格式", formatPopup)
        qualityRow = makeRow("质量", qualityPopup)
        rangeRow = makeRow("范围", rangePopup)

        super.init(frame: NSRect(x: 0, y: 0, width: 324, height: 100))
        let padding: CGFloat = WindowLayout.visible.height < 660 ? 3 : 9
        stack.edgeInsets = NSEdgeInsets(top: padding, left: 20, bottom: padding, right: 20)
        stack.replace([formatRow, qualityRow, rangeRow])
        fill(stack)

        formatPopup.target = self
        formatPopup.action = #selector(formatChanged)
        rangePopup.target = self
        rangePopup.action = #selector(rangeChanged)
        syncRows()
    }
    required init?(coder: NSCoder) { fatalError() }

    var options: PDFExportOptions {
        PDFExportOptions(
            format: PDFExportFormat(rawValue: formatPopup.indexOfSelectedItem) ?? .pdf,
            quality: PDFExportQuality(rawValue: qualityPopup.indexOfSelectedItem) ?? .original,
            allPages: rangePopup.indexOfSelectedItem == 1)
    }

    func selectFormat(_ format: PDFExportFormat) {
        formatPopup.selectItem(at: format.rawValue)
        formatChanged()
    }

    @objc private func formatChanged() {
        let format = options.format
        panel?.allowedContentTypes = [format.utType]
        if let current = panel?.nameFieldStringValue, !current.isEmpty {
            let ext = (current as NSString).pathExtension.lowercased()
            let stem =
                ["pdf", "png", "jpg", "jpeg", "txt"].contains(ext)
                ? (current as NSString).deletingPathExtension : current
            panel?.nameFieldStringValue = (stem.isEmpty ? "导出" : stem) + "." + format.ext
        }
        syncRows()
    }

    @objc private func rangeChanged() {
        panel?.message = !rangeRow.isHidden && options.allPages ? "每页导出一张图片，存入同名文件夹。" : ""
    }
    private func syncRows() {
        let format = options.format
        let labels =
            format == .jpeg
            ? ["高清·216dpi·92%", "均衡·144dpi·75%", "精简·108dpi·52%"]
            : format == .png
                ? ["高清·288dpi", "均衡·144dpi", "精简·96dpi"]
                : PDFExportQuality.allCases.map(\.title)
        for (i, title) in labels.enumerated() { qualityPopup.item(at: i)?.title = title }
        qualityRow.isHidden = format == .txt
        rangeRow.isHidden = !(pageCount > 1 && (format == .png || format == .jpeg))
        rangeChanged()
        layoutSubtreeIfNeeded()
        frame.size = NSSize(width: 324, height: max(38, stack.fittingSize.height))
    }
}

func choosePDFSave(
    _ name: String, folder: URL?, pageCount: Int, currentPage: Int, defaultAllPages: Bool = false
) -> (URL, PDFExportOptions)? {
    let p = NSSavePanel()
    p.prompt = "导出"
    p.nameFieldStringValue = name
    p.directoryURL = folder
    p.canCreateDirectories = true
    p.allowedContentTypes = [.pdf]
    let accessory = PDFExportAccessory(
        panel: p, pageCount: pageCount, currentPage: currentPage, defaultAllPages: defaultAllPages)
    p.accessoryView = accessory
    guard p.runModal() == .OK, let url = p.url else { return nil }
    return (url, accessory.options)
}
