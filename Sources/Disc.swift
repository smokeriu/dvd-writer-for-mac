import Foundation

struct Disc: Identifiable {
  let id: UInt64, driveID: UInt64, device: String, mount: URL?, format: String, type: String,
    writable: Bool
  let session: Int, last: Int, next: Int, free: Int, count: Int
  var name: String { mount?.lastPathComponent ?? type }
  var raw: URL { URL(fileURLWithPath: "/dev/r" + device) }
  static func all() -> [Self] {
    DWMedia().compactMap { d in
      guard let id = d["identity"] as? NSNumber, let device = d["device"] as? String,
        let path = d["mount"] as? String
      else { return nil }
      return Self(
        id: id.uint64Value, driveID: (d["drive"] as? NSNumber)?.uint64Value ?? 0, device: device,
        mount: path.isEmpty ? nil : URL(fileURLWithPath: path),
        format: d["format"] as? String ?? "", type: d["type"] as? String ?? "光盘",
        writable: d["writable"] as? Bool == true, session: d["session"] as? Int ?? 0,
        last: d["last"] as? Int ?? 0, next: d["next"] as? Int ?? 0,
        free: d["free"] as? Int ?? 0, count: d["count"] as? Int ?? 0)
    }
  }

  func udf() throws -> UDFVolume {
    try UDFVolume(reader: SectorReader(raw), session: session, last: last)
  }

  func append(_ files: [URL], update: @escaping (String) -> Void) throws -> Disc {
    guard let mount, writable else { throw DiscError("请选择已挂载且可追加的 UDF DVD-R。") }
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.idleSystemSleepDisabled, .userInitiated], reason: "DVD 追加刻录")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    update("正在读取光盘目录")
    let source = try udf()
    let oldNames = Set(source.records.compactMap(\.name).map(folded))
    let mountedNames = try FileManager.default.contentsOfDirectory(atPath: mount.path)
    try require(Set(mountedNames.map(folded)) == oldNames, "挂载目录与最新 UDF 区段不一致，请重新插入光盘。")
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(
      at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: temp) }
    update("正在准备本次写入的文件和目录")
    let image = try SessionWriter.make(
      volume: source, start: next, free: free, sources: files,
      output: temp.appendingPathComponent("session.bin"))
    guard
      let fresh = Self.all().first(where: {
        $0.id == id && $0.device == device && $0.mount == mount && $0.writable
          && $0.session == session && $0.last == last && $0.next == next && $0.free >= image.blocks
      })
    else {
      throw DiscError("准备期间光盘或剩余空间发生变化，请刷新后重试。")
    }
    let checked = try fresh.udf()
    try require(
      source.vatEntry == checked.vatEntry && source.table == checked.table
        && source.root == checked.root, "光盘目录已改变。")
    // Disk Arbitration may not manage a UDF volume mounted at an explicit session offset.
    do { try diskutil(["unmount", "/dev/" + device]) } catch {
      if Self.all().contains(where: { $0.id == id && $0.mount == mount }) {
        try command("/sbin/umount", [mount.path])
      } else if !Self.all().contains(where: { $0.id == id && $0.mount == nil }) {
        throw error
      }
    }
    if let error = DWRecord(
      device, NSNumber(value: id), next, last, source.vatEntry, image.url, image.blocks, update)
    {
      if Self.all().contains(where: { $0.id == id && $0.mount == nil }) {
        try? diskutil(["mount", "/dev/" + device])
      }
      throw DiscError(error)
    }
    update("正在等待光盘重新挂载")
    let until = Date().addingTimeInterval(120)
    repeat {
      for disc in Self.all()
      where disc.driveID == driveID && disc.session == next && disc.count == count + 1 {
        guard let url = disc.mount else { continue }
        let updated = try disc.udf()
        try require(
          disc.last == next + image.blocks - 1 && updated.partition == source.partition
            && updated.vatHeader.number(132, 4) == source.previousVAT, "追加已写入，但新目录的区段链接校验失败。")
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: url.path).map(folded))
        try require(oldNames.isSubset(of: actual), "追加已写入，但读回时旧目录项不完整。")
        update("正在从光盘读回新增文件并校验 SHA-256")
        try image.verify(on: url)
        return disc
      }
      Thread.sleep(forTimeInterval: 1)
    } while Date() < until
    throw DiscError("光驱已完成写入，但未在两分钟内挂载新区段。请重新插入光盘检查内容，再决定是否继续写入。")
  }

  private func diskutil(_ args: [String]) throws {
    try command("/usr/sbin/diskutil", args)
  }
  private func command(_ path: String, _ args: [String]) throws {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = args
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    try require(process.terminationStatus == 0, String(decoding: output, as: UTF8.self))
  }
}
