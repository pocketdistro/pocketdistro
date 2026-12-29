import FileProvider
import Foundation

// Exercise the framework callbacks as well as the SQLite index. A real Files
// process may ask for a small page or reopen the enumerator between batches.
private final class Observer: NSObject, NSFileProviderEnumerationObserver, NSFileProviderChangeObserver {
    let done = DispatchSemaphore(value: 0)
    var page: NSFileProviderPage?
    var anchor: NSFileProviderSyncAnchor?
    var more = false
    var error: Error?
    var updated = [String]()
    var deleted = [String]()
    var suggestedPageSize: Int { 3 }
    var suggestedBatchSize: Int { 2 }

    func didEnumerate(_ items: [NSFileProviderItem]) { didUpdate(items) }
    func didUpdate(_ items: [NSFileProviderItem]) { updated += items.map(\.itemIdentifier.rawValue) }
    func didDeleteItems(withIdentifiers ids: [NSFileProviderItemIdentifier]) { deleted += ids.map(\.rawValue) }
    func finishEnumerating(upTo nextPage: NSFileProviderPage?) { page = nextPage; done.signal() }
    func finishEnumeratingChanges(upTo next: NSFileProviderSyncAnchor, moreComing: Bool) {
        anchor = next
        more = moreComing
        done.signal()
    }
    func finishEnumeratingWithError(_ failure: Error) { error = failure; done.signal() }
    func wait() throws {
        require(done.wait(timeout: .now() + 15) == .success, "observer timed out")
        if let error { throw error }
    }
}

func checkObservers(_ temp: URL) throws {
    let root = temp.appendingPathComponent("observer-tree")
    let state = temp.appendingPathComponent("observer-index")
    let files = FileManager.default
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    for i in 0..<17 {
        let u = root.appendingPathComponent("x\(i)")
        try Data("file \(i)".utf8).write(to: u)
        try files.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_000 + Double(i))], ofItemAtPath: u.path)
    }
    func open() throws -> Enumerator { try Enumerator(root: root, dir: nil, storage: state) }
    let first = try open()
    let start = Observer()
    first.currentSyncAnchor { start.anchor = $0; start.done.signal() }
    try start.wait()
    guard var anchor = start.anchor else { fatalError("missing initial anchor") }
    var page: NSFileProviderPage? = NSFileProviderPage(NSFileProviderPage.initialPageSortedByDate as Data)
    var paths = [String]()
    while let p = page {
        let observer = Observer()
        let e = try paths.isEmpty ? first : open()
        e.enumerateItems(for: observer, startingAt: p)
        try observer.wait()
        require(observer.updated.count <= 3 && (observer.page?.rawValue.count ?? 0) <= 500, "page limits")
        paths += observer.updated
        page = observer.page
    }
    require(paths == (0..<17).reversed().map { "x\($0)" }, "pages sorted by date")
    for i in 0..<7 { try files.removeItem(at: root.appendingPathComponent("x\(i)")) }
    for i in 15..<21 { try Data("updated".utf8).write(to: root.appendingPathComponent("x\(i)")) }
    var updated = [String](), deleted = [String]()
    while true {
        let observer = Observer()
        try open().enumerateChanges(for: observer, from: anchor)
        try observer.wait()
        require(observer.updated.count + observer.deleted.count <= 2, "batch limit")
        guard let next = observer.anchor else { fatalError("missing sync anchor") }
        require(next != anchor && next.rawValue.count <= 500, "anchor limits")
        anchor = next
        updated += observer.updated
        deleted += observer.deleted
        if !observer.more { break }
    }
    require(updated == (15..<21).map { "x\($0)" } && deleted == (0..<7).reversed().map { "x\($0)" }, "observer changes")
    let bad = Observer()
    try open().enumerateChanges(for: bad, from: NSFileProviderSyncAnchor(Data("legacy".utf8)))
    do { try bad.wait(); fatalError("invalid anchor accepted") }
    catch let e as NSError { require(e.code == NSFileProviderError.syncAnchorExpired.rawValue, "incorrect anchor error") }
    print("PASS File Provider observers, date order, page limits, change batches and expired anchors")
}
