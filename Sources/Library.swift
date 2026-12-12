import AppKit
import Combine

@MainActor final class Library: ObservableObject {
  @Published private(set) var discs: [Disc] = []
  @Published private(set) var selected: UInt64?
  @Published var entries: [Row] = []
  @Published private var queues: [Disc.ID: [Row]] = [:]
  var queue: [Row] { disc.map { pending(for: $0) } ?? [] }
  func pending(for disc: Disc) -> [Row] { queues[disc.id] ?? [] }

  func removeSelected() {
    guard !busy, let selected else { return }
    queues[selected]?.removeAll { queueSelection.contains($0.id) }
    queueSelection = []
  }

  @Published var directory: URL?
  @Published var selection: Set<URL> = []
  @Published var queueSelection: Set<URL> = []
  @Published var queueTab = false
  @Published var busy = false
  @Published var status = ""
  @Published var problem: String?
  @Published private(set) var scanning = false
  private var refreshPending = false
  @Published var readingDirectory = false
  private var directoryRead: DirectoryListing?
  var disc: Disc? { discs.first { $0.id == selected } }

  func select(_ id: Disc.ID?) {
    guard !busy, selected != id, id == nil || discs.contains(where: { $0.id == id }) else { return }
    selected = id
    status = ""
    resetBrowser()
  }

  private func resetBrowser() {
    queueSelection = []
    queueTab = false
    open(disc?.mount)
  }

  func refresh(reloadDirectory: Bool = true) {
    guard !busy else {
      refreshPending = true
      return
    }
    busy = true
    scanning = true
    Task {
      var list: [Disc]
      repeat {
        refreshPending = false
        list = await Task.detached { Disc.all() }.value
      } while refreshPending
      updateDiscs(list, reloadDirectory: reloadDirectory)
      scanning = false
      busy = false
    }
  }

  // A mount path or drive can be reused by another disc. Only follow the same media ID.
  func updateDiscs(_ list: [Disc], reloadDirectory: Bool = false) {
    let previous = disc
    discs = list.sorted { $0.device.localizedStandardCompare($1.device) == .orderedAscending }
    let present = Set(discs.map(\.id))
    queues = queues.filter { present.contains($0.key) }
    guard selected != nil else { return }
    guard let current = disc else {
      selected = nil
      resetBrowser()
      if status.isEmpty, let previous { status = "「\(previous.name)」已移除。" }
      return
    }
    if previous?.mount != current.mount || previous?.writable != current.writable {
      resetBrowser()
    } else if reloadDirectory || directory == nil {
      open(directory ?? current.mount)
    }
  }

  func open(_ folder: URL?) {
    directoryRead?.cancel()
    directoryRead = nil
    selection = []
    entries = []
    directory = folder
    readingDirectory = false
    guard let folder else { return }
    do {
      let reader = try DirectoryListing(folder)
      directoryRead = reader
      readingDirectory = true
      Task {
        let result = await reader.result.result
        guard directoryRead === reader else { return }
        directoryRead = nil
        readingDirectory = false
        switch result {
        case .success(let rows): entries = rows
        case .failure(let error): problem = error.localizedDescription
        }
      }
    } catch { problem = error.localizedDescription }
  }
  func add(_ urls: [URL]) {
    guard !busy, let disc, disc.writable, !urls.isEmpty else { return }
    do {
      var result = queue
      var names = Set(queue.map { folded($0.url.lastPathComponent) })
      for url in urls where !result.contains(where: { $0.url == url }) {
        try require(
          names.insert(folded(url.lastPathComponent)).inserted,
          "待写入列表中有同名项目：\(url.lastPathComponent)")
        result.append(try Row(url))
      }
      queues[disc.id] = result
      queueTab = true
    } catch { problem = error.localizedDescription }
  }
  func choose() {
    guard !busy, let disc, disc.writable else { return }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.prompt = "添加"
    panel.message = "选择要追加到光盘根目录的文件或文件夹"
    if panel.runModal() == .OK, selected == disc.id { add(panel.urls) }
  }
  func burn(_ options: BurnOptions) {
    guard !busy, let disc, disc.writable, !queue.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = "追加到「\(disc.name)」（\(disc.device)）？"
    let completion = options.eject ? "成功后自动弹出光盘。" : "完成后保留光盘。"
    alert.informativeText = "将向 DVD-R 永久写入 \(queue.count) 个所选项目。\(options.verification.explanation)\(completion)请保持光驱连接。"
    alert.addButton(withTitle: "追加写入")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn, !busy, selected == disc.id else { return }
    let urls = queue.map(\.url)
    busy = true
    AppDelegate.recording = true
    status = "正在准备"
    let reader = directoryRead
    open(nil)
    Task {
      if let reader { _ = await reader.result.result }
      do {
        let outcome = try await Task.detached {
          try disc.append(urls, options: options) { text in
            DispatchQueue.main.async { self.status = text }
          }
        }.value
        finishBurn(on: disc, verification: options.verification, outcome: outcome)
      } catch {
        problem = error.localizedDescription
        status = "本次追加未能正常完成。"
      }
      AppDelegate.recording = false
      busy = false
      refresh()
    }
  }

  func finishBurn(on original: Disc, verification: Verification, outcome: BurnOutcome) {
    queues[original.id] = nil
    selected = nil
    resetBrowser()
    switch outcome {
    case .ejected:
      status = "\(verification.completion)，已弹出「\(original.name)」。"
    case .retained(let mounted):
      selected = mounted.id
      status = "\(verification.completion)。"
    case .ejectFailed(let mounted, let error):
      selected = mounted?.id
      status = "\(verification.completion)，自动弹出失败。"
      problem = "\(status)\n\(error)\n请手动弹出，无需重复写入。"
    case .verificationFailed(let error):
      status = "写入完成，\(verification.title)未通过。"
      problem = "\(status)\n\(error)\n请检查光盘内容，避免重复写入。"
    case .mountFailed(let error):
      status = verification == .files ? "写入完成，未能挂载并校验文件。" : "\(verification.completion)，未能重新挂载。"
      problem = "\(status)\n\(error)"
    }
  }

  func eject() {
    guard !busy, let disc else { return }
    busy = true
    status = "正在弹出「\(disc.name)」…"
    let reader = directoryRead
    open(nil)
    Task {
      if let reader { _ = await reader.result.result }
      let error = await Task.detached { DWEjectMedia(disc.device, disc.id) }.value
      if let error {
        problem = error
        status = "未能弹出「\(disc.name)」。"
      } else {
        queues[disc.id] = nil
        selected = nil
        resetBrowser()
        status = "已弹出「\(disc.name)」。"
      }
      busy = false
      refresh()
    }
  }
  func export() {
    guard !busy, let disc, !selection.isEmpty else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "拷贝到此处"
    guard panel.runModal() == .OK, !busy, selected == disc.id, let folder = panel.url else {
      return
    }
    let sources = Array(selection)
    busy = true
    status = "正在从光盘拷贝…"
    Task {
      do {
        try await Task.detached {
          let fm = FileManager.default
          for file in sources {
            try require(
              !fm.fileExists(atPath: folder.appendingPathComponent(file.lastPathComponent).path),
              "目标文件夹中已有「\(file.lastPathComponent)」。请选择其他位置。")
          }
          let temp = folder.appendingPathComponent(".dvd-writer-" + UUID().uuidString)
          try fm.createDirectory(at: temp, withIntermediateDirectories: false)
          defer { try? fm.removeItem(at: temp) }
          for file in sources {
            let staged = temp.appendingPathComponent(file.lastPathComponent)
            try fm.copyItem(at: file, to: staged)
            try fm.moveItem(at: staged, to: folder.appendingPathComponent(file.lastPathComponent))
          }
        }.value
        status = "已拷贝到「\(folder.lastPathComponent)」。"
      } catch {
        problem = error.localizedDescription
        status = "拷贝中止。"
      }
      busy = false
      if refreshPending { refresh(reloadDirectory: false) }
    }
  }
}
