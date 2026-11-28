#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

private final class Captured { var rect: NSRect?; var view: NSView? }

/// The bug this guards: macOS's "Fill code … From Messages" bubble sat a sidebar's width left of the code field (a few
/// points off with the sidebar closed). AppKit and SafariPlatformSupport place it from the focused view's frame (the
/// engine's `InstallOneTimeCodeAnchorFix`). This runs that real code for the page view, with SafariPlatformSupport's
/// display call captured (no bubble shows, no code is needed), and checks where it would put the bubble: just under the
/// caret, wherever the page card sits.
extension UISuites {
  func addAutofillAnchorTests(_ s: E2ESuite) {
    s.test("one-time code bubble: macOS places it under the caret with the sidebar open or closed",
           requires: [.shellDriver, .fixtures, .realEngine]) { ctx in
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let showSel = NSSelectorFromString("_showOneTimeCodeAutoFillIfNecessaryForTextInputContext:view:selectedTextRect:")
      let displaySel = NSSelectorFromString("displayOTPAutoFillRelativeToRect:ofView:oneTimeCodeMode:completionHandler:")
      let topLeftSel = NSSelectorFromString("_topLeftPointOfCompletionWindowInWindow:positioningRect:contentSize:textAlignment:")
      let alignmentSel = NSSelectorFromString("_textAlignmentOfPositioningView:")
      _ = Bundle(path: "/System/Library/PrivateFrameworks/SafariPlatformSupport.framework")?.load()
      /// Whether the method returns and takes (after self and _cmd) these types, so a private method Apple reshapes skips
      /// the test instead of being called through the wrong signature below.
      func takes(_ method: Method?, _ expected: [String]) -> Bool {
        guard let method else { return false }
        let ret = method_copyReturnType(method)
        defer { free(ret) }
        var types = [String(cString: ret)]
        for i in 2..<method_getNumberOfArguments(method) {
          guard let arg = method_copyArgumentType(method, i) else { return false }
          types.append(String(cString: arg))
          free(arg)
        }
        return types.count == expected.count && zip(types, expected).allSatisfy { $0.hasPrefix($1) }
      }
      guard let controllerClass = NSClassFromString("NSAutoFillHeuristicController"),
            let controller = (controllerClass as AnyObject).perform(NSSelectorFromString("sharedInstance"))?.takeUnretainedValue(),
            takes(class_getInstanceMethod(controllerClass, showSel), ["v", "@", "@", "{CGRect="]),
            let showIMP = class_getMethodImplementation(controllerClass, showSel),
            let platformClass = NSClassFromString("SPSafariPlatformSupport"),
            let platform = (platformClass as AnyObject).perform(NSSelectorFromString("sharedPlatformSupport"))?.takeUnretainedValue(),
            let display = class_getInstanceMethod(platformClass, displaySel),
            takes(display, ["v", "{CGRect=", "@", "Q", "@?"]),
            takes(class_getInstanceMethod(platformClass, topLeftSel), ["{CGPoint=", "@", "{CGRect=", "{CGSize=", "q"]),
            takes(class_getInstanceMethod(platformClass, alignmentSel), ["q", "@"]) else {
        try ctx.skip("this macOS has no AppKit / SafariPlatformSupport one-time code placement of the shape this checks")
      }
      typealias Show = @convention(c) (AnyObject, Selector, AnyObject?, NSView, NSRect) -> Void
      typealias TopLeft = @convention(c) (AnyObject, Selector, NSWindow, NSRect, NSSize, Int) -> NSPoint
      typealias Alignment = @convention(c) (AnyObject, Selector, NSView) -> Int
      let show = unsafeBitCast(showIMP, to: Show.self)
      let topLeft = unsafeBitCast(class_getMethodImplementation(platformClass, topLeftSel)!, to: TopLeft.self)
      let alignment = unsafeBitCast(class_getMethodImplementation(platformClass, alignmentSel)!, to: Alignment.self)

      let captured = Captured()
      let capture: @convention(block) (AnyObject, NSRect, NSView, UInt, AnyObject?) -> Void = { _, rect, view, _, _ in
        captured.rect = rect
        captured.view = view
      }
      let captureIMP = imp_implementationWithBlock(capture)
      let originalDisplay = method_setImplementation(display, captureIMP)
      ctx.onCleanup {
        method_setImplementation(display, originalDisplay)
        imp_removeBlock(captureIMP)
        captured.view = nil
      }

      let ids = try await ctx.workspace(d, "Code bubble", tree: [("code", [])], urls: [try ctx.fixture("/engine/textinput.html")])
      let codeID = try ctx.unwrap(ids["code"], "code tab")
      await d.e2eSelectTab(id: codeID)
      let browser = try await ctx.readyBrowser(d, w, codeID, fixtureReady: false)
      let layout = app.layout
      let wasShown = layout.showLeftPanel, wasFloating = layout.leftPanelFloatingEnabled
      ctx.onCleanup {
        layout.leftPanelFloatingEnabled = wasFloating
        layout.showLeftPanel = wasShown
      }

      @MainActor func pageView(_ view: NSView) -> NSView? {
        if NSStringFromClass(type(of: view)).contains("RenderWidgetHostViewCocoa") { return view }
        return view.subviews.lazy.compactMap(pageView).first
      }
      @MainActor func setSidebar(_ open: Bool) async {
        withAppAnimation(.fastSnap) {
          layout.leftPanelFloatingEnabled = false
          layout.showLeftPanel = open
        }
        await ctx.sleep(0.8)
      }
      /// Focuses the code field, has AppKit place the bubble for the page view and asks SafariPlatformSupport where its
      /// top-left corner goes (it puts it 7 pt left of and 5 pt under the caret's rect in window coordinates).
      @MainActor func check(_ label: String) async throws {
        let view = try ctx.unwrap(pageView(browser.view), "\(label): page view")
        let input = try ctx.unwrap(view as? NSTextInputClient, "\(label): page text input")
        w.makeFirstResponder(view)
        _ = try await ctx.js(browser, "document.getElementById('code').focus(), true")
        await ctx.sleep(0.3)
        var actual = NSRange(location: NSNotFound, length: 0)
        let caret = input.firstRect(forCharacterRange: input.selectedRange(), actualRange: &actual)
        guard caret.height > 0 else {
          ctx.expect(false, "\(label): caret rect", "\(caret)")
          return
        }
        captured.rect = nil
        captured.view = nil
        show(controller, showSel, view.inputContext, view, caret)
        guard let rect = captured.rect, let anchor = captured.view, let window = anchor.window else {
          ctx.expect(false, "\(label): AppKit asked for the bubble")
          return
        }
        let corner = topLeft(platform, topLeftSel, window, rect, NSSize(width: 200, height: 60), alignment(platform, alignmentSel, anchor))
        let pageX = view.convert(view.bounds, to: nil).minX
        let detail = String(format: "bubble corner x=%.1f y=%.1f, caret x=%.1f bottom=%.1f (page at x=%.0f in the window)",
                            corner.x, corner.y, caret.minX, caret.minY, pageX)
        ctx.log("\(label): \(detail)")
        ctx.expect(abs(corner.x - (caret.minX - 7)) < 1.5 && abs(corner.y - (caret.minY - 5)) < 1.5,
                   "\(label): the bubble is just under the caret", detail)
      }

      await setSidebar(true)
      try await check("sidebar open")
      await setSidebar(false)
      try await check("sidebar closed")
      await setSidebar(true)
      try await check("sidebar reopened")
    }
  }
}
