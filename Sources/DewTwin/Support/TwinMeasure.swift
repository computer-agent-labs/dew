import Foundation

/// Measuring switches for the twin's launch (the AppKit launch runs): read once from the environment.
enum TwinMeasure {
  /// `DEW_TWIN_CI=0`: no Core Image filters where the first window draws them (the page rows' titles and icons, the
  /// title pill's icon, the agent glows' blur). The twin's launch waited ~1.15 s, silent, before its first window, and
  /// these are the Core Image work in that frame that today's app doesn't have; with this off a launch says whether
  /// that's the wait.
  static let coreImage = ProcessInfo.processInfo.environment["DEW_TWIN_CI"] != "0"
}
