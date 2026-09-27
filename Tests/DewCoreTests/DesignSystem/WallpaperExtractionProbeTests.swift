import CoreGraphics
import Darwin
import ImageIO
import XCTest
@testable import DewCore

/// Opt-in measurements behind the new-page wallpaper memory fix (`touch /tmp/dew-wallpaper-probe`; run one test per
/// process with `-only-testing:` so each starts from a clean footprint). Uses today's macOS desktop picture, decoded
/// like `WallpaperCache` (ImageIO thumbnail, 3024 px long edge = a 14" MacBook Pro screen).
/// - `testSharedMetalExtraction`: the pre-fix path (shared Metal contexts) — ~+360 MB kept after one extraction.
/// - `testScopedSoftwareExtraction`: the fixed path — transient, then back near the decode's own cost.
/// - `testScopedSoftwareGivesTheSameColoursForEveryWallpaper`: before/after colours for every installed picture.
final class WallpaperExtractionProbeTests: XCTestCase {
  override func setUpWithError() throws {
    guard FileManager.default.fileExists(atPath: "/tmp/dew-wallpaper-probe") else { throw XCTSkip("Opt-in: touch /tmp/dew-wallpaper-probe") }
    guard !DailyWallpaper.candidates().isEmpty else { throw XCTSkip("no desktop pictures") }
  }

  private func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) {
      $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
  }

  private func decode(_ url: URL, longEdge: Int = 3024) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longEdge]
    return CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), options as CFDictionary)
  }

  private var today: URL { DailyWallpaper.pick(from: DailyWallpaper.candidates(), on: Date())! }
  private func wait(_ seconds: Double) { autoreleasepool { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) } }

  private func measure(_ label: String, renderer: KeyColorExtraction.Renderer) {
    wait(0.5)
    let base = footprintMB()
    var image: CGImage? = autoreleasepool { decode(today) }
    wait(0.5)
    let decoded = footprintMB()
    let t0 = Date()
    let colors = autoreleasepool { KeyColorExtraction.colors(of: image!, renderer: renderer) }
    let ms = Date().timeIntervalSince(t0) * 1000
    wait(0.5)
    let extracted = footprintMB()
    wait(3)
    let steady = footprintMB()
    image = nil
    wait(3)
    let released = footprintMB()
    print(String(format: "PROBE %@: base %.1f MB → decoded +%.1f → colours (%.0f ms) +%.1f → 3 s later +%.1f → image released, 3 s later +%.1f; %@",
                 label, base, decoded - base, ms, extracted - base, steady - base, released - base, describe(colors)))
  }

  func testSharedMetalExtraction() { measure("shared Metal contexts (before)", renderer: .shared) }
  func testScopedSoftwareExtraction() { measure("scoped software contexts (after)", renderer: .scopedSoftware) }

  func testScopedSoftwareGivesTheSameColoursForEveryWallpaper() {
    var worst = 0
    for url in DailyWallpaper.candidates() {
      let image = decode(url)!
      let before = autoreleasepool { KeyColorExtraction.colors(of: image) }
      let after = autoreleasepool { KeyColorExtraction.colors(of: image, renderer: .scopedSoftware) }
      let pairs: [(RGBA?, RGBA?)] = [(before.average, after.average), (before.accent, after.accent), (before.neutral, after.neutral),
                                     (before.neutralDark, after.neutralDark)]
      let diff = pairs.map { a, b -> Int in
        guard let a, let b else { return a == nil && b == nil ? 0 : 255 }
        return Int((max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) * 255).rounded())
      }.max() ?? 0
      worst = max(worst, diff)
      print("PROBE \(url.lastPathComponent): max channel difference \(diff)/255\n   before \(describe(before))\n   after  \(describe(after))")
    }
    print("PROBE worst: \(worst)/255")
    XCTAssertLessThanOrEqual(worst, 2)
  }

  private func describe(_ c: WallpaperColors) -> String {
    func hex(_ c: RGBA?) -> String {
      guard let c else { return "-" }
      return String(format: "#%02x%02x%02x", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded()))
    }
    return "average \(hex(c.average)) accent \(hex(c.accent)) neutral \(hex(c.neutral)) neutralDark \(hex(c.neutralDark))"
  }
}
