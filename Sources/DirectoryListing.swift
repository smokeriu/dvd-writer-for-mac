import Foundation

struct Row: Identifiable, Codable {
  let url: URL, directory: Bool, size: Int
  var id: URL { url }
  init(_ url: URL) throws {
    self.url = url
    let v = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
    directory = v.isDirectory == true
    size = v.fileSize ?? 0
  }
}

// An optical-volume open can block in macOS while a privacy prompt is pending.
// Isolate that read so an eject can release the volume before requesting an unmount.
final class DirectoryListing {
  static let argument = "--list-directory"
  private let process: Process
  let result: Task<[Row], Error>

  init(_ folder: URL) throws {
    let process = Process()
    let output = Pipe()
    process.executableURL = Bundle.main.executableURL
    process.arguments = [Self.argument, folder.path]
    process.standardOutput = output
    try process.run()
    self.process = process
    result = Task.detached {
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationReason == .exit && process.terminationStatus == 0 else {
        throw DiscError(data.isEmpty ? "目录读取已中断。" : String(decoding: data, as: UTF8.self))
      }
      return try PropertyListDecoder().decode([Row].self, from: data)
    }
  }

  func cancel() {
    if process.isRunning { process.terminate() }
  }

  static func writeContents(of folder: URL) {
    do {
      let rows = try FileManager.default.contentsOfDirectory(
        at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey]
      ).map(Row.init).sorted {
        if $0.directory != $1.directory { return $0.directory }
        return $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent)
          == .orderedAscending
      }
      let data = try PropertyListEncoder().encode(rows)
      try FileHandle.standardOutput.write(contentsOf: data)
    } catch {
      FileHandle.standardOutput.write(Data(error.localizedDescription.utf8))
      exit(EXIT_FAILURE)
    }
  }
}
