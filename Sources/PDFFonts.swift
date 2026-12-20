import AppKit
import CoreText
import Foundation

// MacTeX ships fonts outside macOS' font directories. Lazily index OTF/TTF files
// from the active TeX distribution once per process and register requested faces
// for this process alone.
enum TeXFace {
    private static let roots = [
        URL(fileURLWithPath: "/Library/TeX/Root/texmf-dist/fonts/opentype", isDirectory: true),
        URL(fileURLWithPath: "/Library/TeX/Root/texmf-dist/fonts/truetype", isDirectory: true),
    ]
    private static let queue = DispatchQueue(label: "clio.texfonts")
    private static var indexed = false
    private static var catalog = [String: URL]()
    private static var attempted = Set<String>()
    private static var registeredURLs = Set<URL>()

    private static func normalize(_ name: String) -> String {
        name.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    private static func ensureCatalogLocked() {
        guard !indexed else { return }
        indexed = true
        let fm = FileManager.default
        let exts = Set(["otf", "ttf"])
        for root in roots where fm.fileExists(atPath: root.path) {
            guard
                let walker = fm.enumerator(
                    at: root, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let url as URL in walker {
                let ext = url.pathExtension.lowercased()
                guard exts.contains(ext) else { continue }
                let stem = normalize(url.deletingPathExtension().lastPathComponent)
                if !stem.isEmpty && catalog[stem] == nil {
                    catalog[stem] = url
                }
            }
        }
    }

    private static func directPath(for name: String) -> URL? {
        let base = URL(
            fileURLWithPath: "/Library/TeX/Root/texmf-dist/fonts/opentype/public", isDirectory: true)
        let rel: String?
        if name.hasPrefix("Fandol") {
            rel = "fandol/" + name + ".otf"
        } else if name.hasPrefix("LM") {
            rel = "lm/" + name.lowercased() + ".otf"
        } else if name.hasPrefix("TeXGyre") {
            rel = "tex-gyre/" + name.lowercased() + ".otf"
        } else if name.hasPrefix("STIXTwo") {
            rel = "stix2-otf/" + name + ".otf"
        } else if name.hasPrefix("Libertinus") {
            rel = "libertinus-fonts/" + name + ".otf"
        } else {
            rel = nil
        }
        guard let rel else { return nil }
        let url = base.appendingPathComponent(rel)
        return FileManager.default.isReadableFile(atPath: url.path) ? url : nil
    }

    static func load(_ name: String, size: CGFloat) -> NSFont? {
        guard !name.isEmpty, name.utf8.count <= 96,
            name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
        else { return nil }
        if let existing = NSFont(name: name, size: size) { return existing }
        return queue.sync {
            if let existing = NSFont(name: name, size: size) { return existing }
            if attempted.insert(name).inserted {
                if let direct = directPath(for: name) {
                    if registeredURLs.insert(direct).inserted {
                        CTFontManagerRegisterFontsForURL(direct as CFURL, .process, nil)
                    }
                    if let font = NSFont(name: name, size: size) { return font }
                }
                ensureCatalogLocked()
                let norm = normalize(name)
                let candidates = [
                    norm,
                    norm.replacingOccurrences(of: "regular", with: ""),
                    norm.replacingOccurrences(of: "roman", with: ""),
                ].filter { !$0.isEmpty }
                var found: URL?
                for key in candidates {
                    if let exact = catalog[key] {
                        found = exact
                        break
                    }
                }
                if let url = found, registeredURLs.insert(url).inserted {
                    CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
                }
            }
            if let exact = NSFont(name: name, size: size) { return exact }
            return nil
        }
    }

    static func loadMatchingEmbedded(_ data: Data, size: CGFloat, covering text: String) -> NSFont? {
        guard data.count >= 12, data.count <= 16_000_000 else { return nil }
        let magic = data.prefix(4)
        let bytes = Array(magic)
        let isOTF = bytes == [0x4F, 0x54, 0x54, 0x4F]  // OTTO
        let isTTF = bytes == [0x00, 0x01, 0x00, 0x00] || bytes == [0x74, 0x72, 0x75, 0x65]  // true
        guard isOTF || isTTF else { return nil }
        guard let desc = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return nil }
        let ctFont = CTFontCreateWithFontDescriptor(desc, size, nil)
        let nsFont = ctFont as NSFont
        guard FontScripts.coversAll(nsFont, text: text) else { return nil }
        return nsFont
    }
}

enum FontScripts {
    enum Script: Hashable {
        case cjk, kana, hangul, latin, greek, cyrillic, arabic, mathSymbol, common
    }

    static func classify(_ scalar: Unicode.Scalar) -> Script {
        let v = scalar.value
        if (0x3400...0x9FFF).contains(v) || (0xF900...0xFAFF).contains(v)
            || (0x20000...0x2FA1F).contains(v) || (0x3000...0x303F).contains(v)
            || (0xFF00...0xFFEF).contains(v)
        {
            return .cjk
        }
        if (0x3040...0x30FF).contains(v) || (0x31F0...0x31FF).contains(v) { return .kana }
        if (0xAC00...0xD7AF).contains(v) || (0x1100...0x11FF).contains(v)
            || (0x3130...0x318F).contains(v)
        {
            return .hangul
        }
        if (0x0370...0x03FF).contains(v) || (0x1F00...0x1FFF).contains(v) { return .greek }
        if (0x0400...0x052F).contains(v) { return .cyrillic }
        if (0x0600...0x06FF).contains(v) || (0x0750...0x077F).contains(v)
            || (0xFB50...0xFDFF).contains(v) || (0xFE70...0xFEFF).contains(v)
        {
            return .arabic
        }
        if (0x2190...0x22FF).contains(v) || (0x27C0...0x27EF).contains(v)
            || (0x2980...0x2AFF).contains(v) || (0x1D400...0x1D7FF).contains(v)
        {
            return .mathSymbol
        }
        if (0x0041...0x005A).contains(v) || (0x0061...0x007A).contains(v)
            || (0x00C0...0x024F).contains(v) || (0x1E00...0x1EFF).contains(v)
        {
            return .latin
        }
        return .common
    }

    static func containsCJK(_ text: String) -> Bool {
        text.unicodeScalars.contains { classify($0) == .cjk }
    }

    static func containsEastAsian(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            let s = classify($0)
            return s == .cjk || s == .kana || s == .hangul
        }
    }

    static func isMathOnlyScalar(_ scalar: Unicode.Scalar) -> Bool {
        let s = classify(scalar)
        return s == .mathSymbol || s == .greek
    }

    static func coversAll(_ font: NSFont, text: String) -> Bool {
        let filtered = text.unicodeScalars.filter { !$0.properties.isWhitespace && $0.value != 0xFFFC }
        guard !filtered.isEmpty else { return true }
        var seen = Set<UInt32>()
        var utf16 = [UniChar]()
        utf16.reserveCapacity(min(filtered.count * 2, 256))
        for scalar in filtered {
            if !seen.insert(scalar.value).inserted { continue }
            for u in scalar.utf16 { utf16.append(u) }
            if utf16.count >= 512 { break }
        }
        guard !utf16.isEmpty else { return true }
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        let ok = CTFontGetGlyphsForCharacters(font as CTFont, utf16, &glyphs, utf16.count)
        if ok { return true }
        // CTFontGetGlyphsForCharacters fills 0 for trailing surrogate half of valid non-BMP pairs.
        var idx = 0
        while idx < utf16.count {
            if glyphs[idx] == 0 { return false }
            let code = utf16[idx]
            if (0xD800...0xDBFF).contains(code) && idx + 1 < utf16.count
                && (0xDC00...0xDFFF).contains(utf16[idx + 1])
            {
                idx += 2
            } else {
                idx += 1
            }
        }
        return true
    }

    static func applyScriptFonts(
        to attr: NSMutableAttributedString, preferredCJK: NSFont?, preferredLatin: NSFont?,
        defaultFont: NSFont
    ) {
        guard attr.length > 0, preferredCJK != nil || preferredLatin != nil else { return }
        let str = attr.string as NSString
        var cursor = 0
        let total = str.length
        let mgr = NSFontManager.shared
        while cursor < total {
            let r = str.rangeOfComposedCharacterSequence(at: cursor)
            guard r.length > 0 else { break }
            let ch = str.substring(with: r)
            if ch != "\u{FFFC}", let first = ch.unicodeScalars.first, !first.properties.isWhitespace {
                let script = classify(first)
                let targetBase: NSFont?
                switch script {
                case .cjk, .kana, .hangul: targetBase = preferredCJK
                case .latin: targetBase = preferredLatin
                default: targetBase = nil
                }
                if let targetBase,
                    let cur = attr.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont
                {
                    let traits = mgr.traits(of: cur)
                    var candidate = mgr.convert(targetBase, toSize: cur.pointSize)
                    if traits.contains(.boldFontMask) {
                        let b = mgr.convert(candidate, toHaveTrait: .boldFontMask)
                        if b.familyName == candidate.familyName { candidate = b }
                    }
                    if traits.contains(.italicFontMask) {
                        let it = mgr.convert(candidate, toHaveTrait: .italicFontMask)
                        if it.familyName == candidate.familyName { candidate = it }
                    }
                    if candidate.fontName != cur.fontName && coversAll(candidate, text: ch) {
                        attr.addAttribute(.font, value: candidate, range: r)
                    }
                }
            }
            cursor = NSMaxRange(r)
        }
    }

    static func styled(_ base: NSFont, bold: Bool, italic: Bool) -> NSFont {
        let mgr = NSFontManager.shared
        var current = base
        if bold {
            let next = mgr.convert(current, toHaveTrait: .boldFontMask)
            if next.familyName == current.familyName { current = next }
        }
        if italic {
            let next = mgr.convert(current, toHaveTrait: .italicFontMask)
            if next.familyName == current.familyName { current = next }
        }
        return current
    }
}

extension PDFObjects.TextFormat {
    private var lowerBase: String { baseName.lowercased() }
    private var lowerCombined: String { (baseName + " " + familyName).lowercased() }

    var isMathFont: Bool {
        let tokens = [
            "cmmi", "cmsy", "cmex", "msam", "msbm", "eufm", "eusm", "eurm", "stmary",
            "cambriamath", "latinmodernmath", "lmmath", "xitsmath", "asanamath",
            "stixtwomath", "stixmath", "libertinusmath", "mtex", "mathematica",
            "mathitalic", "euex", "rsfs", "bbm", "wasy", "lasy",
        ]
        let compact = lowerCombined.filter { $0.isLetter || $0.isNumber }
        if tokens.contains(where: { compact.contains($0) }) { return true }
        if lowerBase == "symbol" || lowerBase.hasPrefix("symbol-") || lowerBase.hasPrefix("symbolmt") {
            return true
        }
        return false
    }

    var isBold: Bool {
        if weight >= 580 || (flags & 262_144) != 0 || fauxBold { return true }
        if lowerBase.hasSuffix("-b") { return true }
        return [
            "bold", "semibold", "demibold", "heavy", "black", "extrabold", "cmbx", "lmbx", "-bd", ",bold",
        ]
        .contains { lowerBase.contains($0) }
    }

    var isLight: Bool {
        !isBold && ((1...340).contains(weight) || lowerBase.contains("light") || lowerBase.contains("thin"))
    }

    var isMedium: Bool {
        !isBold && ((480...579).contains(weight) || lowerBase.contains("medium"))
    }

    var isItalic: Bool {
        if (flags & 64) != 0 || italicAngle != 0 { return true }
        return [
            "italic", "oblique", "slant", "cmti", "cmmi", "cmsl", "lmti", "lmsl", "-it", "-ob", ",italic",
        ]
        .contains { lowerBase.contains($0) }
    }

    var isMono: Bool {
        if (flags & 1) != 0 { return true }
        return [
            "mono", "courier", "consolas", "menlo", "monaco", "inconsolata", "cmtt", "lmmono", "code",
            "fixed",
        ]
        .contains { lowerCombined.contains($0) }
    }

    var isKai: Bool {
        ["kai", "kaiti", "stkaiti", "fandolkai", "biaukai"].contains { lowerCombined.contains($0) }
    }

    var isFang: Bool {
        ["fang", "fangsong", "stfangsong", "fandolfang"].contains { lowerCombined.contains($0) }
    }

    var isHei: Bool {
        ["hei", "yahei", "pingfang", "heiti", "sourcehansans", "notosans", "dengxian", "gothic"]
            .contains { lowerCombined.contains($0) }
    }

    var isSerif: Bool {
        if (flags & 2) != 0 { return true }
        return [
            "song", "simsun", "ming", "serif", "roman", "times", "palatino", "georgia", "baskerville",
            "garamond", "cambria", "stix", "xits", "cmr", "cmbx", "cmti", "cmmi", "cmsl", "lmroman",
            "nimbusrom", "termes", "libertine", "minion", "charter", "bookman", "computer modern",
        ].contains { lowerCombined.contains($0) }
    }

    /// Resolve the PDF font to an installed macOS/TeX NSFont preserving family,
    /// weight, slant, and full multi-script glyph coverage.
    func resolveFont(
        for text: String, embeddedData: Data? = nil, preferredCJK: NSFont? = nil,
        preferredLatin: NSFont? = nil
    ) -> (font: NSFont, exact: Bool) {
        let hasEA = FontScripts.containsEastAsian(text)
        let hasCJK = FontScripts.containsCJK(text)
        let hasKana = text.unicodeScalars.contains { FontScripts.classify($0) == .kana }
        let hasHangul = text.unicodeScalars.contains { FontScripts.classify($0) == .hangul }

        for candidate in [baseName, baseName.replacingOccurrences(of: ",", with: "-")]
        where !candidate.isEmpty {
            if let exact = NSFont(name: candidate, size: size) ?? TeXFace.load(candidate, size: size),
                FontScripts.coversAll(exact, text: text)
            {
                return (exact, true)
            }
        }
        if isEmbedded, let data = embeddedData,
            let loaded = TeXFace.loadMatchingEmbedded(data, size: size, covering: text)
        {
            return (loaded, true)
        }
        if !familyName.isEmpty {
            var traits = NSFontDescriptor.SymbolicTraits()
            if isBold { traits.insert(.bold) }
            if isItalic { traits.insert(.italic) }
            if isMono { traits.insert(.monoSpace) }
            let desc = NSFontDescriptor(fontAttributes: [.family: familyName])
            let matches = desc.matchingFontDescriptors(withMandatoryKeys: [.family])
            if !matches.isEmpty {
                let preferred =
                    traits.isEmpty
                    ? matches.first
                    : (desc.withSymbolicTraits(traits).matchingFontDescriptors(
                        withMandatoryKeys: [.family, .traits]
                    ).first ?? matches.first)
                if let chosen = preferred, let font = NSFont(descriptor: chosen, size: size) {
                    let styled = FontScripts.styled(font, bold: isBold, italic: isItalic)
                    if FontScripts.coversAll(styled, text: text) {
                        return (styled, true)
                    }
                }
            }
        }
        if hasCJK, let preferredCJK {
            let scaled = NSFontManager.shared.convert(preferredCJK, toSize: size)
            let styled = FontScripts.styled(scaled, bold: isBold, italic: isItalic)
            if FontScripts.coversAll(styled, text: text) { return (styled, false) }
        }
        if !hasEA, let preferredLatin {
            let scaled = NSFontManager.shared.convert(preferredLatin, toSize: size)
            let styled = FontScripts.styled(scaled, bold: isBold, italic: isItalic)
            if FontScripts.coversAll(styled, text: text) { return (styled, false) }
        }
        let fallback: NSFont
        if hasKana && !hasCJK {
            let name = isSerif ? "HiraginoMinchoProN-W3" : (isBold ? "HiraginoSans-W6" : "HiraginoSans-W3")
            fallback =
                NSFont(name: name, size: size)
                ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        } else if hasHangul && !hasCJK {
            let name = isBold ? "AppleSDGothicNeo-Bold" : "AppleSDGothicNeo-Regular"
            fallback =
                NSFont(name: name, size: size)
                ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
        } else if hasCJK {
            if isMono {
                let base =
                    NSFont(name: "Menlo-Regular", size: size)
                    ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                fallback = FontScripts.styled(base, bold: isBold, italic: isItalic)
            } else if isKai {
                fallback =
                    NSFont(name: isBold ? "STKaitiSC-Bold" : "STKaitiSC-Regular", size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            } else if isFang {
                fallback =
                    NSFont(name: "STFangsong", size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            } else if isHei {
                if ["simhei", "fandolhei", "heiti"].contains(where: { lowerCombined.contains($0) }) {
                    fallback =
                        NSFont(name: isBold || isMedium ? "STHeitiSC-Medium" : "STHeitiSC-Light", size: size)
                        ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
                } else {
                    let pf =
                        isBold
                        ? "PingFangSC-Semibold"
                        : isMedium
                            ? "PingFangSC-Medium" : isLight ? "PingFangSC-Light" : "PingFangSC-Regular"
                    fallback =
                        NSFont(name: pf, size: size)
                        ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
                }
            } else if isSerif {
                let song =
                    isBold ? "STSongti-SC-Bold" : isLight ? "STSongti-SC-Light" : "STSongti-SC-Regular"
                fallback =
                    NSFont(name: song, size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            } else {
                let pf =
                    isBold ? "PingFangSC-Semibold" : isMedium ? "PingFangSC-Medium" : "PingFangSC-Regular"
                fallback =
                    NSFont(name: pf, size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
            }
        } else {
            let lower = lowerCombined
            let namedBase: String?
            if lower.contains("palatino") || lower.contains("palladio") {
                namedBase = "Palatino-Roman"
            } else if lower.contains("georgia") {
                namedBase = "Georgia"
            } else if lower.contains("baskerville") {
                namedBase = "Baskerville"
            } else if lower.contains("courier") || lower.contains("nimbusmon") {
                namedBase =
                    NSFont(name: "CourierNewPSMT", size: size) != nil ? "CourierNewPSMT" : "Courier"
            } else if lower.contains("arial") {
                namedBase = "ArialMT"
            } else if lower.contains("helvetica") || lower.contains("nimbussan") || lower.contains("heros") {
                namedBase = "Helvetica"
            } else if [
                "times", "nimbusrom", "termes", "stix", "xits", "cambria", "cmr", "cmmi", "cmbx", "cmti",
                "cmsl", "lmroman", "computer modern", "libertine",
            ].contains(where: { lower.contains($0) }) {
                namedBase = "TimesNewRomanPSMT"
            } else {
                namedBase = nil
            }
            let base: NSFont
            if let name = namedBase, let loaded = NSFont(name: name, size: size) {
                base = FontScripts.styled(loaded, bold: isBold, italic: isItalic)
            } else if isMono {
                let m =
                    NSFont(name: "Menlo-Regular", size: size)
                    ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
                base = FontScripts.styled(m, bold: isBold, italic: isItalic)
            } else if isSerif {
                let s =
                    NSFont(name: "TimesNewRomanPSMT", size: size) ?? NSFont(name: "Georgia", size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
                base = FontScripts.styled(s, bold: isBold, italic: isItalic)
            } else {
                let h =
                    NSFont(name: "Helvetica", size: size)
                    ?? NSFont.systemFont(ofSize: size, weight: isBold ? .bold : .regular)
                base = FontScripts.styled(h, bold: isBold, italic: isItalic)
            }
            if FontScripts.coversAll(base, text: text) {
                fallback = base
            } else {
                let cascade = CTFontCreateForString(
                    base as CTFont, text as CFString, CFRange(location: 0, length: text.utf16.count))
                fallback = FontScripts.coversAll(cascade as NSFont, text: text) ? (cascade as NSFont) : base
            }
        }
        return (fallback, false)
    }
}
