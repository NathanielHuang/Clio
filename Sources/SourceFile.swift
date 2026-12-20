import Foundation

/// Opening, refreshing and saving all use the same text representation.
struct SourceFile {
    let text: String
    let bom: Bool
    let newline: String
    init(_ data: Data) throws {
        guard data.count <= 32 * 1024 * 1024, !data.prefix(6000).contains(0),
            var value = String(data: data, encoding: .utf8)
        else { throw TeXFailure("支持UTF-8文本、PDF和常见图片。单个文本文件请控制在32MB内。") }
        bom = value.hasPrefix("\u{feff}")
        if bom { value.removeFirst() }
        newline = value.contains("\r\n") ? "\r\n" : (value.contains("\r") ? "\r" : "\n")
        text = value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    // Swift String equality deliberately treats canonical Unicode variants as
    // equal. Source offsets and saved documents need the exact sequence.
    static func same(_ original: String?, _ value: String) -> Bool {
        guard let original, original.utf8.count == value.utf8.count else { return false }
        return original.utf8.elementsEqual(value.utf8)
    }

    static func same(_ left: [URL: String], _ right: [URL: String]) -> Bool {
        left.count == right.count && left.allSatisfy { same(right[$0.key], $0.value) }
    }

    // CodeMirror sends offsets in UTF-16. A split surrogate would turn into
    // a replacement character in Swift, so ask for a fresh buffer instead.
    static func patch(_ text: String, edits: [[Any]], expected: Int?, size: Int) -> String? {
        let original = text as NSString
        guard expected == original.length else { return nil }
        func boundary(_ offset: Int) -> Bool {
            offset == original.length || !(0xDC00...0xDFFF).contains(original.character(at: offset))
        }
        let output = NSMutableString(string: text)
        var limit = original.length
        for edit in edits.reversed() {
            guard edit.count == 3, let start = edit[0] as? Int, let end = edit[1] as? Int,
                let insert = edit[2] as? String, start >= 0, end >= start, end <= limit,
                boundary(start), boundary(end)
            else { return nil }
            output.replaceCharacters(in: NSRange(location: start, length: end - start), with: insert)
            limit = start
        }
        return output.length == size ? output as String : nil
    }
}
