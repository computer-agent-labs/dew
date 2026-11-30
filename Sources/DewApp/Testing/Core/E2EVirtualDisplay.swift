#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import ObjectiveC

/// A second display for multi-display tests, through CoreGraphics' private `CGVirtualDisplay` (what DeskPad and
/// BetterDisplay use): macOS shows it as a real screen next to the built-in one, with its own `NSScreen`, until the object
/// goes (`remove`). No permission needed. Nil when the class isn't there or macOS refuses the settings.
@MainActor
final class E2EVirtualDisplay {
  private var display: NSObject?
  let displayID: CGDirectDisplayID

  /// `hiDPI`: a Retina screen, `width` × `height` points at twice as many pixels (windows on it take backing scale 2).
  /// `serial`: macOS makes no second display with the same vendor, product and serial while one is up, in this process or
  /// another (`firstFree`); by default 1, or 2 for a Retina one.
  init?(width: Int = 1920, height: Int = 1080, name: String = "Dew E2E display", hiDPI: Bool = false, serial: UInt32? = nil) {
    guard let descriptorClass = NSClassFromString("CGVirtualDisplayDescriptor") as? NSObject.Type,
          let settingsClass = NSClassFromString("CGVirtualDisplaySettings") as? NSObject.Type,
          let displayClass: AnyClass = NSClassFromString("CGVirtualDisplay"),
          let modeClass: AnyClass = NSClassFromString("CGVirtualDisplayMode") else { return nil }
    let descriptor = descriptorClass.init()
    descriptor.setValue(DispatchQueue.main, forKey: "queue")
    descriptor.setValue(name, forKey: "name")
    let pixelsPerPoint = hiDPI ? 2 : 1
    descriptor.setValue(NSNumber(value: UInt32(width * pixelsPerPoint)), forKey: "maxPixelsWide")
    descriptor.setValue(NSNumber(value: UInt32(height * pixelsPerPoint)), forKey: "maxPixelsHigh")
    // About a 24" screen's.
    descriptor.setValue(NSValue(size: NSSize(width: 530, height: 300)), forKey: "sizeInMillimeters")
    descriptor.setValue(NSNumber(value: UInt32(0x5347)), forKey: "vendorID")
    descriptor.setValue(NSNumber(value: UInt32(0xE2E)), forKey: "productID")
    descriptor.setValue(NSNumber(value: serial ?? UInt32(hiDPI ? 2 : 1)), forKey: "serialNum")
    let terminated: @convention(block) (AnyObject?, AnyObject?) -> Void = { _, _ in }
    descriptor.setValue(unsafeBitCast(terminated, to: AnyObject.self), forKey: "terminationHandler")

    // -initWithDescriptor: and -initWithWidth:height:refreshRate: on a fresh -alloc (raw pointers: init consumes it and
    // returns its own +1).
    typealias InitDisplay = @convention(c) (UnsafeMutableRawPointer, Selector, AnyObject) -> UnsafeMutableRawPointer?
    typealias InitMode = @convention(c) (UnsafeMutableRawPointer, Selector, UInt, UInt, Double) -> UnsafeMutableRawPointer?
    typealias Apply = @convention(c) (AnyObject, Selector, AnyObject) -> Bool
    func alloc(_ cls: AnyClass) -> UnsafeMutableRawPointer? {
      (cls as AnyObject).perform(NSSelectorFromString("alloc"))?.toOpaque()
    }
    let initDisplay = NSSelectorFromString("initWithDescriptor:")
    let initMode = NSSelectorFromString("initWithWidth:height:refreshRate:")
    let apply = NSSelectorFromString("applySettings:")
    guard let displayIMP = class_getMethodImplementation(displayClass, initDisplay),
          let modeIMP = class_getMethodImplementation(modeClass, initMode),
          let applyIMP = class_getMethodImplementation(displayClass, apply),
          let rawMode = alloc(modeClass),
          let modePointer = unsafeBitCast(modeIMP, to: InitMode.self)(rawMode, initMode, UInt(width), UInt(height), 60),
          let rawDisplay = alloc(displayClass),
          let displayPointer = unsafeBitCast(displayIMP, to: InitDisplay.self)(rawDisplay, initDisplay, descriptor) else { return nil }
    let mode = Unmanaged<AnyObject>.fromOpaque(modePointer).takeRetainedValue()
    guard let display = Unmanaged<AnyObject>.fromOpaque(displayPointer).takeRetainedValue() as? NSObject,
          let id = (display.value(forKey: "displayID") as? NSNumber)?.uint32Value, id != 0 else { return nil }
    let settings = settingsClass.init()
    settings.setValue([mode], forKey: "modes")
    settings.setValue(NSNumber(value: UInt32(hiDPI ? 1 : 0)), forKey: "hiDPI")
    guard unsafeBitCast(applyIMP, to: Apply.self)(display, apply, settings) else { return nil }
    self.display = display
    displayID = id
  }

  /// The first of `serials` macOS makes a display for: runs side by side on one Mac each get their own, and macOS
  /// remembers no more displays than the list holds.
  static func firstFree(_ serials: ClosedRange<UInt32>, width: Int, height: Int, name: String, hiDPI: Bool) -> E2EVirtualDisplay? {
    for serial in serials {
      if let display = E2EVirtualDisplay(width: width, height: height, name: name, hiDPI: hiDPI, serial: serial) { return display }
    }
    return nil
  }

  /// Its screen, once AppKit lists it.
  var screen: NSScreen? {
    NSScreen.screens.first { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID }
  }

  /// Unplugged: macOS moves its windows to the other screens.
  func remove() { display = nil }
}
