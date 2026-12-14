import Foundation

/// Developer mode: tools for testing builds and reproducing problems. It turns on in
/// Settings › Advanced (`Preferences.developerMode`), whose switch shows for a Debug build or a dev bundle id, and for
/// an account with the server's `developer` flag (`DewFlag.developer`). On, the menu bar has a Developer menu and the
/// command bar a Developer section (`Commands.developer`); off, neither shows and nothing of it runs.
public enum DeveloperMode {
  /// A Debug build, or a dev copy (`com.dewbrowser.macos.dev`, the AppKit app's `.appkit.dev`, a test copy's
  /// `.dev.<name>`): the switch shows and starts on.
  public static var isDevBuild: Bool {
    #if DEBUG
    return true
    #else
    return isDevBundleID(Bundle.main.bundleIdentifier)
    #endif
  }

  /// `id` is a dev copy's: it ends in `.dev` or has `.dev.` in it.
  public static func isDevBundleID(_ id: String?) -> Bool {
    guard let id else { return false }
    return id.hasSuffix(".dev") || id.contains(".dev.")
  }

  /// Set (`withValue`) around a script call developer mode's own tools or a test make on a page that runs without Dew:
  /// otherwise the page refuses the app's script calls (evaluations, isolated worlds, new-document scripts) for its
  /// visit, as it does Dew's page scripts.
  @TaskLocal public static var bypassesNoDewGate = false

  /// What a refused call fails with.
  public static let refusedWithoutDew = "the page runs without Dew (developer mode)"

  /// A host's site for "Run this page without Dew"'s visit: its registrable domain (the public suffix list), the host
  /// itself for an IP address or a suffix the list doesn't know.
  public static func site(of host: String) -> String { SiteMatching.registrableSite(of: host) }
}

/// What the Developer menu and the command bar's Developer section do (`CommandContext.performDeveloperAction`).
public enum DeveloperAction: String, CaseIterable, Sendable {
  /// The page runs without any of Dew's page scripts until it closes or goes to another site
  /// (`BrowserHandle.setRunsWithoutDew`); again, it runs with them.
  case runWithoutDew
  /// Each extension's state, worker, errors and the pages it can see, read only (`DeveloperExtensionReport`).
  case extensions
  /// What the page sees of the engine (`DeveloperFingerprint`), its console errors (`DeveloperConsole`) and the
  /// extensions, read now, as one text block on the clipboard (`DeveloperPageReport`).
  case copyPageReport

  public var commandID: CommandID {
    switch self {
    case .runWithoutDew: return .developerRunWithoutDew
    case .extensions: return .developerExtensions
    case .copyPageReport: return .developerCopyPageReport
    }
  }

  /// The menu item's and the command row's title. Run without Dew's says what a second press does.
  public func title(runsWithoutDew: Bool) -> String {
    switch self {
    case .runWithoutDew: return runsWithoutDew ? "Run this page with Dew again" : "Run this page without Dew"
    case .extensions: return "Extension diagnostics"
    case .copyPageReport: return "Copy page report"
    }
  }

  var symbol: String {
    switch self {
    case .runWithoutDew: return "scope"
    case .extensions: return "puzzlepiece.extension"
    case .copyPageReport: return "doc.on.clipboard"
    }
  }

  var keywords: String {
    switch self {
    case .runWithoutDew: return "developer qa debug scripts off clean reload plain chromium repro"
    case .extensions: return "developer qa debug extension service worker console errors devtools"
    case .copyPageReport: return "developer qa debug bug report repro copy fingerprint user agent client hints webdriver console errors"
    }
  }

  /// Acts on the page in front: unavailable without a Chromium page there. The extension report is the engine's own.
  var needsChromiumPage: Bool { self != .extensions }
}

extension Commands {
  /// Developer mode's section: each row only while it's on (no row otherwise, so the command bar is as before).
  static var developer: [CommandDefinition] {
    DeveloperAction.allCases.map { action in
      CommandDefinition(action.commandID, persistedID: false, row: { env in
        let ctx = env.context
        guard ctx.developerMode else { return nil }
        return CommandRow(title: action.title(runsWithoutDew: ctx.activePageRunsWithoutDew), icon: .symbol(action.symbol),
                          disabled: action.needsChromiumPage && !ctx.activePageIsChromium, category: .developer,
                          keywords: action.keywords, priority: .low)
      }) { inv in
        guard inv.context.developerMode else { return }
        inv.context.performDeveloperAction(action)
      }
    } + DeveloperSpeed.allCases.map { speed in
      // Speed: a row per choice, the one in use marked (none while the slider is between two).
      CommandDefinition(speed.commandID, persistedID: false, row: { env in
        let ctx = env.context
        guard ctx.developerMode else { return nil }
        return CommandRow(title: "Speed: \(speed.title)", rightText: ctx.developerSpeed == speed ? "Current" : nil,
                          icon: .symbol("tortoise"), category: .developer, keywords: speedKeywords, priority: .low)
      }) { inv in
        guard inv.context.developerMode else { return }
        inv.context.setDeveloperSpeedFactor(speed.lengthFactor)
      }
    } + [
      // Speed's checkbox: the whole clock (Dew's windows and pages), or only Dew's own moves.
      CommandDefinition(DeveloperSpeed.wholeClockCommandID, persistedID: false, row: { env in
        let ctx = env.context
        guard ctx.developerMode else { return nil }
        return CommandRow(title: "Speed: Slow the whole clock", rightText: ctx.developerSlowsWholeClock ? "On" : "Off",
                          icon: .symbol("clock"), category: .developer, keywords: speedKeywords + " clock whole moves", priority: .low)
      }) { inv in
        guard inv.context.developerMode else { return }
        inv.context.setDeveloperSlowsWholeClock(!inv.context.developerSlowsWholeClock)
      },
    ]
  }

  private static var speedKeywords: String { "developer qa debug animation motion slow fast speed slower faster" }
}
