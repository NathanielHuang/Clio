import AppKit

/// Compact floating formatting toolbar shown strictly when text is selected
/// during in-place PDF paragraph editing.
final class LocalFormatBar: Surface {
    weak var session: EditSession?
    private let fontButton = Tool("chevron.down", "", "字体") {}
    private let minusButton = Tool("minus", "", "减小字号") {}
    private let sizeLabel = label("", 11.5, .medium)
    private let plusButton = Tool("plus", "", "增大字号") {}
    private let boldButton = Tool("bold", "", "粗体") {}
    private let italicButton = Tool("italic", "", "斜体") {}
    private let colorButton = Tool("circle.fill", "", "文字颜色") {}
    private let alignButton = Tool("text.alignleft", "", "对齐方式") {}

    private var activeFont: NSFont = .systemFont(ofSize: 12)
    private var activeColor: NSColor = paperInk
    private var activeAlignment: NSTextAlignment = .left

    init(_ session: EditSession) {
        self.session = session
        super.init(.controlBackgroundColor, 9)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 0.7
        layer?.borderColor = NSColor.separatorColor.cgColor
        shadow = NSShadow()
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.14
        layer?.shadowOffset = CGSize(width: 0, height: -2)
        layer?.shadowRadius = 6

        fontButton.image = systemIcon("chevron.down", 9.5)
        fontButton.imagePosition = .imageTrailing
        fontButton.normal = NSColor.labelColor.withAlphaComponent(0.05)
        fontButton.handler = { [weak self] in self?.showFontMenu() }

        minusButton.handler = { [weak self] in self?.adjustSize(-1) }
        plusButton.handler = { [weak self] in self?.adjustSize(1) }
        sizeLabel.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        sizeLabel.alignment = .center
        sizeLabel.wide(30)

        boldButton.handler = { [weak self] in self?.toggleBold() }
        italicButton.handler = { [weak self] in self?.toggleItalic() }
        colorButton.handler = { [weak self] in self?.showColorMenu() }
        alignButton.handler = { [weak self] in self?.showAlignMenu() }

        let controls: [NSView] = [
            fontButton, separator(true),
            minusButton, sizeLabel, plusButton, separator(true),
            boldButton, italicButton, separator(true),
            colorButton, alignButton,
        ]
        for case let b as Tool in controls { b.sharesBaseline = true }
        let bar = row(controls, gap: 2)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 0, right: 6)
        fill(bar)
        frame = CGRect(x: 0, y: 0, width: 292, height: 34)
    }
    required init?(coder: NSCoder) { fatalError() }

    func sync(font: NSFont, color: NSColor, alignment: NSTextAlignment) {
        activeFont = font
        activeColor = color
        activeAlignment = alignment
        let family = font.familyName ?? ""
        let short: String
        switch family {
        case "FandolSong": short = "Fandol宋"
        case "FandolHei": short = "Fandol黑"
        case "FandolKai": short = "Fandol楷"
        case "FandolFang": short = "Fandol仿"
        case "PingFang SC": short = "苹方"
        case "Songti SC": short = "宋体"
        case "Heiti SC": short = "黑体"
        case "Kaiti SC": short = "楷体"
        case "STFangsong": short = "仿宋"
        default: short = family.isEmpty || family.hasPrefix(".") ? "字体" : String(family.prefix(10))
        }
        fontButton.title = short
        fontButton.style()
        fontButton.invalidateIntrinsicContentSize()

        let pt = (font.pointSize * 10).rounded() / 10
        sizeLabel.stringValue =
            abs(pt - pt.rounded()) < 0.05
            ? String(format: "%.0f", pt.rounded()) : String(format: "%.1f", pt)

        let traits = NSFontManager.shared.traits(of: font)
        boldButton.chosen = traits.contains(.boldFontMask) || font.fontName.lowercased().contains("bold")
        italicButton.chosen =
            traits.contains(.italicFontMask) || font.fontName.lowercased().contains("italic")
        colorButton.tint = color
        colorButton.image = systemIcon("circle.fill", 11)
        let sym =
            alignment == .center
            ? "text.aligncenter"
            : alignment == .right
                ? "text.alignright"
                : alignment == .justified ? "text.justify" : "text.alignleft"
        alignButton.image = systemIcon(sym, 12.5)
        alignButton.style()

        let fitting = fittingSize
        let width = max(258, ceil(fitting.width) + 2)
        if abs(frame.width - width) > 1 {
            setFrameSize(NSSize(width: width, height: 34))
        }
    }

    private func showFontMenu() {
        let size = activeFont.pointSize
        let bold = boldButton.chosen
        let italic = italicButton.chosen
        var options = [(String, String)]()
        if let orig = session?.draft?.paragraph?.cjkFont?.familyName {
            options.append(("原文中文字体", orig))
        }
        if let origL = session?.draft?.paragraph?.latinFont?.familyName,
            !options.contains(where: { $0.1 == origL })
        {
            options.append(("原文西文字体", origL))
        }
        options += [
            ("宋体", "Songti SC"), ("黑体", "Heiti SC"), ("楷体", "Kaiti SC"),
            ("仿宋", "STFangsong"), ("苹方", "PingFang SC"),
            ("Times New Roman", "Times New Roman"), ("Helvetica", "Helvetica"),
            ("Menlo", "Menlo"),
        ]
        var seen = Set<String>()
        popup(
            fontButton,
            options.compactMap { (label, family) in
                guard seen.insert(family).inserted,
                    let base = NSFont(name: family, size: size)
                        ?? TeXFace.load(family, size: size)
                        ?? NSFontDescriptor(fontAttributes: [.family: family])
                        .matchingFontDescriptors(withMandatoryKeys: [.family]).first
                        .flatMap({ NSFont(descriptor: $0, size: size) })
                else { return nil }
                let styled = FontScripts.styled(base, bold: bold, italic: italic)
                return (label, { [weak self] in self?.session?.applyLocalFont(styled) })
            })
    }

    private func adjustSize(_ delta: CGFloat) {
        let nextSize = max(3, min(512, activeFont.pointSize.rounded() + delta))
        session?.applyLocalFont(NSFontManager.shared.convert(activeFont, toSize: nextSize))
    }

    private func toggleBold() {
        let mgr = NSFontManager.shared
        let isBold = boldButton.chosen
        if let family = activeFont.familyName, ["FandolSong", "FandolHei"].contains(family),
            let face = TeXFace.load(family + (isBold ? "-Regular" : "-Bold"), size: activeFont.pointSize)
        {
            session?.applyLocalFont(face)
            return
        }
        let next =
            isBold
            ? mgr.convert(activeFont, toNotHaveTrait: .boldFontMask)
            : mgr.convert(activeFont, toHaveTrait: .boldFontMask)
        session?.applyLocalFont(next)
    }

    private func toggleItalic() {
        let mgr = NSFontManager.shared
        let isItalic = italicButton.chosen
        let next =
            isItalic
            ? mgr.convert(activeFont, toNotHaveTrait: .italicFontMask)
            : mgr.convert(activeFont, toHaveTrait: .italicFontMask)
        session?.applyLocalFont(next)
    }

    private func showColorMenu() {
        session?.reader.palette.colorMenu(current: activeColor).presentBelow(colorButton)
    }

    private func showAlignMenu() {
        popup(
            alignButton,
            [
                ((activeAlignment == .left ? "✓  " : "") + "左对齐", { [weak self] in
                    self?.session?.applyLocalAlignment(.left)
                }),
                ((activeAlignment == .center ? "✓  " : "") + "居中", { [weak self] in
                    self?.session?.applyLocalAlignment(.center)
                }),
                ((activeAlignment == .right ? "✓  " : "") + "右对齐", { [weak self] in
                    self?.session?.applyLocalAlignment(.right)
                }),
                ((activeAlignment == .justified ? "✓  " : "") + "两端对齐", { [weak self] in
                    self?.session?.applyLocalAlignment(.justified)
                }),
            ])
    }
}
