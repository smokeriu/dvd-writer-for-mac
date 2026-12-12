import Foundation

@main enum LibraryTests {
  @MainActor static func main() async throws {
    let args = CommandLine.arguments
    if args.count == 3 && args[1] == DirectoryListing.argument {
      DirectoryListing.writeContents(of: URL(fileURLWithPath: args[2]))
      return
    }

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    defer { try? fm.removeItem(at: root) }
    func disc(_ id: UInt64, _ device: String, writable: Bool = true, mounted: Bool = true) throws
      -> Disc
    {
      let folder = root.appendingPathComponent(device).appendingPathComponent(
        "资料", isDirectory: true)
      try fm.createDirectory(at: folder, withIntermediateDirectories: true)
      try Data(device.utf8).write(to: folder.appendingPathComponent(device))
      return Disc(
        id: id, driveID: 0, device: device, mount: mounted ? folder : nil, format: "udf",
        type: "DVD-R", writable: mounted && writable, session: 0, last: 0, next: 0, free: 100,
        count: 1)
    }
    let first = try disc(1, "disk2")
    let second = try disc(2, "disk10")
    let readOnly = try disc(3, "disk3", writable: false)
    let a = first.mount!.appendingPathComponent(first.device)
    let b = second.mount!.appendingPathComponent(second.device)
    let model = Library()
    model.updateDiscs([])
    model.updateDiscs([first])
    assert(model.disc == nil && model.directory == nil && !model.readingDirectory)
    model.add([a])
    assert(model.pending(for: first).isEmpty)
    model.updateDiscs([second, first])
    assert(model.selected == nil && model.discs.map(\.id) == [1, 2])
    model.select(100)
    assert(model.selected == nil)

    // Both volumes have the same display name. Switch before the first directory read returns.
    model.select(first.id)
    model.add([a])
    model.queueSelection = [a]
    model.select(second.id)
    assert(model.directory == second.mount && model.queue.isEmpty)
    assert(!model.queueTab && model.selection.isEmpty && model.queueSelection.isEmpty)
    for _ in 0..<500 where model.readingDirectory {
      try await Task.sleep(nanoseconds: 10_000_000)
    }
    assert(!model.readingDirectory, "目录读取超时")
    assert(model.problem == nil, model.problem ?? "")
    assert(
      model.entries.map { $0.url.resolvingSymlinksInPath() } == [b.resolvingSymlinksInPath()],
      "读取结果 \(model.entries)，预期 \(b)")
    model.selection = [b]
    model.updateDiscs([readOnly, second, first])
    assert(model.selected == second.id && model.selection == [b])
    model.add([b])
    model.select(nil)
    assert(model.directory == nil && model.entries.isEmpty && model.selection.isEmpty)
    model.select(first.id)
    assert(model.queue.map(\.url) == [a] && model.pending(for: second).map(\.url) == [b])
    model.queueSelection = [a]
    model.removeSelected()
    assert(model.queue.isEmpty && model.pending(for: second).count == 1)
    model.add([a])

    // Reuse of the device and path must not transfer a queue or auto-select the replacement.
    let replacement = try disc(4, first.device)
    model.updateDiscs([replacement, second, readOnly])
    assert(model.disc == nil && model.directory == nil && !model.readingDirectory)
    assert(model.pending(for: first).isEmpty && model.pending(for: replacement).isEmpty)
    model.select(readOnly.id)
    model.add([b])
    assert(!model.queueTab && model.queue.isEmpty)
    model.updateDiscs([try disc(3, "disk3", mounted: false), second])
    assert(model.selected == readOnly.id && model.directory == nil)
    model.updateDiscs([readOnly, second])
    assert(model.directory == readOnly.mount)
    model.select(second.id)
    assert(model.queue.map(\.url) == [b])
    model.select(nil)
    model.updateDiscs([])
    assert(model.pending(for: second).isEmpty && model.selected == nil)
    print("通过：主页选盘、同名多盘切换、目录读取、队列隔离、移除换盘、只读和重新挂载")
  }
}
