import AppKit
import SwiftUI
import UniformTypeIdentifiers

private func bytes(_ count: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
}
@MainActor private final class Library: ObservableObject {
  @Published var discs: [Disc] = []
  @Published var selected: UInt64?
  @Published var entries: [Row] = []
  @Published var queue: [Row] = []
  @Published var directory: URL?
  @Published var selection: Set<URL> = []
  @Published var queueSelection: Set<URL> = []
  @Published var queueTab = false
  @Published var busy = false
  @Published var status = ""
  @Published var problem: String?
  @Published var hovering = false
  @Published var readingDirectory = false
  private var directoryRead: DirectoryListing?
  var disc: Disc? { discs.first { $0.id == selected } }
  func refresh() {
    guard !busy else { return }
    busy = true
    Task {
      let list = await Task.detached { Disc.all() }.value
      let previous = selected
      discs = list
      selected = list.first(where: { $0.id == previous })?.id ?? list.first?.id
      busy = false
      if previous == selected { open(disc?.mount) }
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
    guard !busy else { return }
    do {
      var result = queue
      var names = Set(queue.map { folded($0.url.lastPathComponent) })
      for url in urls where !result.contains(where: { $0.url == url }) {
        try require(
          names.insert(folded(url.lastPathComponent)).inserted,
          "待写入列表中有同名项目：\(url.lastPathComponent)")
        result.append(try Row(url))
      }
      queue = result
      queueTab = true
    } catch { problem = error.localizedDescription }
  }
  func choose() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = true
    panel.prompt = "添加"
    panel.message = "选择要追加到光盘根目录的文件或文件夹"
    if panel.runModal() == .OK { add(panel.urls) }
  }
  func burn() {
    guard !busy, let disc, disc.writable, !queue.isEmpty else { return }
    let alert = NSAlert()
    alert.messageText = "追加到「\(disc.name)」？"
    alert.informativeText = "将向 DVD-R 永久写入 \(queue.count) 个所选项目，并读回校验。写入期间请保持光驱连接。"
    alert.addButton(withTitle: "追加写入")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let urls = queue.map(\.url)
    busy = true
    AppDelegate.recording = true
    status = "正在准备"
    Task {
      do {
        try await Task.detached {
          try disc.append(urls) { text in
            DispatchQueue.main.async { self.status = text }
          }
        }.value
        queue = []
        queueSelection = []
        queueTab = false
        status = "追加完成，新增文件已读回校验。"
      } catch {
        problem = error.localizedDescription
        status = "本次追加未通过完整校验。"
      }
      AppDelegate.recording = false
      busy = false
      refresh()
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
        status = "已弹出「\(disc.name)」。"
      }
      busy = false
      refresh()
    }
  }
  func export() {
    guard !busy, !selection.isEmpty else { return }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.prompt = "拷贝到此处"
    guard panel.runModal() == .OK, let folder = panel.url else { return }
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
    }
  }
}

private struct DiscArt: View {
  var body: some View {
    ZStack {
      Circle().fill(
        AngularGradient(
          colors: [
            .gray, Color(red: 0.73, green: 0.89, blue: 0.98), .white,
            Color(red: 0.46, green: 0.52, blue: 0.69), Color(red: 0.80, green: 0.70, blue: 0.87),
            Color(red: 0.88, green: 0.93, blue: 0.76), .gray,
          ], center: .center))
      Canvas { ctx, size in
        let r = size.width / 2
        for i in stride(from: r * 0.32, through: r - 1, by: 2.4) {
          ctx.stroke(
            Path(ellipseIn: CGRect(x: r - i, y: r - i, width: 2 * i, height: 2 * i)),
            with: .color(.black.opacity(0.13)), lineWidth: 0.55)
        }
      }
      Circle().fill(.white.opacity(0.45)).frame(width: 44, height: 44)
      Circle().fill(Color(red: 0.13, green: 0.17, blue: 0.22)).frame(width: 23, height: 23)
    }.frame(width: 142, height: 142).shadow(color: .black.opacity(0.3), radius: 8, y: 5)
      .accessibilityHidden(true)
  }
}

private struct Workspace: View {
  @StateObject private var model = Library()
  private let navy = Color(red: 0.13, green: 0.17, blue: 0.22)
  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 16) {
        Label("DVD Writer", systemImage: "opticaldiscdrive.fill").font(.title2.bold())
        Spacer().frame(height: 10)
        DiscArt().frame(maxWidth: .infinity)
        if model.discs.count > 1 {
          Picker("光盘", selection: $model.selected) {
            ForEach(model.discs) { Text($0.name).tag(Optional($0.id)) }
          }.labelsHidden().disabled(model.busy)
        }
        Text(model.disc?.name ?? "未检测到光盘").font(.title2.weight(.semibold)).lineLimit(2)
          .textSelection(.enabled)
        if let d = model.disc {
          Text(
            [d.type, d.format.uppercased(), d.writable ? "可追加" : "只读"].filter { !$0.isEmpty }
              .joined(separator: "  ·  ")
          )
          .font(.callout)
          Divider().overlay(.white.opacity(0.23))
          Text("剩余可写空间").font(.callout).opacity(0.75)
          Text(bytes(d.free * 2048)).font(.system(size: 26, weight: .medium, design: .rounded))
            .monospacedDigit()
          Text("已记录 \(d.count) 个区段").font(.caption).opacity(0.8)
        } else {
          Text("连接光驱并插入数据 DVD。").font(.callout).opacity(0.8)
        }
        Spacer()
        HStack(spacing: 16) {
          Button {
            model.refresh()
          } label: {
            Label("刷新光盘", systemImage: "arrow.clockwise")
          }
          Button {
            model.eject()
          } label: {
            Label("弹出光盘", systemImage: "eject")
          }
          .keyboardShortcut("e", modifiers: .command)
          .disabled(model.disc == nil)
        }
        .buttonStyle(.plain).disabled(model.busy)
      }.padding(24).frame(width: 224).frame(maxHeight: .infinity).foregroundStyle(.white)
        .background(navy)
      VStack(alignment: .leading, spacing: 16) {
        HStack {
          Picker("", selection: $model.queueTab) {
            Text("光盘文件").tag(false)
            Text("待写入（\(model.queue.count)）").tag(true)
          }.pickerStyle(.segmented).frame(width: 225)
          Spacer()
          Button {
            model.choose()
          } label: {
            Label("添加文件", systemImage: "plus")
          }.disabled(model.busy)
        }
        HStack {
          if !model.queueTab, let root = model.disc?.mount, let current = model.directory,
            root.standardizedFileURL.path != current.standardizedFileURL.path
          {
            Button {
              model.open(current.deletingLastPathComponent())
            } label: {
              Image(systemName: "chevron.left")
            }.help("返回上级目录")
          }
          Text(model.queueTab ? "追加到根目录" : model.directory?.lastPathComponent ?? "光盘目录")
            .font(.headline).lineLimit(1)
          Spacer()
          if model.queueTab {
            Button("移除") {
              model.queue.removeAll { model.queueSelection.contains($0.id) }
              model.queueSelection = []
            }
            .disabled(model.queueSelection.isEmpty || model.busy)
          } else {
            Button {
              model.export()
            } label: {
              Label("拷贝到 Mac", systemImage: "square.and.arrow.down")
            }
            .disabled(model.selection.isEmpty || model.busy)
          }
        }
        let rows = model.queueTab ? model.queue : model.entries
        if !model.queueTab && model.readingDirectory {
          ProgressView("正在读取光盘目录…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if rows.isEmpty {
          VStack(spacing: 14) {
            Image(systemName: model.queueTab ? "doc.badge.plus" : "opticaldisc").font(
              .system(size: 34)
            ).foregroundStyle(.secondary)
            Text(model.queueTab ? "拖入要追加的文件或文件夹" : (model.directory == nil ? "等待光盘挂载" : "文件夹为空"))
              .foregroundStyle(.secondary)
          }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          Table(rows, selection: model.queueTab ? $model.queueSelection : $model.selection) {
            TableColumn("名称") { row in
              Label(row.url.lastPathComponent, systemImage: row.directory ? "folder" : "doc")
                .lineLimit(1).help(row.url.path)
            }
            TableColumn("大小") { row in
              Text(row.directory ? "文件夹" : bytes(row.size)).foregroundStyle(.secondary)
            }
            .width(85)
          }.contextMenu(forSelectionType: URL.self) { ids in
            if !model.queueTab, !ids.isEmpty {
              Button("拷贝到 Mac…") {
                model.selection = ids
                model.export()
              }
            }
          } primaryAction: { ids in
            if !model.queueTab, !model.busy, let url = ids.first {
              if model.entries.first(where: { $0.id == url })?.directory == true {
                model.open(url)
              } else {
                NSWorkspace.shared.open(url)
              }
            }
          }
        }
        Divider()
        HStack(spacing: 12) {
          if model.busy { ProgressView().controlSize(.small) }
          Text(model.status.isEmpty ? "\(rows.count) 个项目" : model.status).font(.callout)
            .foregroundStyle(.secondary)
          Spacer()
          Button("追加写入…") { model.burn() }.buttonStyle(.borderedProminent)
            .disabled(model.busy || model.queue.isEmpty || model.disc?.writable != true)
        }
      }.padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
          RoundedRectangle(cornerRadius: 8).stroke(
            model.hovering ? Color.accentColor : Color.clear, lineWidth: 2)
        )
        .dropDestination(for: URL.self) { urls, _ in
          guard !model.busy else { return false }
          model.add(urls)
          return !urls.isEmpty
        } isTargeted: {
          model.hovering = $0
        }
    }
    .frame(minWidth: 760, minHeight: 465)
    .onAppear { model.refresh() }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.open(nil) }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
    ) { _ in model.refresh() }
    .onReceive(
      NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)
    ) { _ in model.refresh() }
    .onChange(of: model.selected) { _ in model.open(model.disc?.mount) }
    .alert(
      "DVD Writer",
      isPresented: Binding(get: { model.problem != nil }, set: { if !$0 { model.problem = nil } })
    ) {
      Button("好") { model.problem = nil }
    } message: {
      Text(model.problem ?? "")
    }
  }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
  static var recording = false
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if Self.recording {
      NSSound.beep()
      return .terminateCancel
    }
    return .terminateNow
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    !Self.recording
  }
}
struct DVDWriterApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
  var body: some Scene {
    Window("DVD Writer", id: "library") { Workspace() }.defaultSize(width: 890, height: 560)
  }
}


@main enum DVDWriterMain {
  @MainActor static func main() {
    let args = CommandLine.arguments
    if args.count == 3 && args[1] == DirectoryListing.argument {
      DirectoryListing.writeContents(of: URL(fileURLWithPath: args[2]))
      return
    }
    DVDWriterApp.main()
  }
}
