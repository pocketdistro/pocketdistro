// macOS host test. Compiles the extension's own persistent listing logic.
import Foundation
import FileProvider

let fm = FileManager.default
let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let root = tmp.appendingPathComponent("Files")
let storage = tmp.appendingPathComponent("index")
defer { try? fm.removeItem(at: tmp) }

func openIndex(_ dir: String? = nil) throws -> ListingIndex {
    try ListingIndex(root: root, dir: dir, storage: storage)
}
func require(_ value: Bool, _ message: String) {
    if !value { fatalError(message) }
}
func time() -> Double { ProcessInfo.processInfo.systemUptime }

for i in 0..<210 {
    let dir = root.appendingPathComponent("dir-\(i)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    for j in 0..<100 { try Data([65]).write(to: dir.appendingPathComponent("file-\(j)")) }
}
let index = try openIndex()
let start = time()
let initial = try index.current()
var page = initial, pages = 0
var seen = Set<String>()
while true {
    let batch = try index.items(page, limit: 137)
    pages += 1
    require(batch.updated.count <= 137, "oversized page")
    for path in batch.updated { require(seen.insert(path).inserted, "duplicate item") }
    if !batch.more { break }
    page = try JSONDecoder().decode(ListingIndex.Cursor.self, from: batch.next.data())
}
require(seen.count == 21_210 && seen.contains("dir-209/file-99"), "incomplete working set")
print("PASS \(seen.count) items in \(pages) pages, \(Int((time() - start) * 1000)) ms including all page reads")
var durations = [Double]()
for _ in 0..<5 {
    let t = time()
    let noOp = try index.changes(from: initial, limit: 23)
    require(noOp.updated.isEmpty && noOp.deleted.isEmpty && !noOp.more, "duplicate changes")
    require(noOp.next.generation == initial.generation, "unnecessary anchor change")
    durations.append((time() - t) * 1000)
}
print("PASS 5 unchanged scans, median \(Int(durations.sorted()[2])) ms")
for i in 0..<210 {
    let dir = root.appendingPathComponent("dir-\(i)")
    try Data("changed".utf8).write(to: dir.appendingPathComponent("file-0"))
    try Data("new".utf8).write(to: dir.appendingPathComponent("new"))
    try fm.removeItem(at: dir.appendingPathComponent("file-99"))
}
var cursor = initial
var updates = Set<String>(), deleted = Set<String>()
var batches = 0
while true {
    let batch = try openIndex().changes(from: cursor, limit: 29) // termination between batches
    let replay = try openIndex().changes(from: cursor, limit: 29)
    require(batch.updated == replay.updated && batch.deleted == replay.deleted, "retry lost a change")
    require(batch.updated.count + batch.deleted.count <= 29, "oversized change batch")
    for p in batch.updated { require(updates.insert(p).inserted, "duplicate update") }
    for p in batch.deleted { require(deleted.insert(p).inserted, "duplicate deletion") }
    batches += 1
    cursor = try JSONDecoder().decode(ListingIndex.Cursor.self, from: batch.next.data())
    if !batch.more { break }
}
for i in 0..<210 {
    require(updates.contains("dir-\(i)/new") && updates.contains("dir-\(i)/file-0"), "missed addition or update")
    require(deleted.contains("dir-\(i)/file-99"), "missed deletion")
}
require(deleted.count == 210, "false deletion")
print("PASS add, update and delete in all 210 folders, \(batches) replayable batches")

let moved = tmp.appendingPathComponent("offline")
try fm.moveItem(at: root, to: moved)
do {
    _ = try index.changes(from: cursor, limit: 20)
    fatalError("an unreadable root was treated as an empty listing")
} catch { }
try fm.moveItem(at: moved, to: root)
let next = try index.changes(from: cursor, limit: 20)
require(next.updated.isEmpty && next.deleted.isEmpty, "failed scan overwrote snapshot")
let single = try openIndex("dir-209")
let children = try single.items(single.current(), limit: 500)
require(children.updated.count == 100 && children.updated.contains("dir-209/new"), "incorrect direct listing")
let long = "#workingset/" + String(repeating: "汉", count: 80)
try fm.createDirectory(at: root.appendingPathComponent(long), withIntermediateDirectories: true)
try Data("x".utf8).write(to: root.appendingPathComponent(long + "/test"))
let other = try openIndex(long)
let names = try other.items(other.current(), limit: 2)
require(names.updated == [long + "/test"], "long folder identifiers")
print("PASS failed-scan rollback, direct and long-path listings")

try checkObservers(tmp)
