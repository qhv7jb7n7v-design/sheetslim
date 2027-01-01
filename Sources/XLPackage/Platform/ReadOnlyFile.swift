#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

public enum FileOpenError: Error, Sendable, Equatable {
    case notFound, permissionDenied, notRegularFile
    case io(errno: Int32)
}

/// Read-only positional access. The descriptor never changes and a read says where it starts,
/// so reads from many tasks are safe.
public final class ReadOnlyFile: Sendable {
    public let size: Int64
    let descriptor: SystemFile.Descriptor  // -1 for bytes in memory: they are no file and have no identity
    private let memory: [UInt8]?
    private let failingRange: Range<UInt64>?

    public convenience init(url: URL) throws(FileOpenError) {
        try self.init(url: url, failingRange: nil)
    }

    /// `failingRange` is for tests: a read that touches these bytes fails as a bad sector would.
    init(url: URL, failingRange: Range<UInt64>?) throws(FileOpenError) {
        let (descriptor, size) = try SystemFile.openForReading(url)  // НФТ-1: never for writing
        self.descriptor = descriptor
        memory = nil
        self.failingRange = failingRange
        self.size = size
    }

    /// A container found inside a part (the ZIP of a Power Query, `vbaProject.bin`), read as a file is.
    /// Nothing is written to the disk and no descriptor is opened.
    package init(bytes: [UInt8]) {
        descriptor = -1
        memory = bytes
        failingRange = nil
        size = Int64(bytes.count)
    }

    /// The file was removed from the disk after it was opened; it can still be read. For a file of ours: of a
    /// workbook of the person it says nothing, since a program that saves puts another file in its place.
    public var isRemoved: Bool {
        descriptor >= 0 && SystemFile.isRemoved(descriptor)
    }

    deinit {
        if descriptor >= 0 { SystemFile.close(descriptor) }
    }

    /// Hands the whole file out in chunks, from the descriptor already open: a hash of the report must
    /// describe the file that was analyzed, not whatever has its name by now.
    public func forEachChunk(
        of chunkSize: Int = 1 << 20, _ body: (UnsafeRawBufferPointer) throws -> Void
    ) throws {
        let total = UInt64(max(size, 0))
        var chunk = [UInt8](repeating: 0, count: max(chunkSize, 1))
        var offset: UInt64 = 0
        while offset < total {
            let count = Int(min(UInt64(chunk.count), total - offset))
            try chunk.withUnsafeMutableBytes { buffer in
                let part = UnsafeMutableRawBufferPointer(rebasing: buffer[..<count])
                try read(at: offset, into: part)
                try body(UnsafeRawBufferPointer(part))
            }
            offset += UInt64(count)
        }
    }

    /// Fills the whole buffer or throws.
    func read(at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer) throws(ZipStructureError) {
        let size = UInt64(max(size, 0))
        guard offset <= size, UInt64(buffer.count) <= size - offset else {
            throw ZipStructureError.corrupted(.readOutOfBounds)
        }
        guard let base = buffer.baseAddress else { return }
        if let failingRange, failingRange.overlaps(offset..<offset + UInt64(buffer.count)) {
            throw ZipStructureError.io(errno: EIO)
        }
        if let memory {
            memory.withUnsafeBytes { bytes in
                // the range was checked against the size, which is the count of these bytes
                let range = Int(offset)..<Int(offset) + buffer.count
                buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[range]))
            }
            return
        }
        var done = 0
        while done < buffer.count {
            // Cannot overflow: offset + done < size <= Int64.max.
            let count = SystemFile.read(
                descriptor, into: base + done, count: buffer.count - done, at: offset + UInt64(done))
            if count < 0 {
                let code = Int32(-count)
                if code == EINTR { continue }
                throw ZipStructureError.io(errno: code)
            }
            // the range was checked against the size at open, so the file has shrunk: not damaged data
            guard count > 0 else { throw ZipStructureError.io(errno: 0) }
            done += count
        }
    }

    func bytes(at offset: UInt64, count: Int) throws(ZipStructureError) -> [UInt8] {
        // Checked before the allocation: a length from a damaged header must not reserve memory.
        guard count >= 0, Int64(count) <= size else { throw ZipStructureError.corrupted(.readOutOfBounds) }
        var result = [UInt8](repeating: 0, count: count)
        var failure: ZipStructureError?
        result.withUnsafeMutableBytes { buffer in
            do throws(ZipStructureError) {
                try read(at: offset, into: buffer)
            } catch {
                failure = error
            }
        }
        if let failure { throw failure }
        return result
    }
}
