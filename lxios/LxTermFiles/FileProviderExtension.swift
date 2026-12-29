import FileProvider
import UniformTypeIdentifiers

/// LxTerm in the Files app's Locations (beside iCloud Drive): the folder every shell sees as
/// /root/Files, kept in the app group's container. Items are named by their path inside it.
/// Changes made from Linux are found by comparing the folder with the last listing the
/// system was given (the app signals the working set when something may have changed).
final class FileProviderExtension: NSObject, NSFileProviderReplicatedExtension {
    static let group = "group.com.heyobi.lxterm"
    let root: URL
    private let fm = FileManager.default

    required init(domain: NSFileProviderDomain) {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: FileProviderExtension.group)
            ?? FileManager.default.temporaryDirectory
        root = base.appendingPathComponent("Files", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        super.init()
    }

    func invalidate() {}

    // MARK: identifiers <-> paths

    static func path(of id: NSFileProviderItemIdentifier) -> String? {
        if id == .rootContainer { return "" }
        if id == .trashContainer || id == .workingSet { return nil }
        let path = id.rawValue
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        return path
    }

    func url(_ id: NSFileProviderItemIdentifier) -> URL? {
        guard let p = FileProviderExtension.path(of: id) else { return nil }
        return p.isEmpty ? root : root.appendingPathComponent(p)
    }

    func item(at rel: String) -> FileItem? {
        try? FileItem.read(root: root, path: rel)
    }

    // MARK: NSFileProviderReplicatedExtension

    func item(for identifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest,
              completionHandler: @escaping (NSFileProviderItem?, Error?) -> Void) -> Progress {
        if let p = FileProviderExtension.path(of: identifier), let it = item(at: p) { completionHandler(it, nil) }
        else { completionHandler(nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: identifier)) }
        return Progress()
    }

    func fetchContents(for itemIdentifier: NSFileProviderItemIdentifier, version requestedVersion: NSFileProviderItemVersion?,
                       request: NSFileProviderRequest, completionHandler: @escaping (URL?, NSFileProviderItem?, Error?) -> Void) -> Progress {
        guard let p = FileProviderExtension.path(of: itemIdentifier), let src = url(itemIdentifier), let it = item(at: p) else {
            completionHandler(nil, nil, NSError.fileProviderErrorForNonExistentItem(withIdentifier: itemIdentifier))
            return Progress()
        }
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + "-" + src.lastPathComponent)
        do { try fm.copyItem(at: src, to: tmp); completionHandler(tmp, it, nil) }
        catch { completionHandler(nil, nil, error) }
        return Progress()
    }

    func createItem(basedOn itemTemplate: NSFileProviderItem, fields: NSFileProviderItemFields, contents url: URL?,
                    options: NSFileProviderCreateItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        guard let parent = FileProviderExtension.path(of: itemTemplate.parentItemIdentifier) else {
            completionHandler(nil, [], false, NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.noSuchItem.rawValue))
            return Progress()
        }
        let rel = parent.isEmpty ? itemTemplate.filename : parent + "/" + itemTemplate.filename
        let dest = root.appendingPathComponent(rel)
        if let there = item(at: rel), !there.isDir || !(itemTemplate.contentType == .folder || itemTemplate.contentType == UTType.directory) {
            // Something of that name is there already, perhaps made by Linux a moment ago: never
            // replaced. iOS asking for what it may know already gets it; else it picks another name.
            if options.contains(.mayAlreadyExist) || url == nil { completionHandler(there, [], false, nil) }
            else { completionHandler(nil, [], false, NSError.fileProviderErrorForCollision(with: there)) }
            return Progress()
        }
        do {
            if itemTemplate.contentType == .folder || itemTemplate.contentType == UTType.directory {
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            } else if itemTemplate.contentType == .symbolicLink, let target = itemTemplate.symlinkTargetPath ?? nil {
                try fm.createSymbolicLink(atPath: dest.path, withDestinationPath: target)
            } else {
                if let url { try fm.copyItem(at: url, to: dest) } else { fm.createFile(atPath: dest.path, contents: nil) }
            }
            completionHandler(item(at: rel), [], false, nil)
        } catch { completionHandler(nil, [], false, error) }
        return Progress()
    }

    func modifyItem(_ item: NSFileProviderItem, baseVersion version: NSFileProviderItemVersion, changedFields: NSFileProviderItemFields,
                    contents newContents: URL?, options: NSFileProviderModifyItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (NSFileProviderItem?, NSFileProviderItemFields, Bool, Error?) -> Void) -> Progress {
        guard var rel = FileProviderExtension.path(of: item.itemIdentifier) else {
            completionHandler(nil, [], false, NSError.fileProviderErrorForNonExistentItem(withIdentifier: item.itemIdentifier))
            return Progress()
        }
        do {
            if changedFields.contains(.filename) || changedFields.contains(.parentItemIdentifier),
               let parent = FileProviderExtension.path(of: item.parentItemIdentifier) {
                let to = parent.isEmpty ? item.filename : parent + "/" + item.filename
                if to != rel {
                    try fm.moveItem(at: root.appendingPathComponent(rel), to: root.appendingPathComponent(to))
                    rel = to
                }
            }
            if changedFields.contains(.contents), let newContents {
                let dest = root.appendingPathComponent(rel)
                // changed in Linux since iOS read it: that version is kept beside the new one
                if let now = self.item(at: rel), !now.isDir, now.itemVersion.contentVersion != version.contentVersion,
                   !fm.contentsEqual(atPath: dest.path, andPath: newContents.path) {
                    let name = (item.filename as NSString).deletingPathExtension, ext = (item.filename as NSString).pathExtension
                    var n = 1, copy: URL
                    repeat {
                        copy = dest.deletingLastPathComponent().appendingPathComponent(name + " (Linux\(n > 1 ? " \(n)" : ""))" + (ext.isEmpty ? "" : "." + ext))
                        n += 1
                    } while fm.fileExists(atPath: copy.path)
                    try fm.copyItem(at: dest, to: copy)
                }
                _ = try fm.replaceItemAt(dest, withItemAt: newContents)
            }
            completionHandler(self.item(at: rel), [], false, nil)
        } catch { completionHandler(nil, [], false, error) }
        return Progress()
    }

    func deleteItem(identifier: NSFileProviderItemIdentifier, baseVersion version: NSFileProviderItemVersion,
                    options: NSFileProviderDeleteItemOptions = [], request: NSFileProviderRequest,
                    completionHandler: @escaping (Error?) -> Void) -> Progress {
        guard let u = url(identifier), identifier != .rootContainer else { completionHandler(nil); return Progress() }
        do { try fm.removeItem(at: u); completionHandler(nil) } catch { completionHandler((error as NSError).code == NSFileNoSuchFileError ? nil : error) }
        return Progress()
    }

    func enumerator(for containerItemIdentifier: NSFileProviderItemIdentifier, request: NSFileProviderRequest) throws -> NSFileProviderEnumerator {
        if containerItemIdentifier == .workingSet { return try Enumerator(root: root, dir: nil) }
        guard let p = FileProviderExtension.path(of: containerItemIdentifier) else {
            throw NSError(domain: NSFileProviderErrorDomain, code: NSFileProviderError.noSuchItem.rawValue)
        }
        return try Enumerator(root: root, dir: p)
    }
}

/// One file or folder of the shared folder.
final class FileItem: NSObject, NSFileProviderItem {
    let rel: String
    let st: stat

    init(rel: String, st: stat) { self.rel = rel; self.st = st }

    static func read(root: URL, path: String) throws -> FileItem? {
        let file = path.isEmpty ? root : root.appendingPathComponent(path)
        var st = stat()
        guard lstat(file.path, &st) == 0 else {
            let code = errno
            if code == ENOENT { return nil }   // removed since the scan, reported on the next diff
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        return FileItem(rel: path, st: st)
    }

    var isDir: Bool { st.st_mode & S_IFMT == S_IFDIR }
    var itemIdentifier: NSFileProviderItemIdentifier { rel.isEmpty ? .rootContainer : NSFileProviderItemIdentifier(rel) }
    var parentItemIdentifier: NSFileProviderItemIdentifier {
        guard let i = rel.lastIndex(of: "/") else { return .rootContainer }
        return NSFileProviderItemIdentifier(String(rel[..<i]))
    }
    var filename: String { rel.isEmpty ? "Pocket Distro" : String(rel.split(separator: "/").last ?? "") }
    var contentType: UTType {
        if isDir { return .folder }
        if st.st_mode & S_IFMT == S_IFLNK { return .symbolicLink }
        return UTType(filenameExtension: (filename as NSString).pathExtension) ?? .data
    }
    var documentSize: NSNumber? { isDir ? nil : NSNumber(value: st.st_size) }
    var contentModificationDate: Date? { Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec)) }
    var creationDate: Date? { Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec)) }
    var capabilities: NSFileProviderItemCapabilities {
        isDir ? [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting, .allowsAddingSubItems, .allowsContentEnumerating]
              : [.allowsReading, .allowsWriting, .allowsRenaming, .allowsReparenting, .allowsDeleting]
    }
    var itemVersion: NSFileProviderItemVersion {
        // A rename changes ctime. It must not create a spurious Linux
        // conflict copy when Files also writes new contents in the same call.
        let content = Data("\(st.st_mtimespec.tv_sec).\(st.st_mtimespec.tv_nsec).\(st.st_size).\(st.st_ino)".utf8)
        return NSFileProviderItemVersion(contentVersion: content, metadataVersion: Data(ListingIndex.version(st).utf8))
    }
}

/// Pages and sync anchors refer to a committed generation in the index.
/// Only the page being handed to the observer needs live FileItem objects.
final class Enumerator: NSObject, NSFileProviderEnumerator {
    private let root: URL
    private let index: ListingIndex
    private let queue = DispatchQueue(label: "files.enumerator", qos: .utility)
    private var initial: ListingIndex.Cursor?

    init(root: URL, dir: String?, storage: URL? = nil) throws {
        self.root = root
        let storage = storage ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("listings-v2", isDirectory: true)
        index = try ListingIndex(root: root, dir: dir, storage: storage)
    }

    func invalidate() {}

    private func items(_ paths: [String]) throws -> [FileItem] {
        try paths.compactMap { try FileItem.read(root: root, path: $0) }
    }

    func enumerateItems(for observer: NSFileProviderEnumerationObserver, startingAt page: NSFileProviderPage) {
        queue.async { [self] in
            do {
                let byDate = page.rawValue == NSFileProviderPage.initialPageSortedByDate as Data
                var cursor: ListingIndex.Cursor
                if byDate || page.rawValue == NSFileProviderPage.initialPageSortedByName as Data || page.rawValue.isEmpty {
                    cursor = try initial ?? index.current()
                    initial = nil
                    cursor.byDate = byDate
                } else if let next = try? JSONDecoder().decode(ListingIndex.Cursor.self, from: page.rawValue) {
                    cursor = next
                } else { throw NSFileProviderError(.pageExpired) }
                let limit = max(1, min(500, observer.suggestedPageSize ?? 200))
                let batch = try index.items(cursor, limit: limit)
                let next = batch.more ? NSFileProviderPage(try batch.next.data()) : nil
                observer.didEnumerate(try items(batch.updated))
                observer.finishEnumerating(upTo: next)
            } catch { observer.finishEnumeratingWithError(error) }
        }
    }

    func enumerateChanges(for observer: NSFileProviderChangeObserver, from anchor: NSFileProviderSyncAnchor) {
        queue.async { [self] in
            initial = nil
            do {
                guard let cursor = try? JSONDecoder().decode(ListingIndex.Cursor.self, from: anchor.rawValue) else {
                    throw NSFileProviderError(.syncAnchorExpired)
                }
                let limit = max(1, min(500, observer.suggestedBatchSize ?? 200))
                let batch = try index.changes(from: cursor, limit: limit)
                let next = NSFileProviderSyncAnchor(try batch.next.data())
                let updated = try items(batch.updated)
                if !updated.isEmpty { observer.didUpdate(updated) }
                if !batch.deleted.isEmpty { observer.didDeleteItems(withIdentifiers: batch.deleted.map { NSFileProviderItemIdentifier($0) }) }
                observer.finishEnumeratingChanges(upTo: next, moreComing: batch.more)
            } catch { observer.finishEnumeratingWithError(error) }
        }
    }

    func currentSyncAnchor(completionHandler: @escaping (NSFileProviderSyncAnchor?) -> Void) {
        queue.async { [self] in
            do {
                let cursor = try index.current()
                initial = cursor
                completionHandler(NSFileProviderSyncAnchor(try cursor.data()))
            } catch { completionHandler(nil) }
        }
    }
}
