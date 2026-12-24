import AppKit
import UniformTypeIdentifiers

enum ImageImportSource {
    case fileURL(URL)
    case pngData(Data, alt: String, prefix: String)
}

enum MarkdownAssets {
    static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "svg", "tif", "tiff",
    ]

    static func isSupportedImage(_ url: URL) -> Bool {
        guard url.isFileURL,
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey]),
            vals.isRegularFile == true
        else { return false }
        return supportedImageExtensions.contains(url.ext)
    }

    static func safePercentEncodePath(_ relativePath: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        return relativePath.split(separator: "/", omittingEmptySubsequences: false).map {
            String($0).addingPercentEncoding(withAllowedCharacters: safe) ?? String($0)
        }.joined(separator: "/")
    }

    static func escapeAlt(_ text: String) -> String {
        text.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[")
            .replacingOccurrences(of: "]", with: "\\]")
            .trimmingCharacters(in: .whitespaces)
    }

    private static func relativePath(from baseFolder: URL, to target: URL) -> String? {
        let base = baseFolder.normalized.path
        let full = target.normalized.path
        guard full.hasPrefix(base + "/") else { return nil }
        return String(full.dropFirst(base.count + 1))
    }

    private static func ensureImagesDirectory(nextTo docURL: URL) throws -> URL {
        let base = docURL.folder.normalized
        let expected = base.appendingPathComponent("Clio-Images", isDirectory: true)
        if fm.fileExists(atPath: expected.path) {
            let vals = try expected.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
            guard vals.isSymbolicLink != true, vals.isDirectory == true,
                expected.resolvingSymlinksInPath().normalized.path.hasPrefix(base.path + "/")
            else {
                throw TeXFailure("图片目录不在笔记旁，已中止写入。")
            }
        }
        try fm.createDirectory(at: expected, withIntermediateDirectories: true)
        return expected
    }

    @discardableResult
    static func importImages(
        _ sources: [ImageImportSource], into doc: Document, at offset: Int? = nil, replaceTo: Int? = nil,
        backlinkBuilder: ((Document) -> String?)? = nil
    ) -> Bool {
        guard !sources.isEmpty, doc.kind == "md", let editor = doc.editor, editor.mode != 2 else {
            return false
        }
        if doc.file == nil || doc.sample {
            guard doc.save() else { return false }
        }
        guard let docURL = doc.file else { return false }
        let base = docURL.folder.normalized
        var createdFiles = [URL]()
        var lines = [String]()
        do {
            for source in sources {
                switch source {
                case .fileURL(let rawURL):
                    let resolved = rawURL.resolvingSymlinksInPath().normalized
                    guard isSupportedImage(resolved) else { continue }
                    let rel: String
                    if let existingRel = relativePath(from: base, to: resolved) {
                        rel = existingRel
                    } else {
                        let folder = try ensureImagesDirectory(nextTo: docURL)
                        let unique =
                            "\(resolved.stem)-\(UUID().uuidString.prefix(8).lowercased()).\(resolved.ext)"
                        let dst = folder.appendingPathComponent(unique)
                        try fm.copyItem(at: resolved, to: dst)
                        createdFiles.append(dst)
                        rel = "Clio-Images/\(unique)"
                    }
                    lines.append("![\(escapeAlt(resolved.stem))](\(safePercentEncodePath(rel)))")
                case .pngData(let data, let alt, let prefix):
                    let folder = try ensureImagesDirectory(nextTo: docURL)
                    let name = "\(prefix)-\(UUID().uuidString.prefix(8).lowercased()).png"
                    let dst = folder.appendingPathComponent(name)
                    try data.write(to: dst, options: .withoutOverwriting)
                    createdFiles.append(dst)
                    lines.append("![\(escapeAlt(alt))](\(safePercentEncodePath("Clio-Images/" + name)))")
                }
            }
            guard !lines.isEmpty else { return false }
            var snippet = lines.joined(separator: "\n\n")
            if let backlink = backlinkBuilder?(doc), !backlink.isEmpty {
                snippet += "\n" + backlink
            }
            editor.insertSnippetAt(offset: offset, replaceTo: replaceTo, markdown: snippet)
            return true
        } catch {
            for file in createdFiles { try? fm.removeItem(at: file) }
            pretty(error)
            return false
        }
    }

    static func pasteClipboardImage(into doc: Document, at offset: Int, replaceTo: Int) {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            as? [URL]
        {
            let imgs = urls.filter(isSupportedImage)
            if !imgs.isEmpty {
                importImages(imgs.map(ImageImportSource.fileURL), into: doc, at: offset, replaceTo: replaceTo)
                return
            }
        }
        guard let image = NSImage(pasteboard: pb),
            let tiff = image.tiffRepresentation,
            let rep = NSBitmapImageRep(data: tiff),
            let png = rep.representation(using: .png, properties: [:])
        else { return }
        importImages([.pngData(png, alt: "截图", prefix: "paste")], into: doc, at: offset, replaceTo: replaceTo)
    }

    static func chooseAndInsertImages(into doc: Document) {
        guard doc.kind == "md", doc.editor?.mode != 2 else { return }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = true
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image]
        p.prompt = "插入"
        guard p.runModal() == .OK, !p.urls.isEmpty else { return }
        importImages(p.urls.map(ImageImportSource.fileURL), into: doc)
    }

    static func relocateImage(in doc: Document, urlFrom: Int, urlTo: Int) {
        guard doc.kind == "md", let editor = doc.editor else { return }
        let p = NSOpenPanel()
        p.allowsMultipleSelection = false
        p.canChooseDirectories = false
        p.allowedContentTypes = [.image]
        p.prompt = "选择图片"
        guard p.runModal() == .OK, let rawURL = p.url else { return }
        if doc.file == nil || doc.sample {
            guard doc.save() else { return }
        }
        guard let docURL = doc.file else { return }
        let base = docURL.folder.normalized
        let resolved = rawURL.resolvingSymlinksInPath().normalized
        guard isSupportedImage(resolved) else { return }
        do {
            let rel: String
            if let existingRel = relativePath(from: base, to: resolved) {
                rel = existingRel
            } else {
                let folder = try ensureImagesDirectory(nextTo: docURL)
                let unique = "\(resolved.stem)-\(UUID().uuidString.prefix(8).lowercased()).\(resolved.ext)"
                let dst = folder.appendingPathComponent(unique)
                try fm.copyItem(at: resolved, to: dst)
                rel = "Clio-Images/\(unique)"
            }
            editor.replaceRangeText(from: urlFrom, to: urlTo, text: safePercentEncodePath(rel))
        } catch {
            pretty(error)
        }
    }

    /// Copy only image destinations reported by the Markdown parser. Publish the
    /// text last so cancelling or failing a save cannot retarget the open note.
    static func saveCopy(
        from oldURL: URL, to newURL: URL, markdown: String, paths: [NSRange],
        choose: (Int) -> Int = { count in
            confirm(
                "另存为新位置", "文稿引用了 \(count) 张本地图片。要一起复制到新目录吗？",
                buttons: ["连同图片复制", "仅保存文稿", "取消"])
        },
        publish: (String) throws -> Void
    ) throws -> String? {
        let oldBase = oldURL.folder.normalized, newBase = newURL.folder.normalized
        let text = markdown as NSString
        var images = [String: (source: URL, ranges: [NSRange])]()
        for span in paths {
            guard span.location >= 0, span.length > 0, span.location <= text.length - span.length else {
                throw TeXFailure("图片位置已变化，请重新保存。")
            }
            let raw = text.substring(with: span)
            let path = raw.removingPercentEncoding ?? raw
            guard !path.hasPrefix("/"), !path.contains(":"), !path.contains("\0") else { continue }
            let original = oldBase.appendingPathComponent(path).standardizedFileURL
            let source = original.normalized
            // Read the resolved file, but keep the spelling used in the note
            // when an in-folder link points to a differently named image.
            guard original.path.hasPrefix(oldBase.path + "/"),
                source.path.hasPrefix(oldBase.path + "/"), isSupportedImage(source)
            else { continue }
            let relative = String(original.path.dropFirst(oldBase.path.count + 1))
            images[relative, default: (source, [])].ranges.append(span)
        }
        images = images.filter { path, image in
            let target = newBase.appendingPathComponent(path)
            return !fm.fileExists(atPath: target.path) || !target.normalized.path.hasPrefix(newBase.path + "/")
                || !fm.contentsEqual(atPath: image.source.path, andPath: target.path)
        }
        let choice = images.isEmpty ? 1 : choose(images.count)
        if choice == 1 {
            try publish(markdown)
            return markdown
        }
        guard choice == 0 else { return nil }

        var copies = [(URL, FileVersion?)]()
        var replacements = [(NSRange, String)]()
        do {
            for (path, image) in images {
                var target = newBase.appendingPathComponent(path)
                // A pre-existing image may have the same filename but different pixels.
                // Never overwrite it or follow a folder link outside the new notebook.
                if fm.fileExists(atPath: target.path) || !target.normalized.path.hasPrefix(newBase.path + "/")
                    || (target.folder.normalized.path != newBase.path && !target.folder.normalized.path.hasPrefix(newBase.path + "/"))
                {
                    let name = "\(target.stem)-\(UUID().uuidString.prefix(8).lowercased()).\(target.ext)"
                    target = try ensureImagesDirectory(nextTo: newURL).appendingPathComponent(name)
                    let encoded = safePercentEncodePath("Clio-Images/" + name)
                    replacements.append(contentsOf: image.ranges.map { ($0, encoded) })
                } else {
                    try fm.createDirectory(at: target.folder, withIntermediateDirectories: true)
                }
                try fm.copyItem(at: image.source, to: target)
                copies.append((target, FileVersion(target)))
            }
            let updated = NSMutableString(string: markdown)
            for (range, path) in replacements.sorted(by: { $0.0.location > $1.0.location }) {
                updated.replaceCharacters(in: range, with: path)
            }
            try publish(updated as String)
            return updated as String
        } catch {
            for (url, version) in copies where version != nil && FileVersion(url) == version {
                try? fm.removeItem(at: url)
            }
            throw error
        }
    }
}
