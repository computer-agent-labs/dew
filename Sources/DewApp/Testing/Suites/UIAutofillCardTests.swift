#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The bug this guards: Settings opened right after launch flashed an empty, pale rounded box under its search
/// field: macOS's one-time-code AutoFill card (`SPRoundedWindow`, SafariPlatformSupport), made for a field with no
/// content type as it took the keyboard and ordered in and out a frame or two later, the first time in a launch (Lazy
/// Search's first-open flicker was the same card). Dew's own fields take the keyboard typed
/// (`NativeFieldAutoFill`), and AutoFill makes no card for them. The card came only for the first focus in a launch, so
/// each test is run alone, in its own launch (`ui-autofill-card/<test>`), and never in `all`, where an earlier suite's
/// focus would have used that first time up and a pass would prove nothing (`NativeFieldAutoFillTests` covers the rule
/// in every unit run).
final class UIAutofillCardTests: E2ESuiteProvider {
  override func suites() -> [E2ESuite] {
    [E2ESuite("ui-autofill-card") { s in
      s.explicitOnly = true
      s.test("settings opened first: no AutoFill card under its search field", timeout: 60,
             requires: [.shellDriver, .foreground]) { ctx in
        let (_, w) = try await ctx.shell()
        try await ctx.env.ensureForeground(w)
        let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
        let env = try ctx.unwrap(app.commandSystem?.env, "command environment")
        ctx.onCleanup { while env.modals.modal != nil { env.modals.dismiss() } }
        let watch = AutofillCardWatch()
        ctx.onCleanup { watch.stop() }
        // ⌘, as in the report: Settings plain, its search field takes the keyboard.
        await E2EInput.press(",", modifiers: .command, in: w)
        try await ctx.waitUntil("⌘, opened Settings", timeout: 5) { E2EViewFrames.frame("preferences.search", in: w) != nil }
        try await ctx.waitUntil("its search field has the keyboard", timeout: 3) {
          guard let editor = w.firstResponder as? NSTextView, editor.isFieldEditor,
                let field = editor.delegate as? NSTextField else { return false }
          return field.accessibilityIdentifier() == "preferences.search.field"
        }
        // The card came about 0.4 s after the field took the keyboard and left 2 frames later.
        await ctx.sleep(1.5)
        watch.stop()
        ctx.log(watch.summary)
        ctx.expect(watch.shown == 0, "no AutoFill card was shown", watch.summary)
        ctx.expect(watch.made == 0, "AutoFill made no card for the field", watch.summary)
        let field = (w.firstResponder as? NSTextView)?.delegate as? NSTextField
        ctx.expect(field?.contentType != nil, "the field took the keyboard with a content type", "\(String(describing: field?.contentType))")
      }

      s.test("a text view focused first: no AutoFill card", timeout: 60, requires: [.shellDriver, .foreground]) { ctx in
        let (_, w) = try await ctx.shell()
        try await ctx.env.ensureForeground(w)
        let window = NSWindow(contentRect: NSRect(x: w.frame.minX + 80, y: w.frame.minY + 80, width: 420, height: 200),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = window.contentView?.bounds ?? .zero
        scroll.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(scroll)
        let text = try ctx.unwrap(scroll.documentView as? NSTextView, "text view")
        ctx.onCleanup { window.close() }
        let watch = AutofillCardWatch()
        ctx.onCleanup { watch.stop() }
        window.makeKeyAndOrderFront(nil)
        try ctx.require(window.makeFirstResponder(text), "the text view took the keyboard")
        try await ctx.waitUntil("its window is key", timeout: 3) { window.isKeyWindow && window.firstResponder === text }
        await ctx.sleep(1.5)
        watch.stop()
        ctx.log(watch.summary)
        ctx.expect(watch.shown == 0, "no AutoFill card was shown", watch.summary)
        ctx.expect(watch.made == 0, "AutoFill made no card for the text view", watch.summary)
      }
    }]
  }
}

/// Watches the app's windows after every run-loop turn for macOS's AutoFill card (`SPRoundedWindow`): how many were made
/// and on how many turns one was on screen.
@MainActor
private final class AutofillCardWatch {
  private var observer: CFRunLoopObserver?
  private var seen = Set<ObjectIdentifier>()
  private(set) var shown = 0
  private var notes: [String] = []
  var made: Int { seen.count }

  init() {
    let start = CACurrentMediaTime()
    // A card made before (a page's code field earlier in the run) isn't counted as made here.
    let earlier = Set(NSApp.windows.filter { NSStringFromClass(type(of: $0)) == "SPRoundedWindow" }.map(ObjectIdentifier.init))
    observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] _, _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        for window in NSApp.windows where NSStringFromClass(type(of: window)) == "SPRoundedWindow" {
          if !earlier.contains(ObjectIdentifier(window)), self.seen.insert(ObjectIdentifier(window)).inserted {
            self.notes.append(String(format: "made at +%.3f s, %.0f × %.0f", CACurrentMediaTime() - start,
                                     window.frame.width, window.frame.height))
          }
          if window.isVisible, window.alphaValue > 0 {
            self.shown += 1
            if self.shown <= 3 { self.notes.append(String(format: "on screen at +%.3f s", CACurrentMediaTime() - start)) }
          }
        }
      }
    }
    if let observer { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
  }

  func stop() {
    if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
    observer = nil
  }

  var summary: String { "AutoFill cards made \(made), turns on screen \(shown)" + (notes.isEmpty ? "" : ": " + notes.joined(separator: "; ")) }
}
