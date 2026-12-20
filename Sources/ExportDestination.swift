import AppKit

/// Choose and check a destination on the main thread. The worker can only
/// write to a unique sibling. Recheck the destination after the worker finishes.
struct ExportDestination {
    let target: URL
    let stage: URL
    private let version: FileVersion?

    init(_ target: URL, in desk: Desk, directory: Bool = false) throws {
        self.target = target
        version = FileVersion(target)
        if directory && version != nil {
            throw TeXFailure("“\(target.name)”已存在，请为整组图片选择新名称。")
        }
        try FileSafety.check(target, opened: desk.allTabs?() ?? desk.tabs)
        stage = target.folder.appendingPathComponent(".clio-" + UUID().uuidString, isDirectory: directory)
    }

    func start(
        in desk: Desk, write: @escaping (URL) throws -> Void, completion: @escaping (Bool) -> Void = { _ in }
    ) {
        FileSafety.reserve(target)
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Clio导出")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try autoreleasepool { try write(stage) } }
            DispatchQueue.main.async {
                FileSafety.finish(target)
                ProcessInfo.processInfo.endActivity(activity)
                do {
                    try result.get()
                    try publish(in: desk)
                    completion(true)
                } catch {
                    DispatchQueue.global(qos: .utility).async { try? fm.removeItem(at: stage) }
                    completion(false)
                    pretty(error)
                }
            }
        }
    }

    func publish(in desk: Desk) throws {
        try FileSafety.publish(stage, to: target, version: version, opened: desk.allTabs?() ?? desk.tabs)
    }
}
