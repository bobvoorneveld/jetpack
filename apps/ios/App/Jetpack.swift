import SwiftUI

@main struct JetpackApp: App {
  var body: some Scene {
    WindowGroup {
      if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
        Explore()
      } else {
        Color.clear
      }
    }
  }
}
