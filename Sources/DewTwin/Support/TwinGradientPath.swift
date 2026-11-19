import Foundation
import os

/// Which route draws the New Page gradient (`DEW_TWIN_GRADIENT`, read once): `renderbox` (the default: RenderBox, the
/// private framework SwiftUI draws with), `public` (the twin's own Metal shader doing RenderBox's arithmetic with
/// public API only, `TwinGradientMetal`) or `cg` (Core Graphics, 1-2 levels off). The launch line names it
/// (`TwinBuild.launchLine`); the first draw prints which one drew, and how.
enum TwinGradientPath: String {
  case renderbox, `public`, cg

  static let chosen: TwinGradientPath = TwinGradientPath(rawValue: ProcessInfo.processInfo.environment["DEW_TWIN_GRADIENT"] ?? "") ?? .renderbox

  /// `DEW_TWIN_GRADIENT_METAL_LAYER=1`: the public route presents through a `CAMetalLayer` (Core Animation's image-queue
  /// path, as RenderBox's own layer) rather than a surface set as `contents`.
  static let metalLayer = ProcessInfo.processInfo.environment["DEW_TWIN_GRADIENT_METAL_LAYER"] == "1"

  /// `DEW_TWIN_GRADIENT_TIMING=1`: every redraw's time on stderr (`twin.gradient draw …`), plus a signpost interval
  /// ("Gradient draw", subsystem com.dewbrowser.twin) either way.
  static let timesDraws = ProcessInfo.processInfo.environment["DEW_TWIN_GRADIENT_TIMING"] == "1"
  private static let signposter = OSSignposter(subsystem: "com.dewbrowser.twin", category: "gradient")
  nonisolated(unsafe) private static var announced = false
  nonisolated(unsafe) private static var count = 0
  nonisolated(unsafe) private static var total = 0.0
  nonisolated(unsafe) private static var longest = 0.0

  /// Runs one redraw (`body` returns how it drew), timed.
  @MainActor
  static func draw(_ pixels: (width: Int, height: Int), _ body: () -> String) {
    let state = signposter.beginInterval("Gradient draw", "\(pixels.width)x\(pixels.height)")
    let start = DispatchTime.now().uptimeNanoseconds
    let how = body()
    let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    signposter.endInterval("Gradient draw", state)
    count += 1
    total += ms
    longest = max(longest, ms)
    if !announced {
      announced = true
      log("twin.gradient path=\(chosen.rawValue) drew=\(how) first \(pixels.width)x\(pixels.height) \(String(format: "%.2f", ms)) ms")
    } else if timesDraws {
      log("twin.gradient draw \(pixels.width)x\(pixels.height) \(how) \(String(format: "%.2f", ms)) ms (n \(count), mean \(String(format: "%.2f", total / Double(count))), max \(String(format: "%.2f", longest)))")
    }
  }

  private static func log(_ line: String) {
    FileHandle.standardError.write(Data((line + "\n").utf8))
  }
}
