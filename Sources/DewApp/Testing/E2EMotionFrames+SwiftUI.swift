#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import SwiftUI

// Today's side of E2EMotionClock (Testing/Core/E2EMotionFrames.swift): SwiftUI's hosting views, each rendered by hand
// at the held clock's steps. The twin's side (no SwiftUI) is Sources/DewTwin/Testing/E2EMotionFrames+Twin.swift.
//
// `_renderForTest(interval:)` is SwiftUI's own test hook (public in the SDK): it moves the view's animation clock on by
// `interval` and renders. Measured (macOS 26.6.2): a linear move
// stepped 0.1 s at a time landed exactly where a Core Animation layer under the held root did (0, 20, 40 … px), the same
// in two runs. The clock can't go back ("Test render timestamps must monotonically increase").
//
// The view's own renders move the same clock on by the real time since its `lastUpdateTime` (CACurrentMediaTime's
// seconds): a layout after 2 s idle jumped it +1953 ms, and an animation it took up then ran on its display link in real
// time. With `lastUpdateTime` an hour ahead they add none (four layouts and four window resizes: +0.0 ms), and set back to
// now they add real time from then on, as before. The field is a Swift stored property, which the ObjC runtime lists as
// an ivar; it's written only while it holds a plausible time.
extension NSHostingView: E2EMotionRendering {
  /// SwiftUI's `currentTimestamp` (its `Time`'s seconds), read by reflection: E2E drift checks only.
  var e2eMotionClock: Double? {
    var mirror: Mirror? = Mirror(reflecting: self)
    while let m = mirror {
      if let time = m.children.first(where: { $0.label == "currentTimestamp" })?.value {
        return Mirror(reflecting: time).children.first?.value as? Double
      }
      mirror = m.superclassMirror
    }
    return nil
  }

  func e2eHoldsOwnTime(_ held: Bool) {
    guard let field = E2EMotionFrames.lastUpdateTime(of: self) else { return }
    let now = CACurrentMediaTime()
    // A `Time` (one Double) near the real clock, or not set yet: anything else isn't the field this was measured on.
    guard field.pointee == 0 || abs(field.pointee - now) < Self.e2eHoldAhead * 2 else { return }
    field.pointee = held ? now + Self.e2eHoldAhead : now
  }

  /// How far ahead `lastUpdateTime` is kept while held: longer than any capture.
  // motion: not an animation's length: a test clock's margin
  private static var e2eHoldAhead: Double { 3600 }
}

extension E2EMotionFrames {
  /// Today's app (the twin's file says true): `expectMotion`'s fade check runs only in the twin.
  static let isTwin = false

  /// Every SwiftUI hosting view in `window` (frame view down), outermost first.
  static func hostingViews(in window: NSWindow) -> [any E2EMotionRendering] {
    var found: [any E2EMotionRendering] = []
    func walk(_ view: NSView) {
      if let host = view as? any E2EMotionRendering { found.append(host) }
      view.subviews.forEach(walk)
    }
    if let top = window.contentView?.superview ?? window.contentView { walk(top) }
    return found
  }
}

extension E2EMotionFrames {
  private static var lastUpdateOffsets: [ObjectIdentifier: Int] = [:]

  /// `view`'s `lastUpdateTime` (seconds), nil when its class has no such ivar.
  static func lastUpdateTime(of view: NSView) -> UnsafeMutablePointer<Double>? {
    guard let cls = object_getClass(view) else { return nil }
    let key = ObjectIdentifier(cls)
    let offset: Int
    if let known = lastUpdateOffsets[key] {
      offset = known
    } else {
      var c: AnyClass? = cls
      var found = -1
      while let k = c, found < 0 {
        if let ivar = class_getInstanceVariable(k, "lastUpdateTime") { found = ivar_getOffset(ivar) }
        c = class_getSuperclass(k)
      }
      lastUpdateOffsets[key] = found
      offset = found
    }
    guard offset > 0 else { return nil }
    return UnsafeMutableRawPointer(Unmanaged.passUnretained(view).toOpaque()).advanced(by: offset).assumingMemoryBound(to: Double.self)
  }
}
