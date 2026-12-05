#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

/// The server's minimum build (`MinimumBuildGate`), against the mock server's
/// `/v1/app`: the run's build stands in for an old one (its own is a local build, never held back), the downloaded update
/// is the test's, and Update Dew's restart and Quit are recorded, never done.
final class MinimumBuildE2ESuites: E2ESuiteProvider {
  /// The alert as the gate shows it, recorded: answered by the test, or taken away by the gate (`dismiss`).
  @MainActor
  final class Recorder {
    var shown: [NSAlert] = []
    private var answer: CheckedContinuation<MinimumBuildGate.Choice, Never>?

    var presenter: MinimumBuildGate.Presenter {
      MinimumBuildGate.Presenter(show: { [weak self] alert in
        await withCheckedContinuation { continuation in
          self?.shown.append(alert)
          self?.answer = continuation
        }
      }, dismiss: { [weak self] _ in self?.reply(.dismissed) })
    }

    var isUp: Bool { answer != nil }

    func reply(_ choice: MinimumBuildGate.Choice) {
      answer?.resume(returning: choice)
      answer = nil
    }
  }

  override func suites() -> [E2ESuite] {
    [E2ESuite("min-build") { s in
      s.summary = "The server's minimum build: download below it, then \"Update Dew to keep using it\" once the update is ready — mock server"

      s.test("below the minimum: the update downloads first, the alert only once it's ready; Update Dew restarts; a lower minimum closes it; a refused request brings the minimum",
             requires: [.captures]) { ctx in
        _ = try E2EDew.backend(ctx)
        let gate = try ctx.unwrap((NSApp.delegate as? AppDelegate)?.minimumBuild, "the minimum build's gate")
        let saved = (gate.currentBuild, gate.triedAtLaunch, gate.readyVersion, gate.canInstall, gate.checkForUpdates, gate.restart,
                     gate.quit, gate.presenter)
        var ready: String?
        var checks = 0, restarts = 0, quits = 0
        let recorder = Recorder()
        gate.currentBuild = 100
        gate.triedAtLaunch = false
        gate.readyVersion = { ready }
        gate.canInstall = { true }
        gate.checkForUpdates = { checks += 1 }
        gate.restart = { restarts += 1 }
        gate.quit = { quits += 1 }
        gate.presenter = recorder.presenter
        // A local build never asks on its own: listening for refused requests (and the hourly ask) as a published one.
        gate.check.start()
        ctx.onCleanup {
          gate.check.stop()
          // An alert still up (a step that failed with it shown) goes first: a modal one would hold the run.
          if let shown = gate.shown { gate.presenter.dismiss(shown) }
          if NSApp.modalWindow != nil { NSApp.abortModal() }
          recorder.reply(.dismissed)
          (gate.currentBuild, gate.triedAtLaunch, gate.readyVersion, gate.canInstall, gate.checkForUpdates, gate.restart, gate.quit,
           gate.presenter) = saved
          UserDefaults.standard.removeObject(forKey: MinimumBuild.triedKey)
          _ = try? await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": NSNull()])
          await gate.check.refresh()
        }

        ctx.log("step: No minimum")
        // No minimum: nothing.
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": NSNull()])
        await gate.check.refresh()
        ctx.expectEqual(gate.step, .none, "no minimum: nothing")
        let asked = try await E2EDew.requests(ctx, path: "/v1/app")
        ctx.expectEqual(asked.last?["headers"]["dewClient"].string, "mac/dev", "the request says which app and build (a local build here)")
        ctx.expectEqual(asked.last?["headers"]["authorization"].string, nil, "public: no token")

        ctx.log("step: Below it with nothing downloaded")
        // Below it with nothing downloaded: the update downloads (Check for updates, once), and Dew stays usable.
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": 245])
        await gate.check.refresh()
        ctx.expectEqual(gate.check.minBuild, 245, "the server's minimum")
        ctx.expectEqual(checks, 1, "the update is asked for")
        ctx.expect(recorder.shown.isEmpty, "no alert without a downloaded update")
        gate.evaluate()
        ctx.expectEqual(checks, 1, "once per launch: the updater's own retries carry on")

        ctx.log("step: Downloaded")
        // Downloaded: the alert.
        ready = "0.0.175"
        gate.evaluate()
        try await ctx.waitUntil("the alert shows", timeout: 3) { recorder.isUp }
        let alert = try ctx.unwrap(recorder.shown.last, "the alert")
        ctx.expectEqual(alert.messageText, "Update Dew to keep using it", "title")
        ctx.expectEqual(alert.informativeText, "This version of Dew is no longer supported. Version 0.0.175 is ready to install.", "text")
        ctx.expectEqual(alert.buttons.map(\.title), ["Update Dew", "Quit"], "buttons: Update Dew is the default")
        ctx.expectEqual(alert.buttons.last?.keyEquivalent, "\u{1b}", "Esc quits")
        gate.evaluate()
        ctx.expectEqual(recorder.shown.count, 1, "one alert at a time")
        Self.captureLightAndDark2x(ctx, alert, "min-build/alert")

        ctx.log("step: Update Dew")
        // Update Dew: restarts into the downloaded update, and remembers it was chosen on this build.
        recorder.reply(.update)
        try await ctx.waitUntil("Update Dew restarts", timeout: 3) { restarts == 1 }
        ctx.expectEqual(UserDefaults.standard.object(forKey: MinimumBuild.triedKey) as? Int, 100, "chosen on build 100")
        ctx.expect(MinimumBuild.triedAtLaunch(currentBuild: 100, defaults: .standard), "a relaunch on this build wouldn't ask again")
        ctx.expectEqual(quits, 0, "nothing quit")

        ctx.log("step: Asked again")
        // Asked again (still here after the restart was asked), then the minimum goes down: the alert goes by itself.
        gate.evaluate()
        try await ctx.waitUntil("the alert is back", timeout: 3) { recorder.isUp }
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": 100])
        await gate.check.refresh()
        try await ctx.waitUntil("a minimum at this build closes the alert", timeout: 3) { !recorder.isUp && gate.shown == nil }
        ctx.expectEqual(gate.step, .none, "at the minimum: nothing")
        ctx.expectEqual(restarts, 1, "no second restart")

        ctx.log("step: The real alert")
        // The real alert (app-modal) is taken away the same way, though the modal loop holds the main actor: the server is
        // asked from off it while the alert is up. Undone on the server before it shows, it comes and goes by itself.
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": 245])
        await gate.check.refresh()
        try await ctx.waitUntil("the alert is up again", timeout: 3) { recorder.isUp }
        // Asked often while the next alert is up (this recorded one keeps its hourly watcher).
        gate.watchEvery = .milliseconds(300)
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": NSNull()])
        let shownBefore = MinimumBuildGate.modalsShown
        let rescued = RescueFlag()
        // Never hold the run: a modal alert still up after 20 s is closed here, and the step fails.
        let rescue = Task.detached {
          try? await Task.sleep(for: .seconds(20))
          if Task.isCancelled { return }
          MinimumBuildGate.onMainRunLoop {
            if MinimumBuildGate.modalAlert != nil { rescued.on = true; NSApp.abortModal() }
          }
        }
        // The recorded alert goes; the gate, still holding 245, shows the real one at once.
        gate.presenter = .modal
        recorder.reply(.dismissed)
        try await ctx.waitUntil("the app-modal alert came and went by itself", timeout: 30) {
          MinimumBuildGate.modalsShown > shownBefore && gate.shown == nil
        }
        rescue.cancel()
        ctx.expect(!rescued.on, "closed by the server's answer, not the test's rescue")
        ctx.expectEqual(gate.check.minBuild, nil, "the watcher's answer counted")
        gate.watchEvery = .seconds(60 * 60)
        gate.presenter = recorder.presenter
        ready = nil

        ctx.log("step: A request refused for this build")
        // A request refused for this build (426 with X-Dew-Min-Build) brings the minimum before /v1/app is asked again.
        try await E2EDew.mock(ctx, "POST", "/__mock/min-build", body: ["minBuild": 260, "refuse": true])
        ctx.expectEqual(gate.check.minBuild, nil, "not asked yet")
        // Any request does: the check-in's, signed in or not (the mock refuses before it reads the token).
        do {
          _ = try await E2EDew.backend(ctx).api.me(token: "e2e")
          ctx.expect(false, "the check-in is refused")
        } catch let error as DewAPIError {
          ctx.expectEqual(error, .appUpdateRequired(minBuild: 260, message: "This version of Dew is too old. Update Dew to keep using it."),
                          "the server's words, for the feature that asked")
        }
        try await ctx.waitUntil("the refusal's minimum counts", timeout: 3) { gate.check.minBuild == 260 }
        ctx.expectEqual(checks, 2, "below it again: the update is asked for")
        ctx.expectEqual(quits, 0, "nothing quit")
      }
    }]
  }

  /// The alert as AppKit draws it, at 2x, in the light and dark appearances (`<name>-light@2x`, `<name>-dark@2x`).
  @MainActor
  static func captureLightAndDark2x(_ ctx: E2EContext, _ alert: NSAlert, _ name: String) {
    let was = NSApp.appearance
    defer { NSApp.appearance = was }
    for (look, suffix) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      NSApp.appearance = NSAppearance(named: look)
      alert.window.appearance = NSAppearance(named: look)
      alert.layout()
      guard let view = alert.window.contentView?.superview ?? alert.window.contentView else { continue }
      view.layoutSubtreeIfNeeded()
      let size = view.bounds.size
      guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2), pixelsHigh: Int(size.height * 2),
                                       bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                       bytesPerRow: 0, bitsPerPixel: 0) else { continue }
      rep.size = size
      view.cacheDisplay(in: view.bounds, to: rep)
      // On the window's background in that appearance (the drawn view has none: dark text would sit on nothing).
      var background = CGColor(gray: 1, alpha: 1)
      NSAppearance(named: look)?.performAsCurrentDrawingAppearance {
        background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? background
      }
      guard let drawn = rep.cgImage,
            let context = CGContext(data: nil, width: drawn.width, height: drawn.height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { continue }
      let whole = CGRect(x: 0, y: 0, width: drawn.width, height: drawn.height)
      context.setFillColor(background)
      context.fill(whole)
      context.draw(drawn, in: whole)
      guard let image = context.makeImage() else { continue }
      let out = NSBitmapImageRep(cgImage: image)
      guard let png = out.representation(using: .png, properties: [:]) else { continue }
      ctx.expect(ctx.attach(png, name: E2EContext.slug("\(name)-\(suffix)@2x") + ".png", allowedWhenPrivate: true) != nil, "\(name) \(suffix) drawn at 2x")
    }
    alert.window.appearance = nil
  }
}

/// Set when the test had to close a modal alert itself.
final class RescueFlag: @unchecked Sendable {
  var on = false
}
