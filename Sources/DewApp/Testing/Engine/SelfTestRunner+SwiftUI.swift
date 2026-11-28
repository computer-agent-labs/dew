#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import SwiftUI

// SwiftUI's side of SelfTestRunner (SelfTestRunner.swift): kept apart so the AppKit twin compiles
// the rest without SwiftUI.

/// SwiftUI host for the layer-backed self-test (how the Dew UI embeds `BrowserHandle.view`).
struct SelfTestHostedBrowser: NSViewRepresentable {
  let view: NSView
  func makeNSView(context: Context) -> NSView {
    let box = NSView()
    view.frame = box.bounds
    view.autoresizingMask = [.width, .height]
    box.addSubview(view)
    return box
  }
  func updateNSView(_ nsView: NSView, context: Context) {}
}

/// The self-tests' host of a page view: in today's app, the way Dew's UI embeds `BrowserHandle.view` (SwiftUI).
@MainActor func selfTestHostView(_ view: NSView) -> NSView {
  NSHostingView(rootView: SelfTestHostedBrowser(view: view))
}
