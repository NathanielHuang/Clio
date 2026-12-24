import Foundation
import Darwin

// Drawing-only revisions share one backing store. Cold bases can be mapped
// from an unlinked file. The kernel releases it with the last mapping, even
// after a crash. There is no persistent undo directory to maintain.
final class UndoStorage {
    private static let queue = DispatchQueue(label: "clio.undo", qos: .utility)
    private let lock = NSLock()
    private var bytes: Data
    private var compressed = false
    private enum Location { case memory, pending, mapped, unavailable }
    private var location: Location = .memory

    init(_ data: Data) { bytes = data }

    var footprint: (size: Int, onDisk: Bool) {
        lock.withLock { (bytes.count, location == .pending || location == .mapped) }
    }
    var data: Data? {
        let (value, packed) = lock.withLock { (bytes, compressed) }
        if packed { return try? (value as NSData).decompressed(using: .lz4) as Data }
        return value
    }

    func compress() {
        // Avoid a second very large allocation for already-compressed scans.
        guard (400_001...32_000_000).contains(footprint.size) else { return }
        Self.queue.async { [weak self] in
            guard let self, let value = self.lock.withLock({
                self.location == .memory && !self.compressed ? self.bytes : nil
            }), let result = try? (value as NSData).compressed(using: .lz4) as Data,
                result.count < value.count else { return }
            self.lock.withLock {
                self.bytes = result
                self.compressed = true
            }
        }
    }

    func moveToDisk(onFailure: @escaping () -> Void) -> Bool {
        let scheduled = lock.withLock {
            guard location == .memory else { return false }
            location = .pending
            return true
        }
        guard scheduled else { return false }
        Self.queue.async { [weak self] in
            guard let self else { return }
            let data = self.lock.withLock { self.bytes }
            let mapped = Self.map(data)
            self.lock.withLock {
                if let mapped {
                    self.bytes = mapped
                    self.location = .mapped
                } else {
                    self.location = .unavailable
                }
            }
            if mapped == nil { DispatchQueue.main.async { onFailure() } }
        }
        return true
    }

    private static func map(_ data: Data) -> Data? {
        let folder = FileManager.default.temporaryDirectory
        guard !data.isEmpty,
            let free = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
            free > data.count + 512_000_000 else { return nil }
        var path = folder.appendingPathComponent("Clio-undo-XXXXXX").path.utf8CString
        let fd = path.withUnsafeMutableBufferPointer { mkstemp($0.baseAddress!) }
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        guard path.withUnsafeBufferPointer({ unlink($0.baseAddress!) }) == 0 else { return nil }
        do { try file.write(contentsOf: data) } catch { return nil }
        guard let start = mmap(nil, data.count, PROT_READ, MAP_PRIVATE, fd, 0), start != MAP_FAILED else { return nil }
        return Data(bytesNoCopy: start, count: data.count, deallocator: .unmap)
    }

    #if CLIO_QA
    static func finishPendingWrites() { queue.sync {} }
    #endif
}
