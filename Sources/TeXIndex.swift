import Foundation

/// Lightweight, bounded folder tree & label/citation index for TeX projects.
final class TeXTreeNode {
    let url: URL
    let name: String
    let isDirectory: Bool
    let children: [TeXTreeNode]

    init(url: URL, name: String, isDirectory: Bool, children: [TeXTreeNode] = []) {
        self.url = url
        self.name = name
        self.isDirectory = isDirectory
        self.children = children
    }

    static let ignoredDirectories: Set<String> = [
        ".git", ".build", "node_modules", "build", "__pycache__",
    ]
    static let keptExtensions: Set<String> = [
        "tex", "latex", "bib", "sty", "cls", "md", "markdown", "mdown", "txt", "pdf",
        "png", "jpg", "jpeg", "svg", "eps", "webp",
    ]

    static func scan(rootFolder: URL, including extensions: Set<String> = keptExtensions) -> [TeXTreeNode] {
        var remaining = 500
        func walk(_ dir: URL, depth: Int) -> [TeXTreeNode] {
            guard depth <= 5, remaining > 0 else { return [] }
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
            guard
                let urls = try? fm.contentsOfDirectory(
                    at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])
            else { return [] }
            var nodes = [TeXTreeNode]()
            for item in urls {
                guard remaining > 0 else { break }
                let name = item.lastPathComponent
                if name.hasPrefix(".") { continue }
                let values = try? item.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }
                let isDir = values?.isDirectory == true
                if isDir {
                    if ignoredDirectories.contains(name) { continue }
                    remaining -= 1
                    let children = walk(item, depth: depth + 1)
                    if !children.isEmpty {
                        nodes.append(
                            TeXTreeNode(url: item.normalized, name: name, isDirectory: true, children: children)
                        )
                    }
                } else {
                    let ext = item.ext
                    guard extensions.contains(ext) else { continue }
                    remaining -= 1
                    nodes.append(TeXTreeNode(url: item.normalized, name: name, isDirectory: false))
                }
            }
            nodes.sort { a, b in
                if a.isDirectory != b.isDirectory { return a.isDirectory }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
            return nodes
        }
        return walk(rootFolder.normalized, depth: 0)
    }
}

final class TeXCompletions {
    private struct Entry {
        let version: FileVersion
        let relative: String
        let items: [[String: Any]]
    }
    private var cached = [URL: Entry]()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "clio.tex.completions"
        queue.qualityOfService = .utility
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    // A pending refresh is superseded by newer buffers. Only the serial
    // worker accesses the cache or encodes the payload sent to WebKit.
    func refresh(root: URL, buffers: [URL: String], deliver: @escaping (String) -> Void) {
        queue.cancelAllOperations()
        queue.addOperation { [weak self] in
            guard let self else { return }
            let payload = json(self.scan(rootFolder: root, buffers: buffers))
            DispatchQueue.main.async { deliver(payload) }
        }
    }

    private static let labelRegex = try! NSRegularExpression(pattern: #"\\label\{([^}\r\n]+)\}"#)
    private static let headingRegex = try! NSRegularExpression(
        pattern:
            #"\\(?:chapter|section|subsection|subsubsection|paragraph|caption)\*?(?:\[[^\]]*\])?\{([^}\r\n]+)\}"#
    )
    private static let bibEntryRegex = try! NSRegularExpression(
        pattern: #"@([a-zA-Z]+)\s*\{\s*([^,\s}]+)\s*,"#)
    private static let bibFieldRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(title|author|year)\s*=\s*"#)

    func scan(rootFolder: URL, buffers: [URL: String]) -> [String: Any] {
        let root = rootFolder.normalized
        let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        let accepted: Set<String> = ["tex", "latex", "bib"]
        var files = Set<URL>()
        func collect(_ nodes: [TeXTreeNode]) {
            for node in nodes {
                if node.isDirectory { collect(node.children) } else { files.insert(node.url) }
            }
        }
        collect(TeXTreeNode.scan(rootFolder: root, including: accepted))
        var drafts = [URL: String]()
        for (file, text) in buffers where accepted.contains(file.ext) {
            let url = file.normalized
            guard url.path.hasPrefix(prefix) else { continue }
            drafts[url] = text
            files.insert(url)
        }

        var labels = [[String: Any]]()
        var cites = [[String: Any]]()
        var seenLabels = Set<String>()
        var seenCites = Set<String>()
        var paths = [String]()
        var retained = [URL: Entry]()
        var budget = 6000
        for url in files.sorted(by: { $0.path < $1.path }) {
            let relative = String(url.path.dropFirst(prefix.count))
            paths.append(relative)
            let bib = url.ext == "bib"
            guard bib ? cites.count < 4000 : labels.count < 2000 else { continue }
            let entries: [[String: Any]]
            let version = FileVersion(url)
            if drafts[url] == nil, let old = cached[url], old.version == version, old.relative == relative {
                entries = old.items
            } else {
                let text: String
                if let draft = drafts[url] {
                    text = draft.utf8.count <= 2_000_000 ? draft : String(draft.prefix(2_000_000))
                } else {
                    guard let version, version.size <= 2 * 1024 * 1024,
                        let data = try? Data(contentsOf: url), let source = try? SourceFile(data),
                        FileVersion(url) == version
                    else { continue }
                    text = source.text
                }
                var items = [[String: Any]]()
                var keys = Set<String>()
                if bib {
                    Self.extractBibEntries(from: text, file: relative, into: &items, seen: &keys)
                } else {
                    Self.extractLabels(from: text, file: relative, into: &items, seen: &keys)
                }
                entries = items
            }
            // Keep only parsed disk entries. Drafts, deletions and switching
            // roots cannot leak stale labels into a later scan.
            if drafts[url] == nil, let version, entries.count <= budget {
                budget -= entries.count
                retained[url] = Entry(version: version, relative: relative, items: entries)
            }
            for item in entries {
                guard let key = item["key"] as? String else { continue }
                if bib {
                    if seenCites.insert(key).inserted { cites.append(item) }
                    if cites.count == 4000 { break }
                } else {
                    if seenLabels.insert(key).inserted { labels.append(item) }
                    if labels.count == 2000 { break }
                }
            }
        }
        cached = retained
        return ["labels": labels, "cites": cites, "files": paths]
    }

    private static func stripLineComment(_ line: String) -> String {
        var escaped = false
        for idx in line.indices {
            let ch = line[idx]
            if escaped {
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
            } else if ch == "%" {
                return String(line[..<idx])
            }
        }
        return line
    }

    private static func extractLabels(
        from text: String, file: String, into labels: inout [[String: Any]], seen: inout Set<String>
    ) {
        var context = ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        for (idx, rawLine) in lines.enumerated() {
            if labels.count >= 2000 { break }
            guard rawLine.contains("\\") else { continue }
            let clean = stripLineComment(String(rawLine))
            let ns = clean as NSString
            let full = NSRange(location: 0, length: ns.length)
            if let heading = headingRegex.firstMatch(in: clean, range: full) {
                context = ns.substring(with: heading.range(at: 1)).trimmingCharacters(
                    in: .whitespacesAndNewlines)
            }
            for match in labelRegex.matches(in: clean, range: full) {
                let key = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty, seen.insert(key).inserted else { continue }
                let snippet = context.isEmpty ? clean.trimmingCharacters(in: .whitespaces) : context
                labels.append([
                    "key": key,
                    "file": file,
                    "line": idx + 1,
                    "context": String(snippet.prefix(120)),
                ])
                if labels.count >= 2000 { break }
            }
        }
    }

    private static func extractBibEntries(
        from text: String, file: String, into cites: inout [[String: Any]], seen: inout Set<String>
    ) {
        let ns = text as NSString
        let matches = bibEntryRegex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var cursor = 0
        var lineNumber = 1
        for (i, match) in matches.enumerated() {
            lineNumber +=
                ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)).filter({
                    $0 == "\n"
                }).count
            cursor = match.range.location
            if cites.count >= 4000 { break }
            let kind = ns.substring(with: match.range(at: 1)).lowercased()
            if ["comment", "preamble", "string"].contains(kind) { continue }
            let key = ns.substring(with: match.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let bodyStart = match.range.upperBound
            let bodyEnd = i + 1 < matches.count ? matches[i + 1].range.location : ns.length
            let body = ns.substring(with: NSRange(location: bodyStart, length: max(0, bodyEnd - bodyStart)))
            let fields = parseBibFields(body)
            cites.append([
                "key": key,
                "line": lineNumber,
                "title": fields["title"] ?? "",
                "author": shortAuthor(fields["author"] ?? ""),
                "year": fields["year"] ?? "",
                "file": file,
            ])
        }
    }

    private static func parseBibFields(_ body: String) -> [String: String] {
        var result = [String: String]()
        let ns = body as NSString
        let full = NSRange(location: 0, length: ns.length)
        for match in bibFieldRegex.matches(in: body, range: full) {
            let name = ns.substring(with: match.range(at: 1)).lowercased()
            guard result[name] == nil else { continue }
            guard let matchRange = Range(match.range, in: body), matchRange.upperBound < body.endIndex else {
                continue
            }
            let value = extractFieldValue(body, from: matchRange.upperBound)
            if !value.isEmpty { result[name] = value }
        }
        return result
    }

    private static func extractFieldValue(_ text: String, from index: String.Index) -> String {
        let first = text[index]
        if first == "{" {
            var depth = 0
            var pos = index
            var out = ""
            while pos < text.endIndex {
                let ch = text[pos]
                if ch == "{" {
                    if depth > 0 { out.append(ch) }
                    depth += 1
                } else if ch == "}" {
                    depth -= 1
                    if depth == 0 { break }
                    out.append(ch)
                } else {
                    out.append(ch)
                }
                pos = text.index(after: pos)
            }
            return cleanBibValue(out)
        }
        if first == "\"" {
            var depth = 0
            var pos = text.index(after: index)
            var out = ""
            var escaped = false
            while pos < text.endIndex {
                let ch = text[pos]
                if escaped {
                    out.append(ch)
                    escaped = false
                } else if ch == "\\" {
                    out.append(ch)
                    escaped = true
                } else if ch == "{" {
                    depth += 1
                    out.append(ch)
                } else if ch == "}" {
                    depth = max(0, depth - 1)
                    out.append(ch)
                } else if ch == "\"", depth == 0 {
                    break
                } else {
                    out.append(ch)
                }
                pos = text.index(after: pos)
            }
            return cleanBibValue(out)
        }
        let tail = text[index...]
        let raw = tail.prefix { !$0.isWhitespace && $0 != "," && $0 != "}" }
        return cleanBibValue(String(raw))
    }

    private static func cleanBibValue(_ raw: String) -> String {
        raw.replacingOccurrences(of: "{", with: "")
            .replacingOccurrences(of: "}", with: "")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func shortAuthor(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let parts = raw.components(separatedBy: " and ").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard let first = parts.first else { return "" }
        let surname =
            first.contains(",")
            ? String(first.split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
            : (first.split(separator: " ").last.map(String.init) ?? first)
        if parts.count == 1 { return surname }
        if parts.count == 2 {
            let second =
                parts[1].contains(",")
                ? String(
                    parts[1].split(separator: ",", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
                : (parts[1].split(separator: " ").last.map(String.init) ?? parts[1])
            return "\(surname) & \(second)"
        }
        return "\(surname) et al."
    }
}
