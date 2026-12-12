import SwiftUI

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
