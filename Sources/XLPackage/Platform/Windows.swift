#if os(WASI)
    import FoundationEssentials
#else
    import Foundation
#endif

#if os(Windows)
    #if canImport(WinSDK)
        import WinSDK
    #endif

    /// The calls of Win32 that stand where `POSIX.swift` has those of the other systems (ADR-0004).
    enum SystemFile {
        /// A `HANDLE` by its number: the pointer itself is not Sendable. -1 is `INVALID_HANDLE_VALUE`.
        typealias Descriptor = Int

        /// For reading and nothing more (НФТ-1). Every sharing is granted: Excel must be able to save the workbook that
        /// is being read, also by putting another file in its place.
        static func openForReading(_ url: URL) throws(FileOpenError) -> (descriptor: Descriptor, size: Int64) {
            guard let path = widePath(url) else { throw .notFound }
            let descriptor = open(path, access: genericRead, flags: DWORD(FILE_ATTRIBUTE_NORMAL))
            guard descriptor >= 0 else {
                let code = GetLastError()
                // a folder is refused as if it were closed to us
                let attributes = path.withUnsafeBufferPointer { GetFileAttributesW($0.baseAddress) }
                if attributes != DWORD.max, attributes & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 { throw .notRegularFile }
                switch Int32(bitPattern: code) {
                case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND, ERROR_INVALID_NAME, ERROR_BAD_PATHNAME,
                    ERROR_BAD_NETPATH, ERROR_BAD_NET_NAME:
                    throw .notFound
                case ERROR_ACCESS_DENIED: throw .permissionDenied
                default: throw .io(errno: errorNumber(code))
                }
            }
            guard GetFileType(handle(descriptor)) == DWORD(FILE_TYPE_DISK) else {
                close(descriptor)
                throw .notRegularFile
            }
            var size = LARGE_INTEGER()
            guard GetFileSizeEx(handle(descriptor), &size) else {
                let code = GetLastError()
                close(descriptor)
                throw .io(errno: errorNumber(code))
            }
            return (descriptor, size.QuadPart)
        }

        /// The bytes read, 0 at the end of the file, or the errno with a minus.
        static func read(
            _ descriptor: Descriptor, into base: UnsafeMutableRawPointer, count: Int, at offset: UInt64
        ) -> Int {
            var place = OVERLAPPED()
            place.Offset = DWORD(truncatingIfNeeded: offset)
            place.OffsetHigh = DWORD(truncatingIfNeeded: offset >> 32)
            var done: DWORD = 0
            guard ReadFile(handle(descriptor), base, DWORD(min(count, 1 << 30)), &done, &place) else {
                let code = GetLastError()
                return code == DWORD(ERROR_HANDLE_EOF) ? 0 : -Int(errorNumber(code))
            }
            return Int(done)
        }

        static func isRemoved(_ descriptor: Descriptor) -> Bool {
            var facts = FILE_STANDARD_INFO()
            let size = DWORD(MemoryLayout<FILE_STANDARD_INFO>.size)
            guard GetFileInformationByHandleEx(handle(descriptor), FileStandardInfo, &facts, size) else { return false }
            return facts.NumberOfLinks == 0
        }

        static func close(_ descriptor: Descriptor) { _ = CloseHandle(handle(descriptor)) }

        fileprivate static func identity(_ descriptor: Descriptor) -> FileIdentity? {
            var id = FILE_ID_INFO()
            let size = DWORD(MemoryLayout<FILE_ID_INFO>.size)
            if GetFileInformationByHandleEx(handle(descriptor), FileIdInfo, &id, size) {
                let halves = withUnsafeBytes(of: id.FileId) { bytes in
                    (
                        bytes.loadUnaligned(fromByteOffset: 0, as: UInt64.self),
                        bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
                    )
                }
                return FileIdentity(device: id.VolumeSerialNumber, inode: halves.0, inodeHigh: halves.1)
            }
            // FAT and some servers know only the older, 64-bit number
            var facts = BY_HANDLE_FILE_INFORMATION()
            guard GetFileInformationByHandle(handle(descriptor), &facts) else { return nil }
            return FileIdentity(
                device: UInt64(facts.dwVolumeSerialNumber),
                inode: UInt64(facts.nFileIndexHigh) << 32 | UInt64(facts.nFileIndexLow))
        }

        /// -1: refused, `GetLastError` says why.
        fileprivate static func open(_ path: [WCHAR], access: DWORD, flags: DWORD) -> Descriptor {
            let sharing = DWORD(FILE_SHARE_READ) | DWORD(FILE_SHARE_WRITE) | DWORD(FILE_SHARE_DELETE)
            let handle = path.withUnsafeBufferPointer {
                CreateFileW($0.baseAddress, access, sharing, nil, DWORD(OPEN_EXISTING), flags, nil)
            }
            return Int(bitPattern: handle)
        }

        private static func handle(_ descriptor: Descriptor) -> HANDLE? { HANDLE(bitPattern: descriptor) }

        private static let genericRead: DWORD = 0x8000_0000  // GENERIC_READ

        /// The nearest errno: the errors of the package are the same on every system.
        private static func errorNumber(_ code: DWORD) -> Int32 {
            switch Int32(bitPattern: code) {
            case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND: ENOENT
            case ERROR_ACCESS_DENIED: EACCES
            case ERROR_SHARING_VIOLATION, ERROR_LOCK_VIOLATION: EBUSY
            case ERROR_TOO_MANY_OPEN_FILES: EMFILE
            case ERROR_NOT_ENOUGH_MEMORY, ERROR_OUTOFMEMORY: ENOMEM
            default: EIO
            }
        }

        // MARK: Paths

        static func widePath(_ url: URL) -> [WCHAR]? { url.isFileURL ? widePath(url.path) : nil }

        /// The whole path with the prefix that lifts the limit of 260 characters, ending with a zero. Every call of
        /// Win32 that takes a path takes it from here. nil: no path, or one with a zero in it.
        static func widePath(_ path: String) -> [WCHAR]? {
            var given = Array(path.utf16)
            guard !given.isEmpty, !given.contains(0) else { return nil }
            // the path of a file URL may be written "/C:/folder"
            if given.count > 2, given[0] == slash, given[2] == UInt16(UInt8(ascii: ":")) { given.removeFirst() }
            given.append(0)
            let length = GetFullPathNameW(given, 0, nil, nil)
            guard length > 0 else { return nil }
            var full = [WCHAR](repeating: 0, count: Int(length))
            let written = GetFullPathNameW(given, length, &full, nil)
            guard written > 0, written < length else { return nil }
            full.removeLast(full.count - Int(written) - 1)
            // "\\?\…" and "\\.\…" are whole already
            if full.starts(with: [backslash, backslash]) {
                if full.count > 3, full[3] == backslash, [question, dot].contains(full[2]) { return full }
                return Array(#"\\?\UNC\"#.utf16) + full.dropFirst(2)
            }
            return Array(#"\\?\"#.utf16) + full
        }

        private static let slash = UInt16(UInt8(ascii: "/"))
        private static let backslash = UInt16(UInt8(ascii: "\\"))
        private static let question = UInt16(UInt8(ascii: "?"))
        private static let dot = UInt16(UInt8(ascii: "."))
    }

    extension FileIdentity {
        /// nil when there is no such file. Opened without any right to its data.
        public init?(path: String) {
            guard let path = SystemFile.widePath(path) else { return nil }
            let descriptor = SystemFile.open(path, access: 0, flags: DWORD(FILE_FLAG_BACKUP_SEMANTICS))
            guard descriptor >= 0 else { return nil }
            defer { SystemFile.close(descriptor) }
            guard let identity = SystemFile.identity(descriptor) else { return nil }
            self = identity
        }

        /// The file already open, whatever its name has become since.
        public init?(_ file: ReadOnlyFile) {
            guard file.descriptor >= 0, let identity = SystemFile.identity(file.descriptor) else { return nil }
            self = identity
        }
    }

    // MARK: Writing

    // Nothing is written on Windows yet (docs/plans/windows, card 07): every way below refuses with `ENOTSUP`.

    package final class OutputFile: PositionalByteSink {
        package let url: URL
        package let bytesWritten: Int64 = 0
        package let identity: FileIdentity? = nil

        package init(creating url: URL) throws(OutputFileError) { throw .io(errno: ENOTSUP) }

        package func write(_ bytes: UnsafeRawBufferPointer) throws { throw OutputFileError.io(errno: ENOTSUP) }
        package func overwrite(_ bytes: [UInt8], at offset: Int64) throws { throw OutputFileError.io(errno: ENOTSUP) }
        package func truncate(to length: Int64) throws { throw OutputFileError.io(errno: ENOTSUP) }
        package func synchronize() throws(OutputFileError) { throw .io(errno: ENOTSUP) }
        package func limitReaders(to files: [FileReaders]) {}
        package func close() throws(OutputFileError) {}

        package static func availableSpace(at directory: URL) throws(OutputFileError) -> Int64 {
            throw .io(errno: ENOTSUP)
        }
    }

    package enum FileCommit {
        package static func replace(_ target: URL, with temporary: URL) throws(OutputFileError) {
            throw .io(errno: ENOTSUP)
        }
        package static func moveExclusive(_ temporary: URL, to target: URL) throws(OutputFileError) {
            throw .io(errno: ENOTSUP)
        }
        package static func synchronizeFolder(_ folder: URL) {}
    }

    package struct FileReaders: Sendable, Equatable {
        package static let owner = FileReaders()
        private init() {}
        package init?(path: String) { return nil }
    }

    package enum FileProtection {
        package static func carry(from source: ReadOnlyFile, to copy: ReadOnlyFile) -> [ProtectionLoss] {
            [.permissions, .quarantine]
        }
        package static func limit(_ file: URL, to files: [FileReaders]) {}
    }
#endif
