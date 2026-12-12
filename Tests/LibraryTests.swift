import CryptoKit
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

    // The remount can change both the media ID and the device name.
    let remounted = try disc(5, "disk12")
    for mode in Verification.allCases {
      for automatic in [false, true] {
        let options = BurnOptions(verification: mode, eject: automatic)
        var steps = [String]()
        let outcome = options.afterRecording(
          remount: {
            steps.append("mount")
            return remounted
          },
          verifyFiles: { disc in
            assert(disc.id == remounted.id)
            steps.append("verify")
          },
          ejectMedia: { disc in
            assert(disc.id == remounted.id && disc.device == remounted.device)
            steps.append("eject")
            return nil
          })
        if mode == .files {
          assert(steps == (automatic ? ["mount", "verify", "eject"] : ["mount", "verify"]))
        } else {
          assert(steps == (automatic ? [] : ["mount"]))
        }
        let library = Library()
        library.finishBurn(on: first, verification: mode, outcome: outcome)
        assert(library.selected == (automatic ? nil : remounted.id))
        assert(library.status.contains("已弹出") == automatic)
        assert(library.status.contains("未读回校验") == (mode == .skip))
        assert(library.problem == nil)
      }
    }

    let image = SessionImage(url: a, blocks: 1, items: [
      RecordedItem(path: first.device, digest: Data(SHA256.hash(data: try Data(contentsOf: a))))
    ])
    try image.verify(on: first.mount!)
    try Data("changed".utf8).write(to: a)
    let fileCheck = BurnOptions(verification: .files, eject: true)
    let mismatch = fileCheck.afterRecording(
      remount: { first }, verifyFiles: { try image.verify(on: $0.mount!) },
      ejectMedia: { _ in fatalError("校验失败后不应弹出") })
    guard case .verificationFailed(let reason) = mismatch, reason.contains("SHA-256") else {
      fatalError("未检测到文件被修改")
    }
    let failedEject = fileCheck.afterRecording(
      remount: { remounted }, verifyFiles: { _ in }, ejectMedia: { _ in "光驱忙" })
    let timeout = fileCheck.afterRecording(
      remount: { throw DiscError("超时") }, verifyFiles: { _ in fatalError() },
      ejectMedia: { _ in fatalError() })
    let failures: [(Verification, BurnOutcome)] = [
      (.files, failedEject), (.files, mismatch), (.files, timeout),
      (.sectors, .verificationFailed("短读")), (.skip, .ejectFailed(nil, "光驱忙"))
    ]
    for (mode, outcome) in failures {
      let library = Library()
      library.updateDiscs([first, second])
      library.select(second.id)
      library.add([b])
      library.select(first.id)
      library.add([a])
      library.queueSelection = [a]
      library.open(nil)
      library.finishBurn(on: first, verification: mode, outcome: outcome)
      if case .ejectFailed(let mounted, _) = outcome {
        assert(library.selected == mounted?.id && library.problem?.contains("光驱忙") == true)
      } else {
        assert(library.selected == nil && !library.status.contains(mode.completion))
      }
      assert(library.problem != nil && library.status.contains("写入完成"))
      assert(library.pending(for: first).isEmpty && library.pending(for: second).map(\.url) == [b])
      assert(library.queueSelection.isEmpty && !library.queueTab)
    }
    print("通过：三档校验与弹盘的六种组合、文件摘要不一致、挂载超时、弹出失败和队列隔离")
  }
}
