import Foundation

/// The "User agent" setting's Safari choice: real Safari has no `navigator.userAgentData` (nor `NavigatorUAData`), but
/// Chromium keeps the object, with no brands, under a user agent override without client hints. This script removes
/// both at document start, before the page's own scripts, in every frame whose user agent is Safari's shape: the
/// page and its same-process frames under the override (`TabRuntime.userAgentPolicy`), never a frame that kept the
/// engine's own (a cross-site frame in its own process). Workers keep theirs (scripts don't run there).
public enum SafariUserAgentData {
  public static let source = #"""
  (() => {
    const ua = navigator.userAgent;
    if (/Chrome\/|Chromium\//.test(ua) || !/Version\/[\d.]+ Safari\//.test(ua)) return;
    try { delete Navigator.prototype.userAgentData; } catch (e) {}
    try { delete globalThis.NavigatorUAData; } catch (e) {}
  })();
  """#

  /// Blank, srcdoc and blob frames too (a fresh iframe a page makes to read an untouched `navigator`): a frame that kept
  /// the object beside a top frame without it would show the change. Not a `window.open()` with no address: that
  /// window has the engine's own user agent (the override doesn't reach it), so the script leaves it as it is.
  public static let userScript = UserScript(name: "dew-safari-user-agent-data", source: source, injectionTime: .documentStart,
                                            allFrames: true, matchAboutBlank: true)

  /// Whether any site (a saved row, a private page's own row) or the default row loads as Safari: the script is only
  /// installed then.
  @MainActor
  public static func needed(in library: BrowserLibrary) -> Bool {
    let rows = library.pagePreferencesArray + library.privatePagePreferences + [library.defaultPagePreference]
    return rows.contains { $0.userAgent == "Safari" }
  }
}
