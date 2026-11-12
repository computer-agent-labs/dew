import AppKit

/// The self-tests' host of a page view (SelfTestRunner+SwiftUI.swift's, in AppKit): a plain box the page view fills,
/// which is how the twin embeds `BrowserHandle.view`.
@MainActor func selfTestHostView(_ view: NSView) -> NSView {
  let box = NSView()
  view.frame = box.bounds
  view.autoresizingMask = [.width, .height]
  box.addSubview(view)
  return box
}
