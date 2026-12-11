#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// An extension asking for the microphone from its own pages, as meeting recorders do: Dew's card asks, names the
/// extension, and an Allow is the extension's (its offscreen recorder then records too).
extension UISuites {
  func addExtensionMediaTests(_ s: E2ESuite) {
    let shell: Set<E2ERequirement> = [.shellDriver, .realEngine]

    s.test("extensions: an extension's page in a tab asking for the microphone gets Dew's card naming the extension",
           requires: shell) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let ext = try await ctx.micExtension()
      let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
      Self.forgetMicrophone(ctx, origin)
      let ids = try await ctx.workspace(d, "Extension microphone", tree: [("ext", [])], urls: [origin.appendingPathComponent("page.html")])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["ext"]), "tab id")
      await d.e2eSelectTab(id: ids["ext"])
      let page = try await ctx.readyBrowser(d, w, ids["ext"], fixtureReady: false)
      try await ctx.waitForJS(page, "window.__result && window.__result.ready === true", timeout: 10)
      _ = try await ctx.js(page, "(window.__ask(), true)", userGesture: true)
      let watched = try await Self.card(ctx, w, on: tabID)
      try await Self.expectNamesExtension(ctx, w, ext.name)
      await Self.captureCard(ctx, app, w, "extension-mic-tab-card")
      // An extension's answers: Always allow (Allow once in its ⌄) and Don't allow, where a site's card has Allow once
      // first. Don't allow: the page hears a refusal.
      let answers = try ctx.unwrap(PageCards.answers(for: watched.modal, done: {}), "the card's answers")
      ctx.expectEqual(answers.map(\.title), ["Always allow", "Don't allow"], "Always allow beside Don't allow")
      ctx.expectEqual(answers.first?.more.map(\.title).filter { !$0.isEmpty }, ["Always allow", "Allow once"], "Allow once in its menu")
      try ctx.unwrap(answers.last, "Don't allow").action()
      let refused = try await ctx.waitForJS(page, "window.__result.ask", timeout: 10)
      ctx.expectEqual(refused["error"].string, "NotAllowedError", "Don't allow refuses the page")
    }

    s.test("extensions: an extension's popup asking for the microphone gets Dew's card on the page while the popup stays open",
           requires: shell) { ctx in
      try ctx.requireSystemMedia(["microphone"])
      let (d, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let extensions = try ctx.unwrap(app.extensions, "extensions system")
      let ext = try await ctx.micExtension()
      let origin = try ctx.unwrap(URL(string: "chrome-extension://\(ext.id)/"), "the extension's origin")
      Self.forgetMicrophone(ctx, origin)
      // A page of its own for the popup to act on.
      let ids = try await ctx.workspace(d, "Extension microphone popup", tree: [("page", [])])
      let tabID = try ctx.unwrap(UUID(uuidString: ids["page"]), "tab id")
      await d.e2eSelectTab(id: ids["page"])
      _ = try await ctx.readyBrowser(d, w, ids["page"])
      ctx.onCleanup { if extensions.popup != nil { extensions.closePopup() } }

      @MainActor func openPopup() async throws -> any BrowserHandle {
        extensions.togglePopup(ext.id)
        try await ctx.waitUntil("its popup is open", timeout: 10) { extensions.popup?.extensionID == ext.id && extensions.popup?.handle != nil }
        let popup = try ctx.unwrap(extensions.popup?.handle, "popup")
        try await ctx.waitForJS(popup, "window.__result && window.__result.ready === true", timeout: 10)
        return popup
      }

      try await ctx.step("the popup's question is Dew's card on the page, and goes when the popup closes") {
        let popup = try await openPopup()
        _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
        do { _ = try await Self.card(ctx, w, on: tabID) } catch {
          ctx.log("the popup heard \((try? await ctx.js(popup, "window.__result.ask || null"))?.brief() ?? "?")")
          throw error
        }
        try await Self.expectNamesExtension(ctx, w, ext.name)
        // A click on the card (its words, not a button) leaves the popup open: the card is about it.
        let card = try ctx.unwrap(Self.cardFrame(w), "the card's frame")
        await E2EInput.click(at: NSPoint(x: card.midX, y: card.maxY - 20), in: w)
        await ctx.sleep(0.4)
        ctx.expect(extensions.popup?.handle === popup, "the popup stays open with the card")
        await Self.captureCard(ctx, app, w, "extension-mic-popup-card")
        extensions.closePopup()
        try await ctx.waitUntil("the card goes with the popup", timeout: 5) {
          if case .mediaCapture? = PageCards.presenter(for: tabID).current { return false }
          return true
        }
      }

      try await ctx.step("Always allow: the popup gets the microphone, and so does the extension's offscreen recorder") {
        let popup = try await openPopup()
        _ = try await ctx.js(popup, "(window.__ask(), true)", userGesture: true)
        let watched = try await Self.card(ctx, w, on: tabID)
        let allow = try ctx.unwrap(PageCards.answers(for: watched.modal, done: {})?.first, "the main answer")
        ctx.expectEqual(allow.title, "Always allow", "kept for the extension, with Allow once in its menu")
        allow.action()
        let allowed = try await ctx.waitForJS(popup, "window.__result.ask", timeout: 20)
        ctx.expect(allowed["ok"].bool == true, "the popup gets the microphone", allowed.brief())
        _ = try await ctx.js(popup, "(window.__offscreen(), true)")
        let offscreen = try await ctx.waitForJS(popup, "window.__result.offscreen", timeout: 20)
        ctx.expect(offscreen["ok"].bool == true, "the offscreen document gets the microphone", offscreen.brief())
      }
    }
  }

  /// The extension's origin asks again: its kept microphone answer cleared now and after the test.
  @MainActor private static func forgetMicrophone(_ ctx: E2EContext, _ origin: URL) {
    ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared)
    ctx.onCleanup { ctx.engine.setContentSetting(.microphone, origin: origin, value: .default, profile: .shared) }
  }

  /// The microphone card on the page's list, once it shows.
  @MainActor private static func card(_ ctx: E2EContext, _ w: NSWindow, on tabID: UUID) async throws -> (modal: ModalPresenter.Modal, request: any MediaCaptureRequest) {
    var found: (ModalPresenter.Modal, any MediaCaptureRequest)?
    do {
      try await ctx.waitUntil("Dew's microphone card on the page", timeout: 10) {
        if let modal = PageCards.presenter(for: tabID).current, case .mediaCapture(let request, _, _) = modal {
          found = (modal, request)
          return Self.cardFrame(w) != nil
        }
        return false
      }
    } catch {
      // Where the question went instead, if anywhere.
      if let app = (NSApp.delegate as? AppDelegate)?.appState {
        for list in ModalCards.allPresenters(app) where !(list.stack + list.corner).isEmpty {
          ctx.log("a list holds \((list.stack + list.corner).map { String(describing: $0).prefix(80) }) (the page's: \(list === PageCards.presenter(for: tabID)))")
        }
      }
      ctx.log("card frame: \(Self.cardFrame(w).map { "\($0)" } ?? "none")")
      throw error
    }
    let (modal, request) = try ctx.unwrap(found, "the card")
    ctx.expectEqual(request.kinds, [.microphone], "it asks for the microphone")
    await ctx.sleep(NSEvent.doubleClickInterval + 0.2)   // its answers wait out a double-click once it's up
    return (modal, request)
  }

  @MainActor private static func expectNamesExtension(_ ctx: E2EContext, _ w: NSWindow, _ name: String) async throws {
    await ctx.sleep(0.4)
    let texts = SelfTestRunner.axTexts(w)
    ctx.expect(texts.contains(name), "the card names the extension", "\(texts.prefix(40))")
    ctx.expect(texts.contains("This extension would like to:"), "and says it's an extension", "\(texts.prefix(40))")
  }

  /// The microphone card's frame in the window, where its page's card layer draws it.
  @MainActor private static func cardFrame(_ w: NSWindow) -> NSRect? {
    @MainActor func find(_ view: NSView) -> NSView? {
      if view.accessibilityIdentifier() == "modal.mediaCapture", !view.isHiddenOrHasHiddenAncestor { return view }
      for sub in view.subviews { if let found = find(sub) { return found } }
      return nil
    }
    guard let root = w.contentView?.superview, let card = find(root) else { return nil }
    let frame = card.convert(card.bounds, to: nil)
    return frame.width > 0 && frame.height > 0 ? frame : nil
  }

  /// The window with the card, light and dark; the card's frame logged for cropping.
  @MainActor private static func captureCard(_ ctx: E2EContext, _ app: AppState, _ w: NSWindow, _ name: String) async {
    let saved = app.preferences.colorScheme
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.preferences.colorScheme = scheme
      app.updatePalette()
      await ctx.sleep(0.8)
      _ = ctx.capture(w, "\(name)-\(scheme.rawValue)")
    }
    app.preferences.colorScheme = saved
    app.updatePalette()
    ctx.log("card frame \(Self.cardFrame(w).map { "\($0)" } ?? "none"), window \(w.frame.size), scale \(w.backingScaleFactor)")
  }
}
