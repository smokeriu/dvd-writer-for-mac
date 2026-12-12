import SwiftUI
import UniformTypeIdentifiers

struct DiscBrowser: View {
  @ObservedObject var model: Library
  let disc: Disc
  @AppStorage("ejectAfterWriting") private var ejectAfterWriting = true
  @AppStorage("verification") private var verification = Verification.skip
  @State private var hovering = false
  private var rows: [Row] { model.queueTab ? model.queue : model.entries }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 16) {
        DiscArt(size: 52)
        VStack(alignment: .leading, spacing: 6) {
          HStack(spacing: 12) {
            Text(disc.name).font(.system(size: 22, weight: .semibold))
              .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Availability(disc: disc).fixedSize()
          }
          Text("\(disc.details)  ·  \(disc.count) 个区段").foregroundStyle(.secondary)
        }
        Spacer()
        if disc.writable {
          VStack(alignment: .trailing, spacing: 4) {
            Text(bytes(disc.free * 2048)).font(.title2.weight(.medium)).monospacedDigit()
            Text("剩余可写空间").font(.callout).foregroundStyle(.secondary)
          }.fixedSize()
        }
      }.padding(.vertical, 24)
      HStack(spacing: 22) {
        tab("光盘文件", queue: false)
        if disc.writable { tab("待写入", queue: true) }
        Spacer()
        if disc.writable {
          Button {
            model.choose()
          } label: {
            Label("添加文件", systemImage: "plus")
          }.buttonStyle(ActionStyle()).disabled(model.busy)
        }
      }
      Divider()
      toolbar.padding(.vertical, 8)
      contents
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.1)))
      HStack(spacing: 12) {
        if model.busy { ProgressView().controlSize(.small) }
        Text(model.status.isEmpty ? "\(rows.count) 个项目" : model.status)
          .font(.callout).foregroundStyle(.secondary).lineLimit(2)
        Spacer()
        if disc.writable {
          Picker("写入校验", selection: $verification) {
            ForEach(Verification.allCases, id: \.self) { mode in
              Text(mode.title).tag(mode)
            }
          }
          .pickerStyle(.menu).labelsHidden().frame(width: 102)
          .help(verification.explanation).disabled(model.busy)
          Toggle("写入后弹出光盘", isOn: $ejectAfterWriting)
            .toggleStyle(.checkbox).fixedSize().disabled(model.busy)
          Button("追加写入…") {
            model.burn(BurnOptions(verification: verification, eject: ejectAfterWriting))
          }
            .buttonStyle(ActionStyle(primary: true))
            .fixedSize()
            .disabled(model.busy || model.queue.isEmpty)
        }
      }.frame(height: 66)
    }
    .padding(.horizontal, 28)
    .overlay(
      RoundedRectangle(cornerRadius: 12).strokeBorder(
        hovering ? Color.accentColor : .clear, lineWidth: 2)
    )
    .dropDestination(for: URL.self) { urls, _ in
      guard disc.writable, model.selected == disc.id, !model.busy, !urls.isEmpty else {
        return false
      }
      model.add(urls)
      return true
    } isTargeted: {
      hovering = $0 && disc.writable && !model.busy
    }
  }

  private func tab(_ title: String, queue: Bool) -> some View {
    let active = model.queueTab == queue
    return Button {
      model.queueTab = queue
    } label: {
      HStack(spacing: 6) {
        Text(title).fontWeight(.medium)
        if queue {
          Text("\(model.queue.count)").font(.caption.monospacedDigit())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.primary.opacity(0.07), in: Capsule())
        }
      }
      .foregroundStyle(active ? .primary : .secondary)
      .frame(height: 42).contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if active { Capsule().frame(height: 2) }
      }
    }
    .buttonStyle(.plain).disabled(model.busy)
    .accessibilityAddTraits(active ? .isSelected : [])
  }

  private var toolbar: some View {
    HStack(spacing: 6) {
      if model.queueTab {
        Text("追加到根目录").foregroundStyle(.secondary)
        Spacer()
        Button {
          model.removeSelected()
        } label: {
          Label("移除", systemImage: "minus.circle")
        }.disabled(model.queueSelection.isEmpty)
      } else {
        if let root = disc.mount, let current = model.directory,
          root.standardizedFileURL.path != current.standardizedFileURL.path
        {
          Button {
            model.open(current.deletingLastPathComponent())
          } label: {
            Image(systemName: "chevron.left")
          }.help("返回上级目录")
          Text(current.lastPathComponent).lineLimit(1)
        } else {
          Text("根目录").foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          model.export()
        } label: {
          Label("拷贝到 Mac", systemImage: "square.and.arrow.down")
        }.disabled(model.selection.isEmpty)
      }
    }
    .buttonStyle(ActionStyle()).disabled(model.busy)
  }

  @ViewBuilder private var contents: some View {
    if !model.queueTab && model.readingDirectory {
      ProgressView("正在读取光盘目录…")
    } else if rows.isEmpty {
      VStack(spacing: 12) {
        Image(systemName: model.queueTab ? "doc.badge.plus" : "folder").font(.system(size: 28))
        Text(model.queueTab ? "拖入要追加的文件或文件夹" : (disc.mount == nil ? "等待光盘挂载" : "文件夹为空"))
      }.foregroundStyle(.secondary)
    } else {
      Table(rows, selection: model.queueTab ? $model.queueSelection : $model.selection) {
        TableColumn("名称") { row in
          Label(row.url.lastPathComponent, systemImage: row.directory ? "folder" : "doc")
            .lineLimit(1).help(row.url.path)
        }
        TableColumn("大小") { row in
          Text(row.directory ? "文件夹" : bytes(row.size)).foregroundStyle(.secondary)
        }.width(90)
      }
      .tableStyle(.inset(alternatesRowBackgrounds: false))
      .environment(\.defaultMinListRowHeight, 30)
      .contextMenu(forSelectionType: URL.self) { ids in
        if !model.queueTab, !ids.isEmpty {
          Button("拷贝到 Mac…") {
            model.selection = ids
            model.export()
          }.disabled(model.busy)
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
  }
}
