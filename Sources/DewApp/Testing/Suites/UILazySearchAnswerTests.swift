#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// Lazy Search's answers on the Mac (docs/lazy-search-rules.md, "Typing"): a sum and a conversion, typed in the bar,
/// are answered over the bar, out of its list: Return still searches, and ⌘C or a click on the answer
/// puts it on the clipboard (this app's own in background mode). Captures in light and dark, and each kind of answer in
/// both.
extension UISuites {
  func addLazySearchAnswerTests(_ s: E2ESuite) {
    s.test("lazy search: a sum and a conversion are answered over the bar, and ⌘C or a click copies the answer",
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
      let cases = [("15% of 240", "36", "36", "15% of 240"), ("5 km in miles", "3.11 mi", "3.11", "5 km")]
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
        try await ctx.waitUntil("\(text): the answer", timeout: 3) { model.answerRow?.action == .copyAnswer(copied) }
        ctx.expectEqual(model.answerRow?.title, value, "\(text): the answer")
        ctx.expectEqual(model.answerRow?.subtitle, subtitle, "\(text): what it answers")
        ctx.expect(model.flatOptions.first.map { if case .search = $0.action { return true }; return false } == true,
                   "\(text): Search first: Return searches")
        ctx.expectEqual(model.highlightedIndex, 0, "\(text): Search highlighted")
        ctx.expect(!model.flatOptions.contains { $0.style == .answer }, "\(text): no row of the list: ↓ never lands on it")
        // Over the bar, 8 pt above it, the bar's width (window coordinates: y up).
        try await ctx.waitUntil("\(text): the answer over the bar", timeout: 3) { E2EViewFrames.frame("lazySearch.answerAboveBar", in: w) != nil }
        let card = try ctx.unwrap(E2EViewFrames.frame("lazySearch.card", in: w), "\(text): the bar")
        let answer = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answerAboveBar", in: w), "\(text): the answer")
        ctx.expect(abs(answer.minY - card.maxY - 8) <= 1.5, "\(text): 8 pt over the bar: \(answer) over \(card)")
        ctx.expect(abs(answer.width - card.width) <= 1.5 && abs(answer.minX - card.minX) <= 1.5, "\(text): the bar's width")
        if i == 0 {
          for scheme in [ColorSchemeSetting.light, .dark] {
            app.colorScheme = scheme
            await ctx.sleep(0.5)
            ctx.capture(w, "lazy-search-answer-\(scheme.rawValue)")
          }
          app.colorScheme = previousScheme
        }

        NSPasteboard.general.clearContents()
        if i == 0 {
          // ⌘C: nothing is selected in the field (only the caret), so the answer is copied.
          if real {
            ctx.log("⌘C pressed (real key)")
            await E2EInput.press("c", modifiers: .command, in: w)
          } else {
            ctx.log("⌘C not pressable in background mode: the answer copied as ⌘C does")
            ctx.expect(model.copyAnswerAboveBar(), "\(text): copied")
          }
        } else {
          // What a click on the answer runs (the click itself: `a click on the answer copies it`, with Dew in front).
          ctx.expect(model.copyAnswerAboveBar(), "\(text): copied")
        }
        try await ctx.waitUntil("\(text): the bar closed", timeout: 3) { system.currentLazySearchModel == nil }
        ctx.expectEqual(NSPasteboard.general.string(forType: .string), copied, "\(text): copied, without the unit")
      }
    }

    // In front: the answer's tap is a gesture, not a button, and takes no click in a window that isn't key, which a
    // background run's Dew never has.
    s.test("lazy search: a click on the answer copies it and closes the bar",
           timeout: 60, requires: [.shellDriver, .commandDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      ctx.onCleanup { system.env.modals.dismiss() }
      system.env.modals.dismiss()
      try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
      system.env.presentLazySearch()
      try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
      await E2EInput.type("5 km in miles", in: w)
      try await ctx.waitUntil("the answer", timeout: 3) { model.answerRow?.action == .copyAnswer("3.11") }
      try await ctx.waitUntil("the answer over the bar", timeout: 3) { E2EViewFrames.frame("lazySearch.answerAboveBar", in: w) != nil }
      let answer = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answerAboveBar", in: w), "the answer")
      NSPasteboard.general.clearContents()
      // On its "Copy ⌘C", clear of the ⓘ (window coordinates: y up).
      await E2EInput.click(at: NSPoint(x: answer.maxX - 40, y: answer.minY + 30), in: w)
      try await ctx.waitUntil("the bar closed", timeout: 3) { system.currentLazySearchModel == nil }
      ctx.expectEqual(NSPasteboard.general.string(forType: .string), "3.11", "copied, without the unit")
    }

    s.test("lazy search: a conversion's ⓘ opens its rates' credit above the answer; the bar stays and nothing is chosen",
           timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let backend = try E2EDew.backend(ctx)
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.colorScheme = previousScheme
        system.env.modals.dismiss()
      }
      _ = await backend.currencyRates.refreshIfDue(force: true)
      try await E2EAnswerCredit.check(ctx, w, app: app, system: system, text: "20 usd in eur", name: "usd-eur",
                                      credit: "Converted with rates from the European Central Bank, ", link: nil)
      // HMRC's month: its credit links OGL v3.0, as the licence asks.
      try await E2EAnswerCredit.check(ctx, w, app: app, system: system, text: "1000 twd in usd", name: "twd-usd",
                                      credit: "Converted with rates from HMRC's monthly exchange rates",
                                      link: "https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/")
      app.colorScheme = previousScheme
    }

    // In front: the credit's link takes a click only in the key window, and a background run's Dew never has one (its
    // clicks reach the credit, the link never opens).
    s.test("lazy search: the credit's licence link opens as a Dew page; the bar closes and the row isn't chosen",
           timeout: 60, requires: [.shellDriver, .commandDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let backend = try E2EDew.backend(ctx)
      ctx.onCleanup { system.env.modals.dismiss() }
      _ = await backend.currencyRates.refreshIfDue(force: true)
      try await E2EAnswerCredit.checkLink(ctx, w, app: app, system: system, text: "1000 twd in usd",
                                          link: "https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/")
    }

    // In front, with real keys only: after the ⓘ's click the field still has them.
    s.test("lazy search: after the ⓘ's click the field keeps the keys: typing closes the credit, ⌘C copies the answer",
           timeout: 60, requires: [.shellDriver, .commandDriver, .foreground]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let backend = try E2EDew.backend(ctx)
      ctx.onCleanup { system.env.modals.dismiss() }
      _ = await backend.currencyRates.refreshIfDue(force: true)
      try await E2EAnswerCredit.checkKeys(ctx, w, app: app, system: system, text: "20 usd in eur")
    }

    s.test("lazy search: a currency conversion is answered from the day's rates, kept on the Mac", timeout: 60,
           requires: [.shellDriver, .commandDriver]) { ctx in
      let (_, w) = try await ctx.shell()
      let app = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.appState, "app state")
      let system = try ctx.unwrap(app.commandSystem, "command system")
      let backend = try E2EDew.backend(ctx)
      let previousScheme = app.preferences.colorScheme
      ctx.onCleanup {
        app.colorScheme = previousScheme
        system.env.modals.dismiss()
      }
      // The mock's table (the ECB's 12 November 2026 rates, EUR/USD 1.0832, dated today): the table the app keeps.
      let fetched = await backend.currencyRates.refreshIfDue(force: true)
      ctx.expect(fetched, "the day's table fetched")
      ctx.expectEqual(backend.currencyRates.rates?.sourceName, "European Central Bank", "the source named")
      let asked = try await E2EDew.requests(ctx, path: "/v1/rates")
      ctx.expect(!asked.isEmpty && asked.allSatisfy { $0["method"].string == "GET" && $0["bodyLength"].int == 0 },
                 "only the fixed table: a GET with nothing in it")
      system.env.modals.dismiss()
      try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      system.env.presentLazySearch()
      try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
      let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      model.searchText = "20 usd in eur"
      try await ctx.waitUntil("the conversion", timeout: 3) { model.answerRow != nil }
      let row = model.answerRow
      ctx.expect(row?.title.contains("18") == true && row?.title.contains("46") == true, "20 / 1.0832 = 18.46, \(row?.title ?? "")")
      ctx.expectEqual(row?.subtitle, "20 USD", "only what was asked: today's rates need no date")
      ctx.expect(row?.credit?.hasPrefix("Converted with rates from the European Central Bank, ") == true, "the ⓘ's credit cites the source")
      ctx.expect(row?.spoken?.contains("European Central Bank") == true, "VoiceOver names the source")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.5)
        ctx.capture(w, "lazy-search-answer-currency-\(scheme.rawValue)")
      }
      app.colorScheme = previousScheme
      NSPasteboard.general.clearContents()
      ctx.expect(model.copyAnswerAboveBar(), "copied")
      try await ctx.waitUntil("the bar closed", timeout: 3) { system.currentLazySearchModel == nil }
      let copied = NSPasteboard.general.string(forType: .string) ?? ""
      ctx.expect(copied.hasPrefix("18") && copied.hasSuffix("46") && !copied.contains("€"), "the number copied: \(copied)")

      // Rates kept 10 days (a Mac offline): the row says their day.
      let old = Date().addingTimeInterval(-10 * 86_400)
      let oldDay = ISO8601DateFormatter.string(from: old, timeZone: TimeZone(identifier: "UTC")!, formatOptions: [.withFullDate])
      let today = ISO8601DateFormatter.string(from: Date(), timeZone: TimeZone(identifier: "UTC")!, formatOptions: [.withFullDate])
      ctx.onCleanup { _ = try? await E2EDew.mock(ctx, "POST", "/__mock/rates", body: ["date": today]) }
      try await E2EDew.mock(ctx, "POST", "/__mock/rates", body: ["date": oldDay])
      let refetched = await backend.currencyRates.refreshIfDue(force: true)
      ctx.expect(refetched && backend.currencyRates.rates?.date == oldDay, "the old day's table kept")
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
      system.env.presentLazySearch()
      try await ctx.waitUntil("command bar open again", timeout: 3) { system.currentLazySearchModel != nil }
      let stale = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
      stale.searchText = "20 usd in eur"
      try await ctx.waitUntil("the conversion", timeout: 3) { stale.answerRow != nil }
      let staleRow = stale.answerRow
      ctx.expect(staleRow?.subtitle?.hasPrefix("20 USD · rates from ") == true, "old rates say their day: \(staleRow?.subtitle ?? "")")
      for scheme in [ColorSchemeSetting.light, .dark] {
        app.colorScheme = scheme
        await ctx.sleep(0.5)
        ctx.capture(w, "lazy-search-answer-currency-old-\(scheme.rawValue)")
      }
      app.colorScheme = previousScheme
      try await E2EDew.mock(ctx, "POST", "/__mock/rates", body: ["date": today])
      _ = await backend.currencyRates.refreshIfDue(force: true)

      // Beyond the ECB's: a pegged currency, a central bank's and HMRC's month, each naming its source in the ⓘ's credit.
      for (text, name, cites) in [("100 usd in aed", "peg", "Central Bank of the UAE's peg of 3.6725 AED to the US dollar"),
                                  ("10000 kzt in usd", "central-bank", "the National Bank of Kazakhstan, "),
                                  ("1000 twd in usd", "monthly", "Contains public sector information licensed under the Open Government Licence v3.0")] {
        system.env.modals.dismiss()
        try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
        for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
        system.env.presentLazySearch()
        try await ctx.waitUntil("command bar open: \(text)", timeout: 3) { system.currentLazySearchModel != nil }
        let more = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
        more.searchText = text
        try await ctx.waitUntil("\(text): the conversion", timeout: 3) { more.answerRow != nil }
        let credit = more.answerRow?.credit ?? ""
        ctx.expect(credit.contains(cites), "\(text): the credit names its source: \(credit)")
        for scheme in [ColorSchemeSetting.light, .dark] {
          app.colorScheme = scheme
          await ctx.sleep(0.5)
          ctx.capture(w, "lazy-search-answer-currency-\(name)-\(scheme.rawValue)")
        }
        app.colorScheme = previousScheme
      }
    }

    s.test("lazy search: each kind of answer shows over the bar, light and dark", timeout: 60, requires: [.shellDriver, .commandDriver]) { ctx in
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
        try await ctx.waitUntil("\(text): the answer", timeout: 3) { model.answerRow != nil }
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

/// The ⓘ on a conversion's answer: pressed, its
/// credit opens above the answer (the ⓘ stays where it is), the bar stays open and nothing is copied; pressed again, it
/// closes. Captured closed and open, in
/// light and dark. `link`: the licence link the credit must carry (OGL's for HMRC), nil for none; its click is
/// `checkLink`'s, with Dew in front.
@MainActor
enum E2EAnswerCredit {
  static func check(_ ctx: E2EContext, _ w: NSWindow, app: AppState, system: CommandSystem, text: String, name: String,
                    credit: String, link: String?) async throws {
    for scheme in [ColorSchemeSetting.light, .dark] {
      app.colorScheme = scheme
      system.env.modals.dismiss()
      try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
      for toast in app.toasts.toasts { app.toasts.dismiss(id: toast.id) }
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
      try await ctx.waitUntil("\(text): the conversion", timeout: 3) { model.answerRow != nil }
      let row = try ctx.unwrap(model.answerRow, "the answer row")
      ctx.expect(row.credit?.hasPrefix(credit) == true, "\(text): the credit names its source: \(row.credit ?? "")")
      if let link {
        ctx.expectEqual(row.creditLinks.map(\.url.absoluteString), [link], "\(text): the licence's link in the credit")
      } else {
        ctx.expect(row.creditLinks.isEmpty, "\(text): no link where no licence asks for one")
      }
      try await ctx.waitUntil("\(text): the ⓘ on screen", timeout: 3) { E2EViewFrames.frame("lazySearch.answer.creditButton", in: w) != nil }
      ctx.expect(E2EViewFrames.frame("lazySearch.answer.credit", in: w) == nil, "\(text): the credit closed at first")
      await ctx.sleep(0.4)
      ctx.capture(w, "lazy-search-answer-currency-\(name)-\(scheme.rawValue)")
      NSPasteboard.general.clearContents()
      let info = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.creditButton", in: w), "the ⓘ")
      await E2EInput.click(at: NSPoint(x: info.midX, y: info.midY), in: w)
      try await ctx.waitUntil("\(text): the credit open above the answer", timeout: 3) {
        E2EViewFrames.frame("lazySearch.answer.credit", in: w) != nil
      }
      let creditFrame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.credit", in: w), "the credit")
      ctx.expect(creditFrame.minY > info.maxY, "\(text): above the ⓘ's line: \(creditFrame) over \(info)")
      let infoOpen = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.creditButton", in: w), "the ⓘ, open")
      ctx.expect(abs(infoOpen.midY - info.midY) <= 1, "\(text): the ⓘ stays under the pointer")
      ctx.expectEqual(model.openCredit, row.id, "\(text): the model has it open")
      ctx.expect(system.currentLazySearchModel === model, "\(text): the bar stays open")
      ctx.expect(NSPasteboard.general.string(forType: .string) == nil, "\(text): nothing copied: the row wasn't chosen")
      await ctx.sleep(0.4)
      ctx.capture(w, "lazy-search-answer-currency-\(name)-credit-\(scheme.rawValue)")
      await E2EInput.click(at: NSPoint(x: info.midX, y: info.midY), in: w)
      try await ctx.waitUntil("\(text): closed again", timeout: 3) { E2EViewFrames.frame("lazySearch.answer.credit", in: w) == nil }
    }
  }

  /// The credit's licence link, with Dew in front (`clickLink`): the bar opened on `text`, its answer's ⓘ on screen.
  static func checkLink(_ ctx: E2EContext, _ w: NSWindow, app: AppState, system: CommandSystem, text: String,
                        link: String) async throws {
    system.env.modals.dismiss()
    try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
    system.env.presentLazySearch()
    try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
    let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
    model.searchText = text
    try await ctx.waitUntil("\(text): the conversion", timeout: 3) { model.answerRow != nil }
    try await ctx.waitUntil("\(text): the ⓘ on screen", timeout: 3) { E2EViewFrames.frame("lazySearch.answer.creditButton", in: w) != nil }
    try await clickLink(ctx, w, app: app, system: system, text: text, link: link)
  }

  /// With real keys (fails without them): after the ⓘ's click the field still has the keys, so typing closes the credit,
  /// Return still searches, and ⌘C copies the answer.
  static func checkKeys(_ ctx: E2EContext, _ w: NSWindow, app: AppState, system: CommandSystem, text: String) async throws {
    system.env.modals.dismiss()
    try await ctx.waitUntil("closed", timeout: 3) { system.currentLazySearchModel == nil }
    system.env.presentLazySearch()
    try await ctx.waitUntil("command bar open", timeout: 3) { system.currentLazySearchModel != nil }
    let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
    guard ctx.canUseRealInput(w) else { try ctx.fail("real keys needed: Dew isn't the key app") }
    try await ctx.waitUntil("the field has the keys", timeout: 3) { w.firstResponder is NSTextView }
    await E2EInput.type(text, in: w)
    try await ctx.waitUntil("\(text): the conversion", timeout: 3) { model.answerRow != nil }
    // Text selected in the field: ⌘C copies that text, as in any field; the bar stays.
    NSPasteboard.general.clearContents()
    await E2EInput.press("a", modifiers: .command, in: w)
    await E2EInput.press("c", modifiers: .command, in: w)
    try await ctx.waitUntil("\(text): the selected text copied", timeout: 3) { NSPasteboard.general.string(forType: .string) == text }
    ctx.expect(system.currentLazySearchModel === model, "\(text): the bar stays for a copy of the field's own text")
    await E2EInput.press(.rightArrow, in: w)
    try await ctx.waitUntil("\(text): the ⓘ on screen", timeout: 3) { E2EViewFrames.frame("lazySearch.answer.creditButton", in: w) != nil }
    let info = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.creditButton", in: w), "the ⓘ")
    await E2EInput.click(at: NSPoint(x: info.midX, y: info.midY), in: w)
    try await ctx.waitUntil("\(text): open for the keys", timeout: 3) { model.openCredit == model.answerRow?.id }
    await E2EInput.type(" ", in: w)
    try await ctx.waitUntil("\(text): typing closes the credit", timeout: 3) { model.openCredit == nil }
    ctx.expectEqual(model.searchText, text + " ", "\(text): the key reached the field")
    try await ctx.waitUntil("\(text): still the conversion", timeout: 3) { model.answerRow != nil }
    guard case .copyAnswer(let copyText) = model.answerRow?.action else { try ctx.fail("\(text): no answer to copy") }
    try await ctx.waitUntil("\(text): the ⓘ back", timeout: 3) { E2EViewFrames.frame("lazySearch.answer.creditButton", in: w) != nil }
    let again = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.creditButton", in: w), "the ⓘ")
    await E2EInput.click(at: NSPoint(x: again.midX, y: again.midY), in: w)
    try await ctx.waitUntil("\(text): open for ⌘C", timeout: 3) { model.openCredit == model.answerRow?.id }
    ctx.expect(model.flatOptions.first.map { if case .search = $0.action { return true }; return false } == true
               && model.highlightedIndex == 0, "\(text): Return would search")
    NSPasteboard.general.clearContents()
    await E2EInput.press("c", modifiers: .command, in: w)
    try await ctx.waitUntil("\(text): ⌘C closes the bar", timeout: 3) { system.currentLazySearchModel == nil }
    ctx.expectEqual(NSPasteboard.general.string(forType: .string), copyText, "\(text): ⌘C copied the answer")

  }

  /// The credit's licence link, clicked where it's drawn: it opens as a Dew page and the bar closes, and the row isn't
  /// chosen (nothing copied).
  static func clickLink(_ ctx: E2EContext, _ w: NSWindow, app: AppState, system: CommandSystem, text: String,
                        link: String) async throws {
    let model = try ctx.unwrap(system.currentLazySearchModel, "the bar's model")
    let info = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.creditButton", in: w), "the ⓘ")
    await E2EInput.click(at: NSPoint(x: info.midX, y: info.midY), in: w)
    try await ctx.waitUntil("\(text): the credit open for its link", timeout: 3) {
      E2EViewFrames.frame("lazySearch.answer.credit", in: w) != nil
    }
    // Where the credit settles: the bar grows and moves as it opens, so a frame read at once can be the one before.
    var frame = try ctx.unwrap(E2EViewFrames.frame("lazySearch.answer.credit", in: w), "the credit")
    for _ in 0..<15 {
      await ctx.sleep(0.15)
      guard let now = E2EViewFrames.frame("lazySearch.answer.credit", in: w) else { break }
      if now == frame { break }
      frame = now
    }
    let row = try ctx.unwrap(model.answerRow, "the answer row")
    let point = try ctx.unwrap(linkPoint(row.credit ?? "", links: row.creditLinks, in: frame), "where the link is drawn")
    NSPasteboard.general.clearContents()
    await E2EInput.click(at: point, in: w)
    try await ctx.waitUntil("\(text): the licence opens as a Dew page", timeout: 5) {
      app.library.allTabs.contains { $0.url?.absoluteString == link }
    }
    ctx.expect(system.currentLazySearchModel == nil, "\(text): the bar closed for the page")
    ctx.expect(NSPasteboard.general.string(forType: .string) == nil, "\(text): nothing copied: the row wasn't chosen")
    for tab in app.library.allTabs where tab.url?.absoluteString == link { app.actions.removeTab(tab, canUndo: false) }
  }

  /// The middle of the link's last characters in the credit's frame (window coordinates), laid out as the row draws it:
  /// 12 pt, inside 48 pt before and 16 after.
  static func linkPoint(_ credit: String, links: [LazySearchLocalAnswer.CreditLink], in frame: NSRect) -> NSPoint? {
    let text = NSMutableAttributedString(LazySearchLocalAnswer.creditText(credit, links: links))
    let all = NSRange(location: 0, length: text.length)
    text.addAttribute(.font, value: NSFont.systemFont(ofSize: 12), range: all)
    var link: NSRange?
    text.enumerateAttribute(.link, in: all) { value, range, _ in if value != nil { link = range } }
    guard let link, link.length >= 3 else { return nil }
    let storage = NSTextStorage(attributedString: text), layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: frame.width - 64, height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    let glyphs = layout.glyphRange(forCharacterRange: NSRange(location: NSMaxRange(link) - 3, length: 3), actualCharacterRange: nil)
    let rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
    return NSPoint(x: frame.minX + 48 + rect.midX, y: frame.maxY - rect.midY)
  }
}

@MainActor
private extension LazySearchModel {
  /// The answer worked out on the Mac, shown over the bar.
  var answerRow: LazySearchOption? { answerAboveBar }
}
