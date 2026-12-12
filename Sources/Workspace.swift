import SwiftUI

func bytes(_ count: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
}

extension Disc {
  var details: String {
    [type, format.uppercased(), device].filter { !$0.isEmpty }.joined(separator: "  ·  ")
  }

  var availability: String {
    mount == nil ? "未挂载" : writable ? "可追加" : "只读"
  }
}

struct ActionStyle: ButtonStyle {
  var primary = false
  var selected = false
  @Environment(\.isEnabled) private var enabled
  @Environment(\.colorScheme) private var scheme
  @State private var hovering = false

  func makeBody(configuration: Configuration) -> some View {
    let ink: Color = scheme == .dark ? .white : .black
    let intensity =
      configuration.isPressed ? 0.13 : selected ? 0.08 : hovering && enabled ? 0.05 : 0
    return configuration.label
      .font(.system(size: 13, weight: primary || selected ? .medium : .regular))
      .foregroundStyle(primary && enabled ? (scheme == .dark ? Color.black : .white) : .primary)
      .padding(.horizontal, primary ? 15 : 9)
      .frame(minHeight: primary ? 34 : 30)
      .background(
        primary ? ink.opacity(!enabled ? 0.17 : hovering ? 0.78 : 0.91) : ink.opacity(intensity),
        in: RoundedRectangle(cornerRadius: primary ? 18 : 8)
      )
      .contentShape(Rectangle())
      .opacity(enabled ? (primary && configuration.isPressed ? 0.7 : 1) : 0.5)
      .onHover { hovering = $0 }
  }
}

struct Workspace: View {
  @StateObject private var model = Library()
  var body: some View {
    LibraryView(model: model)
      .onAppear { model.refresh() }
      .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification))
    {
      _ in model.open(nil)
    }
      .onReceive(
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)
          .merge(
            with: NSWorkspace.shared.notificationCenter.publisher(
              for: NSWorkspace.didUnmountNotification))
      ) { _ in model.refresh(reloadDirectory: false) }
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

struct LibraryView: View {
  @ObservedObject var model: Library
  @State private var showSidebar = true
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: 0) {
      if showSidebar {
        sidebar
        Rectangle().fill(.primary.opacity(0.07)).frame(width: 1)
          .background(Color(white: scheme == .dark ? 0.085 : 0.968))
      }
      VStack(spacing: 0) {
        header
        if let disc = model.disc {
          DiscBrowser(model: model, disc: disc).id(disc.id)
        } else {
          Home(model: model)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(scheme == .dark ? Color(white: 0.115) : .white)
    }
    .ignoresSafeArea(.container, edges: .top)
    .frame(minWidth: 800, minHeight: 510)
  }

  private var toggle: some View {
    Button {
      showSidebar.toggle()
    } label: {
      Image(systemName: "sidebar.left").font(.system(size: 15)).foregroundStyle(.secondary)
    }
    .buttonStyle(ActionStyle())
    .help(showSidebar ? "隐藏侧边栏" : "显示侧边栏")
    .keyboardShortcut("s", modifiers: [.command, .control])
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Spacer()
        toggle
      }.frame(height: 48)
      Button {
        model.select(nil)
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "house").frame(width: 17)
          Text("主页")
          Spacer()
        }.frame(height: 35)
      }
      .buttonStyle(ActionStyle(selected: model.selected == nil))
      .disabled(model.busy)
      .keyboardShortcut("1", modifiers: .command)

      Text("光盘").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
        .padding(.horizontal, 10).padding(.top, 25).padding(.bottom, 7)
      ScrollView {
        VStack(spacing: 3) {
          if model.discs.isEmpty {
            Text(model.scanning ? "正在检测…" : "暂无光盘")
              .foregroundStyle(.tertiary).frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 10).padding(.vertical, 6)
          }
          ForEach(model.discs) { disc in
            Button {
              model.select(disc.id)
            } label: {
              HStack(spacing: 10) {
                Image(systemName: "opticaldisc").font(.system(size: 15)).frame(width: 17)
                Text(disc.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text(disc.device).font(.caption).foregroundStyle(.secondary)
              }.frame(height: 35)
            }
            .buttonStyle(ActionStyle(selected: disc.id == model.selected))
            .disabled(model.busy)
            .help("\(disc.name) · \(disc.details) · \(disc.availability)")
          }
        }
      }
      Button {
        NSApplication.shared.orderFrontStandardAboutPanel(nil)
      } label: {
        HStack(spacing: 10) {
          Image(systemName: "opticaldiscdrive").font(.system(size: 16))
          Text("DVD Writer").fontWeight(.medium)
          Spacer()
          Image(systemName: "info.circle").foregroundStyle(.secondary)
        }.frame(height: 36)
      }
      .buttonStyle(ActionStyle()).help("关于 DVD Writer")
    }
    .padding(.horizontal, 11).padding(.bottom, 12)
    .frame(width: 218)
    .background(Color(white: scheme == .dark ? 0.085 : 0.968))
  }

  private var header: some View {
    HStack(spacing: 6) {
      if !showSidebar { toggle.padding(.leading, 68) }
      if let disc = model.disc {
        Button("主页") { model.select(nil) }
          .buttonStyle(ActionStyle()).disabled(model.busy)
        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
        Text(disc.name).fontWeight(.medium).lineLimit(1).padding(.leading, 6)
      } else {
        Text("主页").fontWeight(.medium).padding(.leading, 9)
      }
      Spacer()
      if !model.discs.isEmpty {
        RefreshButton(model: model, primary: false)
      }
      if model.disc != nil {
        Button {
          model.eject()
        } label: {
          Label("弹出光盘", systemImage: "eject")
        }
        .buttonStyle(ActionStyle()).keyboardShortcut("e").disabled(model.busy)
      }
    }
    .padding(.horizontal, 15).frame(height: 48)
  }
}

private struct RefreshButton: View {
  @ObservedObject var model: Library
  let primary: Bool

  var body: some View {
    Button {
      model.refresh()
    } label: {
      HStack(spacing: 6) {
        if model.scanning {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: "arrow.clockwise")
        }
        Text(model.scanning ? "正在检测…" : primary ? "重新检测" : "刷新")
      }
    }
    .buttonStyle(ActionStyle(primary: primary)).keyboardShortcut("r").disabled(model.busy)
  }
}

private struct Home: View {
  @ObservedObject var model: Library

  var body: some View {
    VStack(spacing: 0) {
      if model.discs.isEmpty {
        Spacer()
        DiscArt(size: 92).padding(.bottom, 24)
        Text("等待光盘").font(.system(size: 25, weight: .semibold))
        Text("连接光驱并插入数据光盘，挂载后会自动显示在这里。")
          .font(.system(size: 14)).foregroundStyle(.secondary).padding(.top, 10)
        RefreshButton(model: model, primary: true).padding(.top, 24)
        Spacer()
      } else {
        GeometryReader { bounds in
          ScrollView {
            VStack(alignment: .leading, spacing: 20) {
              Text("选择要处理的光盘").font(.system(size: 25, weight: .semibold))
              VStack(spacing: 0) {
                ForEach(model.discs) { disc in
                  if disc.id != model.discs.first?.id { Divider().padding(.leading, 78) }
                  DiscRow(disc: disc, pending: model.pending(for: disc).count) {
                    model.select(disc.id)
                  }
                }
              }
              .disabled(model.busy)
              .background(Color(nsColor: .textBackgroundColor))
              .clipShape(RoundedRectangle(cornerRadius: 18))
              .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)))
              .shadow(color: .black.opacity(0.05), radius: 8, y: 3)
            }
            .frame(maxWidth: 580).padding(32)
            .frame(maxWidth: .infinity, minHeight: bounds.size.height)
          }
        }
      }
      Text(model.status).foregroundStyle(.secondary).lineLimit(2).padding(.horizontal)
        .frame(height: 48)
    }
  }
}

private struct DiscRow: View {
  let disc: Disc
  let pending: Int
  let select: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: select) {
      HStack(spacing: 16) {
        DiscArt(size: 44)
        VStack(alignment: .leading, spacing: 6) {
          Text(disc.name).font(.system(size: 15, weight: .medium))
            .lineLimit(1).truncationMode(.middle)
          Text(disc.mount == nil ? disc.device : disc.details).foregroundStyle(.secondary).font(
            .callout)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 6) {
          Availability(disc: disc)
          if disc.writable {
            Text(pending > 0 ? "\(pending) 项待写入" : "剩余 \(bytes(disc.free * 2048))")
              .font(.callout).foregroundStyle(.secondary)
          }
        }.fixedSize()
        Image(systemName: "chevron.right").font(.callout.weight(.medium)).foregroundStyle(
          .secondary)
      }
      .padding(18).background(.primary.opacity(hovering ? 0.045 : 0))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).onHover { hovering = $0 }.help("打开「\(disc.name)」 · \(disc.device)")
  }
}

struct Availability: View {
  let disc: Disc

  var body: some View {
    HStack(spacing: 5) {
      Circle().fill(disc.writable ? Color.green : .secondary).frame(width: 6, height: 6)
      Text(disc.availability).font(.callout)
    }
  }
}

struct DiscArt: View {
  let size: CGFloat
  var body: some View {
    ZStack {
      Circle().fill(
        AngularGradient(
          colors: [
            Color(white: 0.86), .white, Color(red: 0.75, green: 0.84, blue: 0.94),
            Color(white: 0.71), .white, Color(red: 0.86, green: 0.84, blue: 0.98),
            Color(white: 0.77), .white, Color(red: 0.78, green: 0.91, blue: 0.9),
            Color(white: 0.86),
          ], center: .center))
      ForEach(0..<12) { index in
        Circle().inset(by: CGFloat(index) * size / 36).stroke(.black.opacity(0.065), lineWidth: 0.5)
      }
      Circle().fill(.white.opacity(0.5)).frame(width: size * 0.35)
      Circle().stroke(.black.opacity(0.15), lineWidth: 0.75).frame(width: size * 0.35)
      Circle().fill(.black).frame(width: size * 0.19).blendMode(.destinationOut)
    }
    .frame(width: size, height: size).compositingGroup()
    .shadow(color: .black.opacity(0.13), radius: size * 0.06, y: size * 0.04)
    .accessibilityHidden(true)
  }
}
