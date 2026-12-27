import Foundation
import XLPackage
import XLReport

/// What the person gave: files and folders (design 8.1 §2.9). Only the disk is asked, no file is opened; both
/// questions may wait for a volume, so they are asked off the main actor.
enum BatchIntake {
    /// What is taken from a folder. A file given by itself is taken whatever it is: the analysis says why not.
    private static let workbookExtensions: Set<String> = ["xlsx", "xlsm", "xltx", "xltm", "xlsb", "xls", "xlam"]

    /// More than one thing, or a folder: the way of the batch. One file goes the way of one workbook.
    nonisolated static func isBatch(_ urls: [URL]) -> Bool {
        guard urls.count == 1, let url = urls.first else { return urls.count > 1 }
        return withAccess(to: url) { Entry(url)?.kind == .folder }
    }

    /// The files of `urls` and of the top level of their folders, each once, in the order Finder has for names.
    /// Empty when the task is cancelled: nobody waits for the list any more.
    nonisolated static func look(_ urls: [URL]) -> BatchIntakeResult {
        var found: [Entry] = []
        var innerFolders = 0
        var unreadableFolders = 0
        for url in urls where !Task.isCancelled {
            withAccess(to: url) {
                // what is not there is listed too: the analysis says that it cannot be read
                let given = Entry(url) ?? Entry(url: url, kind: .file, size: nil)
                guard given.kind == .folder else {
                    found.append(given)
                    return
                }
                guard let inside = contents(of: url) else {
                    unreadableFolders += 1
                    return
                }
                innerFolders += inside.folders
                found += inside.files
            }
        }
        guard !Task.isCancelled else {
            return BatchIntakeResult(files: [], innerFolders: 0, unreadableFolders: 0)
        }
        found.sort { first, second in
            let names = first.url.lastPathComponent.localizedStandardCompare(second.url.lastPathComponent)
            return names == .orderedSame ? first.url.path < second.url.path : names == .orderedAscending
        }
        var identities: Set<FileIdentity> = []
        var paths: Set<String> = []
        let files = found.filter { entry in
            if let identity = entry.identity { return identities.insert(identity).inserted }
            return paths.insert(entry.url.standardizedFileURL.path).inserted
        }
        return BatchIntakeResult(
            files: files.map {
                BatchFile(url: $0.url, size: $0.size, looksLikeCopy: looksLikeCopy($0.url.lastPathComponent))
            },
            innerFolders: innerFolders, unreadableFolders: unreadableFolders)
    }

    /// "… (optimized)", "… (оптимизировано)", "… (fixed)" before the extension, with the number of a batch or
    /// without it. String comparison is canonical, so the form of Unicode does not matter.
    nonisolated static func looksLikeCopy(_ name: String) -> Bool {
        var stem = Substring((name as NSString).deletingPathExtension)
        let unnumbered = stem.reversed().drop { $0.isASCII && $0.isNumber }
        if unnumbered.count < stem.count, unnumbered.first == " " {
            stem = Substring(String(unnumbered.dropFirst().reversed()))
        }
        return ReportLanguage.allCases.contains { language in
            [false, true].contains { repaired in
                stem.hasSuffix(
                    CopyTarget.suffix(language: language, isRepaired: repaired).trimmingCharacters(in: .whitespaces))
            }
        }
    }

    /// false of the access is not a refusal: the reading tells (design 8.1 §2.9).
    private nonisolated static func withAccess<T>(to url: URL, _ work: () -> T) -> T {
        let started = url.startAccessingSecurityScopedResource()
        defer {
            if started { url.stopAccessingSecurityScopedResource() }
        }
        return work()
    }

    /// The top level of a folder; nil when it cannot be read. One entry at a time, so that a cancel stops the
    /// reading of a large folder.
    private nonisolated static func contents(of folder: URL) -> (files: [Entry], folders: Int)? {
        // the enumerator does not go through a link given as the folder itself
        let root = folder.resolvingSymlinksInPath()
        var failed = false
        guard
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles],
                errorHandler: { _, _ in
                    failed = true
                    return true
                })
        else { return nil }
        var files: [Entry] = []
        var folders = 0
        while !Task.isCancelled, let child = enumerator.nextObject() as? URL {
            let name = child.lastPathComponent
            // "~$" is the lock of an open workbook, "._" the attributes on a foreign disk
            guard !name.hasPrefix("~$"), !name.hasPrefix(".") else { continue }
            // the path the person gave, not the one the enumerator resolved
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            let isWorkbook = workbookExtensions.contains(url.pathExtension.lowercased())
            guard let entry = Entry(url) else {
                // a broken link named as a workbook is shown, not dropped in silence
                if isWorkbook { files.append(Entry(url: url, kind: .file, size: nil)) }
                continue
            }
            switch entry.kind {
            case .folder: folders += 1
            case .file: if isWorkbook { files.append(entry) }
            case .other: break
            }
        }
        return failed && files.isEmpty && folders == 0 ? nil : (files, folders)
    }

    /// What the disk says about one path, the file behind a link.
    private struct Entry {
        enum Kind {
            case file, folder
            /// A package, a pipe, a device: not a workbook of a folder, and not a folder of the person.
            case other
        }

        let url: URL
        let kind: Kind
        let size: Int64?
        var identity: FileIdentity?

        init(url: URL, kind: Kind, size: Int64?) {
            self.url = url
            self.kind = kind
            self.size = size
        }

        /// nil when there is nothing at the path.
        init?(_ url: URL) {
            var status = stat()
            guard url.isFileURL, stat(url.path, &status) == 0 else { return nil }
            self.url = url
            identity = FileIdentity(url: url)
            switch status.st_mode & S_IFMT {
            case S_IFREG:
                kind = .file
                size = Int64(status.st_size)
            case S_IFDIR:
                let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isPackageKey])
                kind = values?.isPackage == true ? .other : .folder
                size = nil
            default:
                kind = .other
                size = nil
            }
        }
    }
}
