import Foundation

enum Verification: String, CaseIterable {
  case skip, sectors, files

  var title: String {
    switch self {
    case .skip: return "不校验"
    case .sectors: return "扇区比对"
    case .files: return "文件校验"
    }
  }

  var explanation: String {
    switch self {
    case .skip: return "写入后不读回校验，无法确认盘上文件是否完整。"
    case .sectors: return "写入后直接读回新区段，逐扇区与本地镜像比对。"
    case .files: return "写入后重新挂载光盘，检查目录并逐个核对新增文件的 SHA-256。"
    }
  }

  var completion: String {
    switch self {
    case .skip: return "写入完成，未读回校验"
    case .sectors: return "写入完成，扇区比对通过"
    case .files: return "写入完成，文件校验通过"
    }
  }
}

// Every outcome here means the drive successfully closed the new session.
enum BurnOutcome {
  case ejected
  case retained(Disc)
  case ejectFailed(Disc?, String)
  case verificationFailed(String)
  case mountFailed(String)
}

struct BurnOptions {
  let verification: Verification
  let eject: Bool
  var directEject: Bool { eject && verification != .files }

  func afterRecording(
    remount: () throws -> Disc, verifyFiles: (Disc) throws -> Void,
    ejectMedia: (Disc) -> String?
  ) -> BurnOutcome {
    if directEject { return .ejected }
    let mounted: Disc
    do { mounted = try remount() } catch { return .mountFailed(error.localizedDescription) }
    if verification == .files {
      do { try verifyFiles(mounted) } catch { return .verificationFailed(error.localizedDescription) }
    }
    guard eject else { return .retained(mounted) }
    if let error = ejectMedia(mounted) { return .ejectFailed(mounted, error) }
    return .ejected
  }
}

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

  func append(_ files: [URL], options: BurnOptions, update: @escaping (String) -> Void) throws
    -> BurnOutcome
  {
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
      output: temp.appendingPathComponent("session.bin"), hashFiles: options.verification == .files)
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
    var stage = DWRecordStage.writing
    if let error = DWRecord(
      device, NSNumber(value: id), next, last, source.vatEntry, image.url, image.blocks,
      options.verification == .sectors, options.directEject, &stage, update)
    {
      if stage == .ejecting { return .ejectFailed(nil, error) }
      if stage == .verifying { return .verificationFailed(error) }
      if Self.all().contains(where: { $0.id == id && $0.mount == nil }) {
        try? diskutil(["mount", "/dev/" + device])
      }
      throw DiscError(error)
    }
    return options.afterRecording(
      remount: {
        update("正在等待光盘重新挂载")
        let until = Date().addingTimeInterval(120)
        repeat {
          if let disc = Self.all().first(where: {
            $0.driveID == driveID && $0.session == next && $0.count == count + 1
              && $0.last == next + image.blocks - 1 && $0.mount != nil
          }) { return disc }
          Thread.sleep(forTimeInterval: 1)
        } while Date() < until
        throw DiscError("两分钟内未挂载新区段。请重新插入光盘检查内容。")
      },
      verifyFiles: { disc in
        guard let url = disc.mount else { throw DiscError("光盘未挂载。") }
        let updated = try disc.udf()
        try require(
          updated.partition == source.partition
            && updated.vatHeader.number(132, 4) == source.previousVAT, "新目录的区段链接校验失败。")
        let actual = Set(try FileManager.default.contentsOfDirectory(atPath: url.path).map(folded))
        try require(oldNames.isSubset(of: actual), "追加已写入，但读回时旧目录项不完整。")
        update("正在从光盘读回新增文件并校验 SHA-256")
        try image.verify(on: url)
      },
      ejectMedia: { disc in
        update("校验通过，正在弹出光盘…")
        return DWEjectMedia(disc.device, disc.id)
      })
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
