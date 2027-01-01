#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

#if !os(Windows)
    #if canImport(Darwin)
        import Darwin
    #elseif canImport(Glibc)
        import Glibc
    #elseif canImport(Musl)
        import Musl
    #elseif canImport(WASILibc)
        import WASILibc
    #endif

    /// The calls of the system that `ReadOnlyFile` and `FileIdentity` are made of; `Windows.swift` has the same ones.
    enum SystemFile {
        typealias Descriptor = Int32

        static func openForReading(_ url: URL) throws(FileOpenError) -> (descriptor: Descriptor, size: Int64) {
            // O_NONBLOCK: opening a FIFO without a writer must not hang; it has no effect on regular files.
            let descriptor = url.withUnsafeFileSystemRepresentation { path -> Int32 in
                guard let path else { return -1 }
                return open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)  // НФТ-1: never for writing
            }
            guard descriptor >= 0 else {
                switch errno {
                case ENOENT, ENOTDIR: throw FileOpenError.notFound
                case EACCES, EPERM: throw FileOpenError.permissionDenied
                case let code: throw FileOpenError.io(errno: code)
                }
            }
            var status = stat()
            guard fstat(descriptor, &status) == 0 else {
                let code = errno
                close(descriptor)
                throw FileOpenError.io(errno: code)
            }
            guard status.st_mode & S_IFMT == S_IFREG else {
                close(descriptor)
                throw FileOpenError.notRegularFile
            }
            return (descriptor, Int64(status.st_size))
        }

        /// The bytes read, 0 at the end of the file, or the errno with a minus.
        static func read(
            _ descriptor: Descriptor, into base: UnsafeMutableRawPointer, count: Int, at offset: UInt64
        ) -> Int {
            let count = pread(descriptor, base, count, off_t(offset))
            return count < 0 ? -Int(errno) : count
        }

        static func isRemoved(_ descriptor: Descriptor) -> Bool {
            var status = stat()
            return fstat(descriptor, &status) == 0 && status.st_nlink == 0
        }

        static func close(_ descriptor: Descriptor) {
            #if canImport(Darwin)
                _ = Darwin.close(descriptor)
            #elseif canImport(Glibc)
                _ = Glibc.close(descriptor)
            #elseif canImport(Musl)
                _ = Musl.close(descriptor)
            #else
                _ = WASILibc.close(descriptor)
            #endif
        }
    }
#endif
