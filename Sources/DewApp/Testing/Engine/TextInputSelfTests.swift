#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

extension SelfTestRunner {
  /// Compare native caret and accessibility bounds with the DOM field after moving the embedded page.
  /// Run with --force-renderer-accessibility so the native field element is available deterministically.
  func suiteTextInput() async {
    let tab = await openTab(fixture("textinput.html"))
    let browser = tab.handle
    let host = browser.view
    let original = host.frame
    let ancestor = harness.contentHost!
    let ancestorFrame = ancestor.frame
    let windowFrame = harness.window.frame
    defer {
      host.frame = original
      ancestor.frame = ancestorFrame
      harness.window.setFrame(windowFrame, display: true)
    }

    func pageView(_ view: NSView) -> NSView? {
      if NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
      for subview in view.subviews { if let found = pageView(subview) { return found } }
      return nil
    }

    func checkAnchor(_ name: String) async {
      _ = await eval(browser, "document.getElementById('code').focus()")
      guard let view = pageView(host), let input = view as? NSTextInputClient else {
        check("native-text-client", false, "page view missing")
        return
      }
      harness.window.makeFirstResponder(view)
      await sleepSeconds(0.3)
      guard let result = await eval(browser, "(()=>{const r=document.getElementById('code').getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height}})()"),
            let field = try? JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Double],
            let x = field["x"], let y = field["y"], let height = field["height"] else {
        check("field-geometry", false, "could not read field bounds")
        return
      }
      let fieldBottom = harness.window.convertPoint(toScreen: windowPoint(browser, x: x, y: y + height))
      var actual = NSRange(location: NSNotFound, length: 0)
      let rect = input.firstRect(forCharacterRange: input.selectedRange(), actualRange: &actual)
      check("caret-screen-rect-\(name)", rect.height > 0 && abs(rect.minX - (fieldBottom.x + 8)) < 3 &&
            rect.minY >= fieldBottom.y && rect.maxY <= fieldBottom.y + height,
            "caret=\(rect) fieldBottom=\(fieldBottom) height=\(height) view=\(view.frame) selected=\(input.selectedRange()) actual=\(actual)")
      if let focused = view.perform(NSSelectorFromString("accessibilityFocusedUIElement"))?.takeUnretainedValue() as? NSAccessibilityProtocol {
        let frame = focused.accessibilityFrame()
        check("accessibility-field-rect-\(name)", abs(frame.minX - fieldBottom.x) < 3 && abs(frame.minY - fieldBottom.y) < 3,
              "accessibility=\(frame) fieldBottom=\(fieldBottom)")
      } else {
        check("accessibility-field-rect-\(name)", false, "focused accessibility element missing")
      }
    }
    for inset in [CGFloat(0), 300, 420] {
      // Keep the size constant: resizing the render widget would refresh Chromium's cache and hide the bug.
      host.frame = NSRect(x: inset, y: 40, width: original.width - 420, height: original.height - 40)
      await checkAnchor("inset-\(Int(inset))")
    }
    host.setFrameOrigin(NSPoint(x: 420, y: 80))
    await checkAnchor("vertical-move")
    ancestor.setFrameOrigin(NSPoint(x: ancestorFrame.minX + 50, y: ancestorFrame.minY + 30))
    await checkAnchor("ancestor-move")
    harness.window.setFrameOrigin(NSPoint(x: windowFrame.minX + 40, y: windowFrame.minY + 20))
    await checkAnchor("window-move")
    _ = capture("native-code-field")
  }
}
