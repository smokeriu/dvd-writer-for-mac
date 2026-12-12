import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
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
    Window("DVD Writer", id: "library") { Workspace() }
      .windowStyle(.hiddenTitleBar)
      .defaultSize(width: 1000, height: 650)
  }
}
