import AppKit
import XCTest
@testable import DewCore

/// A stand-in for AppKit's switch: a hosting subview whose layer holds the track the way macOS 26 and 27 draw an on
/// switch in a key window (seen on macOS 27.2): the tint clipped to sRGB, a 10 % black shade, the clipped tint at
/// 75 %, and the white knob.
@MainActor
final class SwitchTrackP3Tests: XCTestCase {
  private let mandarin = NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      ? NSColor(displayP3Red: 1, green: 0x99 / 255, blue: 0x57 / 255, alpha: 1)
      : NSColor(displayP3Red: 247 / 255, green: 92 / 255, blue: 0, alpha: 1)
  }

  private struct Track {
    let toggle: NSView
    let host: CALayer
    let fill: CALayer, shade: CALayer, fill75: CALayer, knob: CALayer
  }

  /// `tint` as AppKit leaves it on the track: resolved in `appearance`, clipped to sRGB.
  private func clipped(_ tint: NSColor, _ appearance: NSAppearance) throws -> CGColor {
    var resolved: CGColor?
    appearance.performAsCurrentDrawingAppearance { resolved = tint.cgColor }
    return try XCTUnwrap(resolved?.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil))
  }

  private func track(_ tint: NSColor, dark: Bool = false) throws -> Track {
    let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
    let toggle = NSView(frame: NSRect(x: 0, y: 0, width: 44, height: 20))
    toggle.appearance = appearance
    let hosting = NSView(frame: toggle.bounds)
    hosting.wantsLayer = true
    toggle.addSubview(hosting)
    let host = try XCTUnwrap(hosting.layer)
    let edge = try clipped(tint, appearance)
    func layer(_ color: CGColor) -> CALayer { let l = CALayer(); l.backgroundColor = color; host.addSublayer(l); return l }
    return Track(toggle: toggle, host: host, fill: layer(edge), shade: layer(CGColor(gray: 0, alpha: 0.1)),
                 fill75: layer(edge.copy(alpha: 0.75)!), knob: layer(CGColor(gray: 1, alpha: 1)))
  }

  /// `color` in Display P3, 0…255 a channel, and its alpha.
  private func p3(_ color: CGColor?) throws -> (rgb: [Int], alpha: CGFloat) {
    let c = try XCTUnwrap(color?.converted(to: CGColorSpace(name: CGColorSpace.displayP3)!, intent: .defaultIntent, options: nil)?.components)
    return (c.prefix(3).map { Int(($0 * 255).rounded()) }, c[3])
  }

  func testAClippedAccentGetsItsP3ColourBackAtEachFillsAlpha() throws {
    for (dark, want) in [(false, [247, 92, 0]), (true, [255, 153, 87])] {
      let t = try track(mandarin, dark: dark)
      let shade = t.shade.backgroundColor, knob = t.knob.backgroundColor
      XCTAssertNotEqual(try p3(t.fill.backgroundColor).rgb, want, "clipped before (dark \(dark))")
      SwitchTrackP3.follow(t.toggle, tint: mandarin)
      XCTAssertEqual(try p3(t.fill.backgroundColor).rgb, want, "the fill (dark \(dark))")
      XCTAssertEqual(try p3(t.fill.backgroundColor).alpha, 1, accuracy: 0.001)
      XCTAssertEqual(try p3(t.fill75.backgroundColor).rgb, want, "the 75 % fill (dark \(dark))")
      XCTAssertEqual(try p3(t.fill75.backgroundColor).alpha, 0.75, accuracy: 0.001)
      XCTAssertEqual(t.shade.backgroundColor, shade, "the shade is AppKit's")
      XCTAssertEqual(t.knob.backgroundColor, knob, "the knob is AppKit's")
    }
  }

  func testAppKitsLaterFillsAreRetintedToo() throws {
    let t = try track(mandarin)
    SwitchTrackP3.resolves = 0
    SwitchTrackP3.follow(t.toggle, tint: mandarin)
    let edge = try clipped(mandarin, NSAppearance(named: .aqua)!)
    // A flip: AppKit sets the fill every frame on its way from grey to the clipped tint. The frames between stay
    // AppKit's.
    let srgb = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    for step in 0..<30 {
      let k = CGFloat(step) / 30
      let frame = CGColor(colorSpace: srgb, components: [0.6 + 0.4 * k, 0.6 - 0.3 * k, 0.6 - 0.44 * k, 1])!
      t.fill.backgroundColor = frame
      XCTAssertEqual(t.fill.backgroundColor, frame, "frame \(step) is AppKit's")
    }
    // A state or key change: AppKit sets the clipped tint again, or adds a fresh fill.
    t.fill.backgroundColor = edge
    XCTAssertEqual(try p3(t.fill.backgroundColor).rgb, [247, 92, 0], "a fill set again")
    XCTAssertEqual(SwitchTrackP3.resolves, 1, "the tint is resolved once, not per fill change")
    let fresh = CALayer()
    fresh.backgroundColor = edge.copy(alpha: 0.5)
    t.host.addSublayer(fresh)
    XCTAssertEqual(try p3(fresh.backgroundColor).rgb, [247, 92, 0], "a fill added")
    XCTAssertEqual(try p3(fresh.backgroundColor).alpha, 0.5, accuracy: 0.001)
  }

  /// The tint is resolved once per appearance: a switch going dark gets the dark accent back, not the light one, whether
  /// its own appearance changes or, as in the app when the Mac goes dark, its window's.
  func testAnAppearanceChangeResolvesTheTintAgain() throws {
    let dark = try XCTUnwrap(NSAppearance(named: .darkAqua))
    for viaWindow in [false, true] {
      let t = try track(mandarin)
      let window = NSWindow(contentRect: t.toggle.frame, styleMask: .borderless, backing: .buffered, defer: true)
      window.isReleasedWhenClosed = false
      if viaWindow {
        window.appearance = NSAppearance(named: .aqua)
        window.contentView?.addSubview(t.toggle)
        t.toggle.appearance = nil
      }
      SwitchTrackP3.follow(t.toggle, tint: mandarin)
      if viaWindow { window.appearance = dark } else { t.toggle.appearance = dark }
      t.fill.backgroundColor = try clipped(mandarin, dark)
      XCTAssertEqual(try p3(t.fill.backgroundColor).rgb, [255, 153, 87], viaWindow ? "its window goes dark" : "the switch goes dark")
    }
  }

  /// A real switch is tinted as it's built, before its first layout makes its hosting view: it's followed all the same.
  func testASwitchTintedBeforeItsFirstLayoutIsFollowed() throws {
    let toggle = NSSwitch(frame: NSRect(x: 0, y: 0, width: 40, height: 22))
    toggle.appearance = NSAppearance(named: .aqua)
    SwitchTrackP3.follow(toggle, tint: mandarin)
    let host = try XCTUnwrap(toggle.subviews.first?.layer, "the hosting view's layer, made by the follow")
    let fill = CALayer()
    fill.backgroundColor = try clipped(mandarin, NSAppearance(named: .aqua)!)
    host.addSublayer(fill)
    XCTAssertEqual(try p3(fill.backgroundColor).rgb, [247, 92, 0])
  }

  func testTintsInsideSRGBAndNoTintLeaveAppKitsTrackAlone() throws {
    for tint in [NSColor(srgbRed: 0, green: 0.478, blue: 1, alpha: 1), .secondaryLabelColor] {
      let t = try track(tint)
      let before = t.host.sublayers?.map(\.backgroundColor)
      SwitchTrackP3.follow(t.toggle, tint: tint)
      XCTAssertEqual(t.host.sublayers?.map(\.backgroundColor), before, "\(tint) stays as AppKit set it")
    }
    // Followed, then the window goes inactive (no tint): AppKit's colours stay.
    let t = try track(mandarin)
    SwitchTrackP3.follow(t.toggle, tint: mandarin)
    SwitchTrackP3.follow(t.toggle, tint: nil)
    let edge = try clipped(mandarin, NSAppearance(named: .aqua)!)
    t.fill.backgroundColor = edge
    XCTAssertEqual(t.fill.backgroundColor, edge, "no longer followed")
  }
}
