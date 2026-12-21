import AppKit

/// A window's own drawing shown a second time somewhere else, live: a layer host (`CALayerHost`) on the CAContext that
/// holds the window's layers, the way Chromium shows a page in its view and Dew's Chromium page mirror shows it again
/// (`PageMirror`). Nothing is read back, copied or drawn again: the render server draws the window's layer tree
/// a second time where the layer is, as it changes, and at full opacity whatever the window's own alpha (the window server
/// applies that, not the layer tree). `CALayerHost` and `CAContext` are QuartzCore's private classes: nil when either
/// isn't there, either lacks the `contextId` it's reached by, or the window's context isn't found. (A layer keeps a key it
/// doesn't know rather than raising, so without the check the mirror would come out blank.)
@MainActor enum WindowMirror {
  /// Tests: the window's context is never found, as on a system where the lookup fails.
  static var contextNotFoundForTests = false

  /// A layer showing `window`'s contents live, its bounds the window's size (top left at the origin, as the window
  /// draws).
  static func layer(showing window: NSWindow) -> CALayer? {
    guard let hostClass = NSClassFromString("CALayerHost") as? CALayer.Type,
          hostClass.instancesRespond(to: NSSelectorFromString("setContextId:")), let id = contextID(of: window) else { return nil }
    let host = hostClass.init()
    host.setValue(NSNumber(value: id), forKey: "contextId")
    host.anchorPoint = .zero
    host.bounds = CGRect(origin: .zero, size: window.frame.size)
    return host
  }

  /// The id of the CAContext whose layer tree holds `window`'s content view.
  static func contextID(of window: NSWindow) -> UInt32? {
    guard !contextNotFoundForTests, let layer = window.contentView?.layer,
          let contextClass = NSClassFromString("CAContext") as? NSObject.Type,
          contextClass.responds(to: NSSelectorFromString("allContexts")),
          let all = contextClass.perform(NSSelectorFromString("allContexts"))?.takeUnretainedValue() as? [NSObject] else { return nil }
    var root = layer
    while let up = root.superlayer { root = up }
    for context in all where context.responds(to: NSSelectorFromString("layer")) && context.responds(to: NSSelectorFromString("contextId"))
      && context.value(forKey: "layer") as? CALayer === root {
      if let id = (context.value(forKey: "contextId") as? NSNumber)?.uint32Value, id != 0 { return id }
    }
    return nil
  }
}
