import Foundation

struct FileVersion: Equatable, Codable {
    let modified: Date
    let size: UInt64
    let inode: UInt64
    let changedSeconds: Int, changedNanoseconds: Int
    init?(_ url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        modified = Date(
            timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        size = UInt64(max(0, info.st_size))
        inode = info.st_ino
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }
}
