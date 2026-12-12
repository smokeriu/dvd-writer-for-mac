import CryptoKit
import Foundation

func folded(_ name: String) -> String {
  name.precomposedStringWithCanonicalMapping.folding(
    options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
}
func discName(_ name: String) throws -> Data {
  let name = name.precomposedStringWithCanonicalMapping
  let units = Array(name.utf16)
  try require(
    !units.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains(":"),
    "无法在光盘上使用名称「\(name)」。")
  var bytes = Data()
  if units.allSatisfy({ $0 < 256 }) {
    bytes.append(8)
    bytes.append(contentsOf: units.map(UInt8.init))
  } else {
    bytes.append(16)
    for u in units {
      bytes.append(UInt8(u >> 8))
      bytes.append(UInt8(truncatingIfNeeded: u))
    }
  }
  try require(bytes.count <= 255, "名称太长：\(name)")
  return bytes
}
private func dateField(_ date: Date) -> Data {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
  var d = Data(count: 12)
  d.put(0x1000, at: 0, width: 2)
  d.put(c.year ?? 1970, at: 2, width: 2)
  for (i, x) in [c.month, c.day, c.hour, c.minute, c.second].enumerated() {
    d[4 + i] = UInt8(x ?? 0)
  }
  return d
}
struct RecordedItem {
  let path: String
  let digest: Data?  // nil for a directory
}
struct SessionImage {
  let url: URL
  let blocks: Int
  let items: [RecordedItem]?

  func verify(on volume: URL) throws {
    guard let items, !items.isEmpty else { throw DiscError("缺少文件校验清单。") }
    for item in items {
      let url = volume.appendingPathComponent(item.path)
      if let digest = item.digest {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var sha = SHA256()
        while let chunk = try file.read(upToCount: 1024 * 1024), !chunk.isEmpty {
          sha.update(data: chunk)
        }
        try require(Data(sha.finalize()) == digest, "读回文件的 SHA-256 不一致：\(item.path)")
      } else {
        try require(
          try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true,
          "光盘缺少目录：\(item.path)")
      }
    }
  }
}

final class SessionWriter {
  let volume: UDFVolume, start: Int, limit: Int
  private let out: FileHandle
  private var table: [Int], nextUID: Int, files = 0, dirs = 0
  private var items: [RecordedItem]?
  private var cursor = 0

  private init(volume: UDFVolume, start: Int, free: Int, out: FileHandle) throws {
    self.volume = volume
    self.start = start
    self.out = out
    table = volume.table
    nextUID = volume.vatEntry.number(UDFVolume.headerSize(volume.vatEntry) - 16, 8)
    try require(nextUID >= 0 && nextUID < Int(UInt32.max) - 1_000_000, "此卷的文件标识符范围暂不支持。")
    nextUID = max(16, nextUID + 1)
    try require(start % 16 == 0 && start > volume.previousVAT + volume.partition, "光驱报告的下一写入地址无效。")
    limit = min(free, volume.partition + volume.partitionLength - start)
  }

  static func make(
    volume: UDFVolume, start: Int, free: Int, sources: [URL], output: URL, hashFiles: Bool
  ) throws
    -> SessionImage
  {
    try require(!sources.isEmpty, "请选择要追加的文件。")
    let fd = open(output.path, O_RDWR | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    do {
      let writer = try SessionWriter(volume: volume, start: start, free: free, out: handle)
      if hashFiles { writer.items = [] }
      try writer.write(sources)
      try handle.synchronize()
      try handle.close()
      return SessionImage(url: output, blocks: writer.cursor, items: writer.items)
    } catch {
      try? handle.close()
      try? FileManager.default.removeItem(at: output)
      throw error
    }
  }

  private var physical: Int { start + cursor - volume.partition }
  private func room(_ blocks: Int) throws {
    try require(cursor + blocks <= limit, "光盘可写空间不足，无法容纳文件及本次区段的目录和结束记录。")
  }
  private func append(_ bytes: Data) throws {
    let count = sectors(bytes.count)
    try room(count)
    try out.write(contentsOf: bytes)
    if bytes.count % 2048 != 0 { try out.write(contentsOf: Data(count: 2048 - bytes.count % 2048)) }
    cursor += count
  }
  private func pad(to offset: Int) throws {
    try require(offset >= cursor, "区段布局重叠。")
    try append(Data(count: (offset - cursor) * 2048))
  }
  private func anchor(at offset: Int) throws {
    try pad(to: offset)
    var anchor = volume.anchor
    anchor.tag(id: 2, location: start + cursor, length: 512)
    try append(anchor)
  }
  private func write(_ sources: [URL]) throws {
    try pad(to: 16)
    try append(volume.recognition)
    try anchor(at: 256)
    var records = volume.records.map(\.bytes)
    var used = Set(volume.records.compactMap(\.name).map(folded))
    var root = volume.root
    let rootUID = root.number(UDFVolume.headerSize(root) - 16, 8)
    for url in sources {
      try reserveName(url.lastPathComponent, in: &used)
      let child = try add(
        url, path: url.lastPathComponent, parent: volume.rootID, parentUID: rootUID)
      records.append(child)
      if child[18] & 2 != 0 { try addLink(to: &root) }
    }
    try writeDirectory(&root, records: records, id: volume.rootID)

    var vat = volume.vatHeader
    vat.put(volume.previousVAT, at: 132, width: 4)
    vat.put(vat.number(136, 4) + files, at: 136, width: 4)
    vat.put(vat.number(140, 4) + dirs, at: 140, width: 4)
    for value in table {
      var word = UInt32(value).littleEndian
      withUnsafeBytes(of: &word) { vat.append(contentsOf: $0) }
    }
    var entry = volume.vatEntry
    entry.put(nextUID, at: UDFVolume.headerSize(entry) - 16, width: 8)
    let base = UDFVolume.headerSize(entry)
    let embedded = vat.count <= 2048 - base - entry.number(base - 8, 4)
    let addr = physical
    if !embedded { try append(vat) }
    // The final sector contains the VAT ICB. A second anchor is exactly 256 sectors earlier.
    let end = ((cursor + 257 + 15) / 16) * 16 - 1
    try anchor(at: end - 256)
    try pad(to: end)
    try fill(&entry, length: vat.count, data: embedded ? vat : nil, addr: addr, location: physical)
    try append(entry)
  }
  private func reserveName(_ name: String, in used: inout Set<String>) throws {
    _ = try discName(name)
    try require(used.insert(folded(name)).inserted, "存在同名项目「\(name)」。请先在 Mac 上改名。")
  }
  private func addLink(to entry: inout Data) throws {
    let count = entry.number(48, 2)
    try require(count < 65535, "目录中的子目录数超过 UDF 限制。")
    entry.put(count + 1, at: 48, width: 2)
  }

  private func add(_ url: URL, path: String, parent: Int, parentUID: Int) throws -> Data {
    let attr = try url.resourceValues(forKeys: [
      .isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
      .contentModificationDateKey,
    ])
    let directory = attr.isDirectory == true
    try require(
      attr.isSymbolicLink != true && (directory || attr.isRegularFile == true),
      "仅支持普通文件和文件夹：\(path)")
    let id = table.count
    let uid = nextUID
    try require(id < 1_000_000 && uid < Int(UInt32.max) - 1, "单盘目录项超过当前版本支持范围。")
    table.append(0xffff_ffff)
    nextUID += 1
    var entry = Data(count: 2048)
    entry.put(266, at: 0, width: 2)
    entry.put(4, at: 20, width: 2)
    entry.put(1, at: 24, width: 2)
    entry[27] = directory ? 4 : 5
    entry.put(0xffff_ffff, at: 36, width: 4)
    entry.put(0xffff_ffff, at: 40, width: 4)
    entry.put(directory ? 0x14a5 : 0x1084, at: 44, width: 4)
    entry.put(1, at: 48, width: 2)
    entry.put(1, at: 128, width: 4)
    entry.put(uid, at: 200, width: 8)
    let date = dateField(attr.contentModificationDate ?? Date())
    for pos in [80, 92, 104, 116] { entry.replaceSubrange(pos..<pos + 12, with: date) }
    if directory {
      dirs += 1
      var records = [try fid(nil, id: parent, uid: parentUID, flags: 10)]
      var used = Set<String>()
      let children = try FileManager.default.contentsOfDirectory(
        at: url, includingPropertiesForKeys: nil)
      for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
        try reserveName(child.lastPathComponent, in: &used)
        let record = try add(
          child, path: path + "/" + child.lastPathComponent, parent: id, parentUID: uid)
        records.append(record)
        if record[18] & 2 != 0 { try addLink(to: &entry) }
      }
      try writeDirectory(&entry, records: records, id: id)
      items?.append(RecordedItem(path: path, digest: nil))
    } else {
      files += 1
      let expected = attr.fileSize ?? -1
      try require(expected >= 0 && expected <= limit * sectorSize, "无法确定文件大小或单个文件超出光盘容量：\(path)")
      try room(sectors(expected) + 1)
      let addr = physical
      let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
      guard fd >= 0 else { throw DiscError("无法读取文件：" + path) }
      let input = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
      defer { try? input.close() }
      let forkSize = fgetxattr(fd, "com.apple.ResourceFork", nil, 0, 0, 0)
      try require(forkSize <= 0, "文件「" + path + "」含有资源分支，请先压缩后追加，以保留完整内容。")
      var before = stat()
      try require(
        fstat(fd, &before) == 0 && (before.st_mode & S_IFMT) == S_IFREG
          && before.st_size == expected, "准备时文件类型或大小已改变：" + path)
      var sha = items == nil ? nil : SHA256()
      var total = 0
      while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
        total += chunk.count
        try require(total <= expected, "文件在准备期间发生变化：\(path)")
        sha?.update(data: chunk)
        try out.write(contentsOf: chunk)
      }
      var after = stat()
      try require(
        fstat(fd, &after) == 0 && after.st_size == before.st_size
          && after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec
          && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec && total == expected,
        "文件在准备期间发生变化：\(path)")
      if total % 2048 != 0 { try out.write(contentsOf: Data(count: 2048 - total % 2048)) }
      cursor += sectors(total)
      try fill(&entry, length: total, data: nil, addr: addr, location: id, touch: false)
      table[id] = physical
      try append(entry)
      if let sha { items?.append(RecordedItem(path: path, digest: Data(sha.finalize()))) }
    }
    return try fid(url.lastPathComponent, id: id, uid: uid, flags: directory ? 2 : 0)
  }

  private func fid(_ name: String?, id: Int, uid: Int, flags: UInt8) throws -> Data {
    let encoded = try name.map(discName) ?? Data()
    var d = Data(count: (38 + encoded.count + 3) & ~3)
    d.put(1, at: 16, width: 2)
    d[18] = flags
    d[19] = UInt8(encoded.count)
    d.put(2048, at: 20, width: 4)
    d.put(id, at: 24, width: 4)
    d.put(1, at: 28, width: 2)
    d.put(uid, at: 32, width: 4)
    d.replaceSubrange(38..<38 + encoded.count, with: encoded)
    return d
  }
  private func writeDirectory(_ entry: inout Data, records: [Data], id: Int) throws {
    let size = records.reduce(0) { $0 + $1.count }
    try require(size <= 16 * 1024 * 1024, "目录索引超过 16 MiB。")
    let base = UDFVolume.headerSize(entry)
    let embedded = size <= 2048 - base - entry.number(base - 8, 4)
    let addr = physical
    var bytes = Data()
    for var record in records {
      record.tag(id: 257, location: embedded ? id : addr + bytes.count / 2048, length: record.count)
      bytes.append(record)
    }
    if !embedded { try append(bytes) }
    try fill(&entry, length: size, data: embedded ? bytes : nil, addr: addr, location: id)
    table[id] = physical
    try append(entry)
  }

  private func fill(
    _ entry: inout Data, length: Int, data: Data?, addr: Int, location: Int, touch: Bool = true
  ) throws {
    let base = UDFVolume.headerSize(entry)
    let extended = base == 216
    let start = base + entry.number(base - 8, 4)
    var ads = data ?? Data()
    if data == nil {
      // A UDF extent length has 30 usable bits. Split on a sector boundary.
      var offset = 0
      while offset < length {
        let n = min(length - offset, 0x3fff_f800)
        var ad = Data(count: 16)
        ad.put(n, at: 0, width: 4)
        ad.put(addr + offset / 2048, at: 4, width: 4)
        ads.append(ad)
        offset += n
      }
    }
    try require(start + ads.count <= 2048, "该文件的 UDF 描述符空间不足。")
    entry.resetBytes(in: start..<2048)
    entry.replaceSubrange(start..<start + ads.count, with: ads)
    entry.put(ads.count, at: base - 4, width: 4)
    entry.put((entry.number(34, 2) & ~15) | (data == nil ? 1 : 3), at: 34, width: 2)
    entry.put(length, at: 56, width: 8)
    if extended { entry.put(length, at: 64, width: 8) }
    entry.put(data == nil ? sectors(length) : 0, at: extended ? 72 : 64, width: 8)
    let impl = base - 48
    entry.resetBytes(in: impl..<impl + 32)
    let app = Data("*DVD Writer".utf8)
    entry.replaceSubrange(impl + 1..<impl + 1 + app.count, with: app)
    entry[impl + 24] = 3
    entry[impl + 25] = 8  // UNIX / Macintosh OS X
    if touch {
      let now = dateField(Date())
      for pos in (extended ? [92, 116] : [84, 96]) {
        entry.replaceSubrange(pos..<pos + 12, with: now)
      }
    }
    entry.tag(id: extended ? 266 : 261, location: location, length: start + ads.count)
  }
}
