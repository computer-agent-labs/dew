import Foundation

/// The AppKit twin of Dew: this build's app has no SwiftUI.
enum TwinBuild {
  static let isTwin = true

  /// Printed once at launch, so a measuring run can prove which arm it ran: the twin,
  /// whether the frame's glass is on (`DEW_TWIN_BARE=1` turns it off), and which route draws what today's app
  /// draws with RenderBox (`DEW_TWIN_RENDER`, `TwinRenderPath`: the New Page gradient and the card shadow's slices).
  static let launchLine: String = {
    let bare = ProcessInfo.processInfo.environment["DEW_TWIN_BARE"] == "1"
    return "DEW_ARM twin=appkit glass=\(bare ? "bare" : "on") render=\(TwinRenderPath.chosen.rawValue)"
  }()

  @MainActor static func announce() {
    // The New Page backdrop's path, for every E2E run's first line until a backdrop is drawn.
#if DEW_E2E
    E2EBackdropPath.current = TwinSwiftUIGradient.pathName
#endif
    print(launchLine)
    fflush(stdout)
    FileHandle.standardError.write((launchLine + "\n").data(using: .utf8)!)
    // The public gradient route's shader compiles in the background from launch, before the first New Page.
    if TwinGradientPath.chosen == .public { TwinGradientMetal.warmUp() }
  }
}
