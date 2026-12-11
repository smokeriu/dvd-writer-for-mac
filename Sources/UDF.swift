import Foundation

struct DiscError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

let sectorSize = 2048
func sectors(_ bytes: Int) -> Int { (bytes + sectorSize - 1) / sectorSize }
func require(_ ok: Bool, _ message: String) throws {
  if !ok { throw DiscError(message) }
}

// ECMA-167 descriptor fields are little-endian, including on an optical device.
extension Data {
  func number(_ offset: Int, _ width: Int) -> Int {
    (0..<width).reduce(0) { $0 | (Int(self[offset + $1]) << ($1 * 8)) }
  }
  mutating func put(_ value: Int, at offset: Int, width: Int) {
    for i in 0..<width { self[offset + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
  }
  func part(_ start: Int, _ count: Int) -> Data { subdata(in: start..<start + count) }

  static func crc(_ bytes: Data.SubSequence) -> Int {
    var crc: UInt16 = 0
    for byte in bytes {
      crc ^= UInt16(byte) << 8
      for _ in 0..<8 { crc = crc & 0x8000 == 0 ? crc << 1 : (crc << 1) ^ 0x1021 }
    }
    return Int(crc)
  }
  var tagSum: Int { (0..<16).filter { $0 != 4 }.reduce(0) { ($0 + Int(self[$1])) & 255 } }
  mutating func tag(id: Int, location: Int, length: Int) {
    put(id, at: 0, width: 2)
    put(3, at: 2, width: 2)
    put(location, at: 12, width: 4)
    put(length - 16, at: 10, width: 2)
    put(Self.crc(self[16..<length]), at: 8, width: 2)
    self[4] = UInt8(tagSum)
  }
  func checkTag(_ ids: [Int], location: Int? = nil) throws {
    try require(count >= 16, "UDF 描述符不完整。")
    let end = 16 + number(10, 2)
    try require(
      ids.contains(number(0, 2)) && number(2, 2) == 3 && end <= count && tagSum == Int(self[4])
        && Self.crc(self[16..<end]) == number(8, 2)
        && (location == nil || location == number(12, 4)), "UDF 描述符的类型、地址或校验值不匹配。")
  }
}

final class SectorReader {
  private let file: FileHandle
  init(_ url: URL) throws { file = try FileHandle(forReadingFrom: url) }
  func read(_ lba: Int, _ blocks: Int = 1) throws -> Data {
    try require(lba >= 0 && lba < 1 << 32 && blocks > 0 && blocks <= 8192, "无效的扇区范围。")
    let size = blocks * sectorSize
    var result = Data(count: size)
    let n = result.withUnsafeMutableBytes {
      pread(file.fileDescriptor, $0.baseAddress!, size, off_t(lba) * 2048)
    }
    try require(n == size, "读取第 \(lba) 个扇区失败，请检查光盘和光驱。")
    return result
  }
}

struct DirectoryRecord {
  let bytes: Data
  let name: String?
  init(_ data: Data) throws {
    try data.checkTag([257])
    let n = Int(data[19])
    let start = 38 + data.number(36, 2)
    try require(start + n <= data.count && data.number(10, 2) == data.count - 16, "UDF 目录项损坏。")
    bytes = data
    if data[18] & 12 != 0 {
      name = nil
      return
    }  // parent or deleted
    try require(n > 1, "UDF 文件名为空。")
    let raw = data.part(start + 1, n - 1)
    switch data[start] {
    case 8: name = String(raw.map { Character(Unicode.Scalar($0)) })
    case 16: name = String(data: raw, encoding: .utf16BigEndian)
    default: name = nil
    }
    try require(name != nil, "此目录项的文件名编码无法识别。")
  }
  static func parse(_ data: Data) throws -> [Self] {
    var entries: [Self] = []
    var pos = 0
    while pos < data.count {
      try require(data.count - pos >= 38, "UDF 目录末尾不完整。")
      let length = (38 + data.number(pos + 36, 2) + Int(data[pos + 19]) + 3) & ~3
      try require(length <= data.count - pos, "UDF 目录项超出目录范围。")
      entries.append(try Self(data.part(pos, length)))
      pos += length
    }
    return entries
  }
}

struct UDFVolume {
  let anchor, recognition, root, vatEntry, vatHeader: Data
  let table: [Int]
  let records: [DirectoryRecord]
  let partition, partitionLength, rootID, previousVAT: Int

  init(reader: SectorReader, session: Int, last: Int) throws {
    recognition = try reader.read(session + 16, 3)
    for (i, name) in ["BEA01", "NSR03", "TEA01"].enumerated() {
      try require(recognition.part(i * 2048 + 1, 5) == Data(name.utf8), "此区段不是受支持的 UDF 2.01 数据区段。")
    }
    anchor = try reader.read(session + 256)
    try anchor.checkTag([2], location: session + 256)
    let start = anchor.number(20, 4)
    let length = sectors(anchor.number(16, 4))
    try require((1...256).contains(length), "卷描述符序列长度无效。")
    var pd = Data()
    var lvd = Data()
    for i in 0..<length {
      let b = try reader.read(start + i)
      let id = b.number(0, 2)
      try b.checkTag([1, 4, 5, 6, 7, 8], location: start + i)
      if id == 5 {
        try require(pd.isEmpty, "此盘包含多个物理分区。")
        pd = b
      }
      if id == 6 {
        try require(lvd.isEmpty, "此盘包含多个逻辑卷。")
        lvd = b
      }
      if id == 8 { break }
    }
    try require(!pd.isEmpty && !lvd.isEmpty, "缺少 UDF 分区或卷描述符。")
    try require(
      pd.number(184, 4) == 2 && lvd.number(212, 4) == 2048 && lvd.number(240, 2) == 0x201
        && lvd.number(264, 4) == 70 && lvd.number(268, 4) == 2 && lvd[440] == 1 && lvd[446] == 2
        && lvd.part(451, 22) == Data("*UDF Virtual Partition".utf8)
        && lvd.number(444, 2) == pd.number(22, 2) && lvd.number(484, 2) == pd.number(22, 2),
      "当前版本支持样盘所用的 UDF 2.01 单物理分区及虚拟分区格式。")
    partition = pd.number(188, 4)
    partitionLength = pd.number(192, 4)
    try require(last >= partition && last < partition + partitionLength, "末次写入地址超出 UDF 分区。")
    vatEntry = try reader.read(last)
    previousVAT = last - partition
    try vatEntry.checkTag([261, 266], location: previousVAT)
    try require(vatEntry[27] == 248, "最后一个已记录扇区没有有效的 VAT，无法安全追加。")
    let vat = try Self.payload(vatEntry, physical: partition, table: [], reader: reader, last: last)
    try require(vat.count >= 152, "VAT 头不完整。")
    let header = vat.number(0, 2)
    try require(
      header >= 152 && header == 152 + vat.number(2, 2) && header <= vat.count
        && (vat.count - header) % 4 == 0 && vat.number(146, 2) <= 0x201, "VAT 版本或长度不兼容。")
    vatHeader = vat.part(0, header)
    table = stride(from: header, to: vat.count, by: 4).map { vat.number($0, 4) }
    let fsdID = lvd.number(252, 4)
    try require(
      lvd.number(256, 2) == 1 && fsdID < table.count && table[fsdID] <= previousVAT, "文件集地址无效。")
    let fsd = try reader.read(partition + table[fsdID])
    try fsd.checkTag([256], location: fsdID)
    rootID = fsd.number(404, 4)
    try require(
      fsd.number(408, 2) == 1 && rootID < table.count && table[rootID] <= previousVAT, "根目录地址无效。")
    root = try reader.read(partition + table[rootID])
    try root.checkTag([261, 266], location: rootID)
    try require(root[27] == 4 && root.number(20, 2) == 4, "根目录的记录格式不兼容。")
    records = try DirectoryRecord.parse(
      Self.payload(root, physical: partition, table: table, reader: reader, last: last))
  }

  static func headerSize(_ entry: Data) -> Int { entry.number(0, 2) == 266 ? 216 : 176 }
  // Only metadata is materialized. Ordinary file contents are streamed separately.
  static func payload(_ entry: Data, physical: Int, table: [Int], reader: SectorReader, last: Int)
    throws -> Data
  {
    let base = headerSize(entry)
    let start = base + entry.number(base - 8, 4)
    let length = entry.number(base - 4, 4)
    let info = entry.number(56, 8)
    let mode = entry.number(34, 2) & 7
    try require(
      info >= 0 && info <= 16 * 1024 * 1024 && start + length <= entry.count
        && start + length <= 16 + entry.number(10, 2), "UDF 元数据长度超出支持范围。")
    if mode == 3 {
      try require(info == length, "嵌入数据长度不一致。")
      return entry.part(start, length)
    }
    let width = mode == 0 ? 8 : 16
    try require((mode == 0 || mode == 1) && length % width == 0, "此分配描述符格式尚不支持。")
    var bytes = Data()
    for p in stride(from: start, to: start + length, by: width) {
      let size = entry.number(p, 4)
      let addr = entry.number(p + 4, 4)
      let part = mode == 1 ? entry.number(p + 8, 2) : (entry[27] == 248 ? 0 : 1)
      try require(size > 0 && size <= info - bytes.count && (part == 0 || part == 1), "不支持的元数据区段。")
      let blocks = sectors(size)
      if part == 0 {
        try require(physical + addr + blocks - 1 <= last, "区段超出已刻录范围。")
        bytes.append(try reader.read(physical + addr, blocks).prefix(size))
      } else {
        try require(addr + blocks <= table.count, "虚拟区段超出分配表。")
        for j in 0..<blocks {
          try require(physical + table[addr + j] <= last, "无效的虚拟映射。")
          bytes.append(
            try reader.read(physical + table[addr + j]).prefix(min(2048, size - j * 2048)))
        }
      }
    }
    try require(bytes.count == info, "目录数据长度不一致。")
    return bytes
  }
}
