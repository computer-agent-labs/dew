import AppKit
import DewCore

/// Lazy Search's answers on the Mac (docs/lazy-search-rules.md, "Typing"): a sum and a conversion, typed in the bar,
/// are the first row with Copy, and Return puts the answer on the clipboard (this app's own in background mode).
/// Captures in light and dark, and each kind of answer's row in both.
extension UISuites {
  func addLazySearchAnswerTests(_ s: E2ESuite) {
    s.test("lazy search: a sum and a conversion are answered first, and Return copies the answer",
           timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.colorScheme = previousScheme
        system.env.modals.dismiss()
      }

      // The subtitle is what it read: the sum as typed, a conversion's amount.
      let cases = [("15% of 240", "36", "36", "– 15% of 240"), ("5 km in miles", "3.11 mi", "3.11", "– 5 km")]
      for (i, (text, value, copied, subtitle)) in cases.enumerated() {
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
        system.env.presentLazySearch()
        try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        let real = ctx.canUseRealInput(w)
        if real {
          try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
          await E2EInput.type(text, in: w)
        } else {
          model.searchText = text
        }
        try await ctx.waitUntil("\(text): typed", timeout: 3) { model.searchText == text }
        try await ctx.waitUntil("\(text): the answer first", timeout: 3) { model.flatOptions.first?.action == .copyAnswer(copied) }
        ctx.expectEqual(model.flatOptions.first?.title, value, "\(text): the answer")
        ctx.expectEqual(model.flatOptions.first?.subtitle, subtitle, "\(text): what it answers")
        ctx.expectEqual(model.highlightedIndex, 0, "\(text): highlighted")
        ctx.expectEqual(model.verb(for: model.selectedOption), "Copy", "\(text): Copy")
        ctx.expect(model.flatOptions.dropFirst().contains { if case .search = $0.action { return true }; return false },
                   "\(text): Search is still listed, under it")
        if i == 0 {
          for scheme in [ColorSchemeSetting.light, .dark] {
            app.colorScheme = scheme
            await ctx.sleep(0.5)
            ctx.capture(w, "lazy-search-answer-\(scheme.rawValue)")
          }
          app.colorScheme = previousScheme
        }

        NSPasteboard.general.clearContents()
        if real {
          ctx.log("Return pressed (real key)")
          await E2EInput.press(.returnKey, in: w)
        } else {
          ctx.log("Return not pressable in background mode: choosing the highlighted row")
          model.choose(at: model.highlightedIndex)
        }
        try await ctx.waitUntil("\(text): the bar closed", timeout: 3) { system.currentLazySearchModel == nil }
        ctx.expectEqual(NSPasteboard.general.string(forType: .string), copied, "\(text): copied, without the unit")
      }
    }

    s.test("lazy search: each kind of answer shows on its row, light and dark", timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.colorScheme = previousScheme
        system.env.modals.dismiss()
      }
      let cases = [("18 * 23", "sum"), ("15% of 240", "percentage"), ("5 km in miles", "length"), ("2 kg in lb", "weight"),
                   ("time in tokyo", "time"), ("days until christmas", "days")]
      for (text, name) in cases {
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
        // Earlier toasts would sit in the screenshots.
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        system.env.presentLazySearch()
        try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
        let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        model.searchText = text
        try await ctx.waitUntil("\(text): the answer first", timeout: 3) {
          if case .copyAnswer = model.flatOptions.first?.action { return true }
          return false
        }
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(0.5)
          ctx.capture(w, "lazy-search-answer-\(name)-\(scheme.rawValue)")
        }
        app.colorScheme = previousScheme
      }
    }
  }
}
