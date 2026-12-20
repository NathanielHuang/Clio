import CoreGraphics
import Foundation
import PDFKit

// Some macOS CJK subsets use a Kangxi radical in ToUnicode and an ActualText
// span around a single character. When PDFium reserializes that span outside
// the text matrix, some readers assign a zero-height box to the character.
// Inspect every font subset in the isolated Quartz PDF fragment (supporting
// single-font AND mixed CJK/Latin multi-font fragments) and repair ToUnicode
// streams in one incremental xref update.
enum EmbeddedText {
    static func prepared(_ fragment: Data, text: String) -> Data {
        let cleaned = text.filter { $0 != "\u{FFFC}" }
        guard !cleaned.isEmpty, fragment.count < 2_000_000,
            let fragment = isolatedFonts(in: fragment)
        else { return fragment }
        guard cleaned.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }),
            let updatedObjects = repairedUnicodeObjects(in: fragment, text: cleaned),
            !updatedObjects.isEmpty,
            let bytes = updating(fragment, objects: updatedObjects),
            let layer = PDFObjects(bytes, 0)
        else { return fragment }
        for i in 0..<max(0, FPDFPage_CountObjects(layer.page)) {
            guard let obj = FPDFPage_GetObject(layer.page, i), FPDFPageObj_GetType(obj) == 1 else {
                return fragment
            }
            for _ in 0..<max(0, FPDFPageObj_CountMarks(obj)) {
                guard let mark = FPDFPageObj_GetMark(obj, 0), FPDFPageObj_RemoveMark(obj, mark) != 0 else {
                    return fragment
                }
            }
        }
        guard let output = layer.result(), let verified = PDFDocument(data: output)?.string,
            verified.filter({ !$0.isWhitespace && $0 != "\u{FFFC}" })
                == cleaned.filter({ !$0.isWhitespace && $0 != "\u{FFFC}" })
        else { return fragment }
        return output
    }

    private static func repairedUnicodeObjects(in fragment: Data, text: String) -> [Int: String]? {
        let body = String(decoding: fragment, as: UTF8.self) as NSString
        guard
            let objPattern = try? NSRegularExpression(
                pattern: #"(?m)^(\d+)\s+0\s+obj\s*(<<[\s\S]*?>>)\s*stream\r?\n([\s\S]*?)\r?\nendstream\s*endobj"#
            ),
            let cmapPattern = try? NSRegularExpression(
                pattern: #"<([0-9a-fA-F]{2}|[0-9a-fA-F]{4})><\1><(2[fF][0-9a-fF]{2})>"#
            )
        else { return nil }
        // Collect all indirect /ToUnicode object numbers referenced anywhere in the fragment.
        var toUnicodeRefs = Set<Int>()
        if let refPattern = try? NSRegularExpression(pattern: #"/ToUnicode\s+(\d+)\s+0\s+R"#) {
            for hit in refPattern.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
                if let ref = Int(body.substring(with: hit.range(at: 1))) {
                    toUnicodeRefs.insert(ref)
                }
            }
        }
        if toUnicodeRefs.isEmpty { return nil }

        var updates = [Int: String]()
        for match in objPattern.matches(in: body as String, range: NSRange(location: 0, length: body.length)) {
            guard let ref = Int(body.substring(with: match.range(at: 1))), toUnicodeRefs.contains(ref) else {
                continue
            }
            let dict = body.substring(with: match.range(at: 2))
            if dict.contains("/Filter") {
                // Skip compressed streams (handle uncompressed Quartz CMaps cleanly; check PDFKit fallback below).
                continue
            }
            let stream = body.substring(with: match.range(at: 3))
            guard stream.contains("beginbfchar") || stream.contains("beginbfrange") else { continue }
            if let fixed = repairCMap(stream, regex: cmapPattern, text: text) {
                updates[ref] = "<< /Length \(fixed.utf8.count) >>\nstream\n\(fixed)\nendstream"
            }
        }

        // Fallback: if Quartz compressed a /ToUnicode stream, decode it via CGPDFDictionary.
        if updates.isEmpty,
            let provider = CGDataProvider(data: fragment as CFData),
            let doc = CGPDFDocument(provider), let page = doc.page(at: 1)?.dictionary
        {
            let fontCMaps = unicodeMapsByOrder(page)
            let refs = toUnicodeRefs.sorted()
            if fontCMaps.count == 1 && refs.count == 1,
                let fixed = repairCMap(fontCMaps[0].cmap, regex: cmapPattern, text: text)
            {
                updates[refs[0]] = "<< /Length \(fixed.utf8.count) >>\nstream\n\(fixed)\nendstream"
            } else if !fontCMaps.isEmpty {
                // Match each font entry name -> indirect font dict -> /ToUnicode ref.
                let refByFontName = fontToUnicodeRefs(in: body as String)
                for entry in fontCMaps {
                    guard let ref = refByFontName[entry.name],
                        let fixed = repairCMap(entry.cmap, regex: cmapPattern, text: text)
                    else { continue }
                    updates[ref] = "<< /Length \(fixed.utf8.count) >>\nstream\n\(fixed)\nendstream"
                }
            }
        }
        return updates.isEmpty ? nil : updates
    }

    private static func repairCMap(
        _ cmap: String, regex: NSRegularExpression, text: String
    ) -> String? {
        let old = cmap as NSString
        let updated = NSMutableString(string: cmap)
        for hit in regex.matches(in: cmap, range: NSRange(location: 0, length: old.length)) {
            let range = hit.range(at: 2)
            guard let code = UInt32(old.substring(with: range), radix: 16),
                let scalar = UnicodeScalar(code),
                let han = String(scalar).precomposedStringWithCompatibilityMapping.unicodeScalars.first,
                han.value <= 0xffff, text.unicodeScalars.contains(han)
            else { continue }
            updated.replaceCharacters(in: range, with: String(format: "%04x", han.value))
        }
        return (updated as String) == cmap ? nil : (updated as String)
    }

    private static func unicodeMapsByOrder(_ page: CGPDFDictionaryRef) -> [(name: String, cmap: String)] {
        var resources: CGPDFDictionaryRef?
        var fonts: CGPDFDictionaryRef?
        guard CGPDFDictionaryGetDictionary(page, "Resources", &resources), let resources,
            CGPDFDictionaryGetDictionary(resources, "Font", &fonts), let fonts
        else { return [] }
        var result = [(name: String, cmap: String)]()
        CGPDFDictionaryApplyBlock(
            fonts,
            { key, obj, _ in
                var font: CGPDFDictionaryRef?
                guard CGPDFObjectGetValue(obj, .dictionary, &font), let font else { return true }
                var stream: CGPDFStreamRef?
                var format = CGPDFDataFormat.raw
                guard CGPDFDictionaryGetStream(font, "ToUnicode", &stream), let stream,
                    let data = CGPDFStreamCopyData(stream, &format),
                    let str = String(data: data as Data, encoding: .ascii)
                else { return true }
                result.append((name: String(cString: key), cmap: str))
                return true
            }, nil)
        return result
    }

    private static func fontToUnicodeRefs(in body: String) -> [String: Int] {
        let ns = body as NSString
        var fontObjByName = [String: Int]()
        if let entryRe = try? NSRegularExpression(pattern: #"/([A-Za-z0-9._-]+)\s+(\d+)\s+0\s+R"#),
            let dictRe = try? NSRegularExpression(pattern: #"/Font\s*<<([\s\S]*?)>>"#)
        {
            for d in dictRe.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                let inner = ns.substring(with: d.range(at: 1))
                let innerNS = inner as NSString
                for e in entryRe.matches(in: inner, range: NSRange(location: 0, length: innerNS.length)) {
                    if let ref = Int(innerNS.substring(with: e.range(at: 2))) {
                        fontObjByName[innerNS.substring(with: e.range(at: 1))] = ref
                    }
                }
            }
        }
        var toUnicodeByFontObj = [Int: Int]()
        if let objRe = try? NSRegularExpression(
            pattern: #"(?m)^(\d+)\s+0\s+obj\s*(<<(?:(?!endobj)[\s\S])*?/ToUnicode\s+(\d+)\s+0\s+R(?:(?!endobj)[\s\S])*?>>)\s*endobj"#
        ) {
            for m in objRe.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
                if let fRef = Int(ns.substring(with: m.range(at: 1))),
                    let uRef = Int(ns.substring(with: m.range(at: 3)))
                {
                    toUnicodeByFontObj[fRef] = uRef
                }
            }
        }
        var result = [String: Int]()
        for (name, fRef) in fontObjByName {
            if let uRef = toUnicodeByFontObj[fRef] { result[name] = uRef }
        }
        return result
    }

    // PDFium caches simple fonts by their name after the six-letter subset
    // prefix. Two different subsets of Helvetica or Times can otherwise alias
    // each other and change glyph widths in an untouched column. Give each
    // subset a distinct name, retaining the face after the last "+".
    static func isolatedFonts(in fragment: Data) -> Data? {
        guard let bodyStr = String(data: fragment, encoding: .isoLatin1) else { return nil }
        let body = bodyStr as NSString
        guard
            let pattern = try? NSRegularExpression(
                pattern:
                    #"(?m)^(\d+) 0 obj\s*(<<(?:(?!endobj)[\s\S])*?/Type\s*/Font(?:Descriptor)?\b(?:(?!endobj)[\s\S])*?>>)\s*endobj"#
            ),
            let subset = try? NSRegularExpression(pattern: #"/([A-Z]{6})\+"#)
        else { return nil }
        var tags = [String: String]()
        var changes = [Int: String]()
        for match in pattern.matches(in: bodyStr, range: NSRange(location: 0, length: body.length)) {
            guard let ref = Int(body.substring(with: match.range(at: 1))) else { return nil }
            let dict = NSMutableString(string: body.substring(with: match.range(at: 2)))
            guard dict.length < 100_000, !dict.contains("stream") else { return nil }
            let names = subset.matches(in: dict as String, range: NSRange(location: 0, length: dict.length))
            for name in names.reversed() {
                let old = dict.substring(with: name.range)
                if tags[old] == nil {
                    let prefix = String(decoding: (0..<6).map { _ in UInt8.random(in: 65...90) }, as: UTF8.self)
                    tags[old] = "/" + prefix + "+Cl" + prefix + "+"
                }
                dict.replaceCharacters(in: name.range, with: tags[old]!)
            }
            if !names.isEmpty { changes[ref] = dict as String }
        }
        return changes.isEmpty ? fragment : updating(fragment, objects: changes)
    }

    // Quartz/PDFKit documents often emit multiple simple-font subsets sharing the
    // same post-'+' BaseFont name (e.g. /AAAAAH+TimesNewRomanPS-BoldMT and
    // /AAAAAI+TimesNewRomanPS-BoldMT). Isolate only colliding faces so PDFium
    // caches each subset independently while keeping the suffix after the last '+'
    // intact for font matching. Idempotent and near-zero cost when no collisions exist.
    static func isolateCollidingSubsets(in data: Data) -> Data {
        guard data.count < 25_000_000,
            let bodyStr = String(data: data, encoding: .isoLatin1)
        else { return data }
        let body = bodyStr as NSString
        guard
            let sxRe = try? NSRegularExpression(pattern: #"startxref\s+(\d+)\s+%%EOF\s*$"#),
            let sxMatch = sxRe.matches(in: bodyStr, range: NSRange(location: 0, length: body.length)).last,
            let prev = Int(body.substring(with: sxMatch.range(at: 1))),
            prev < data.count, data.dropFirst(prev).starts(with: "xref".utf8),
            let pattern = try? NSRegularExpression(
                pattern:
                    #"(?m)^(\d+) 0 obj\s*(<<(?:(?!endobj)[\s\S])*?/Type\s*/Font(?:Descriptor)?\b(?:(?!endobj)[\s\S])*?>>)\s*endobj"#
            ),
            let subsetRe = try? NSRegularExpression(pattern: #"/([A-Z]{6})\+([A-Za-z0-9._+-]+)"#)
        else { return data }

        let matches = pattern.matches(in: bodyStr, range: NSRange(location: 0, length: body.length))
        var prefixesByFace = [String: Set<String>]()
        var entries = [(ref: Int, dict: String, hits: [(range: NSRange, prefix: String, face: String)])]()
        for match in matches {
            guard let ref = Int(body.substring(with: match.range(at: 1))) else { continue }
            let dict = body.substring(with: match.range(at: 2))
            guard dict.utf8.count < 100_000, !dict.contains("stream") else { continue }
            let dictNS = dict as NSString
            let hits = subsetRe.matches(in: dict, range: NSRange(location: 0, length: dictNS.length))
            guard !hits.isEmpty else { continue }
            var local = [(NSRange, String, String)]()
            for h in hits {
                let prefix = dictNS.substring(with: h.range(at: 1))
                let face = dictNS.substring(with: h.range(at: 2))
                // Skip already-isolated tags containing our marker.
                if face.hasPrefix("Cl") && face.dropFirst(2).hasPrefix(prefix + "+") { continue }
                prefixesByFace[face, default: []].insert(prefix)
                local.append((h.range, prefix, face))
            }
            if !local.isEmpty { entries.append((ref, dict, local)) }
        }
        let collidingFaces = Set(prefixesByFace.filter { $0.value.count >= 2 }.keys)
        guard !collidingFaces.isEmpty else { return data }

        var changes = [Int: String]()
        for entry in entries {
            let mutable = NSMutableString(string: entry.dict)
            var modified = false
            for hit in entry.hits.reversed() where collidingFaces.contains(hit.face) {
                let replacement = "/\(hit.prefix)+Cl\(hit.prefix)+\(hit.face)"
                mutable.replaceCharacters(in: hit.range, with: replacement)
                modified = true
            }
            if modified { changes[entry.ref] = mutable as String }
        }
        guard !changes.isEmpty else { return data }
        return updating(data, objects: changes) ?? data
    }

    // Only update plain dictionaries in an incremental xref PDF.
    // Its font programs, glyph codes and drawing commands remain untouched.
    private static func updating(_ fragment: Data, objects: [Int: String]) -> Data? {
        guard let bodyStr = String(data: fragment, encoding: .isoLatin1) else { return nil }
        let body = bodyStr as NSString
        guard
            let trailerRe = try? NSRegularExpression(pattern: #"trailer\s*<<([\s\S]*?)>>"#),
            let trailerMatch = trailerRe.matches(in: bodyStr, range: NSRange(location: 0, length: body.length)).last,
            let sxRe = try? NSRegularExpression(pattern: #"startxref\s+(\d+)\s+%%EOF\s*$"#),
            let sxMatch = sxRe.matches(in: bodyStr, range: NSRange(location: 0, length: body.length)).last
        else { return nil }
        let trailer = body.substring(with: trailerMatch.range(at: 1))
        let trailerNS = trailer as NSString
        func trailerNumber(_ pattern: String) -> Int? {
            guard let re = try? NSRegularExpression(pattern: pattern),
                let m = re.firstMatch(in: trailer, range: NSRange(location: 0, length: trailerNS.length))
            else { return nil }
            return Int(trailerNS.substring(with: m.range(at: 1)))
        }
        guard let root = trailerNumber(#"/Root\s+(\d+)\s+0\s+R"#),
            let size = trailerNumber(#"/Size\s+(\d+)"#),
            let prev = Int(body.substring(with: sxMatch.range(at: 1))),
            prev < fragment.count, fragment.dropFirst(prev).starts(with: "xref".utf8)
        else { return nil }
        var data = fragment
        data.append(10)
        var table = "xref\n"
        for (ref, objBody) in objects.sorted(by: { $0.key < $1.key }) {
            guard ref > 0, ref < size else { return nil }
            table += "\(ref) 1\n" + String(format: "%010d", data.count) + " 00000 n \n"
            data.append(contentsOf: "\(ref) 0 obj\n\(objBody)\nendobj\n".utf8)
        }
        let xref = data.count
        table += "trailer\n<< /Size \(size) /Root \(root) 0 R /Prev \(prev) >>\nstartxref\n\(xref)\n%%EOF\n"
        data.append(contentsOf: table.utf8)
        return data
    }
}
