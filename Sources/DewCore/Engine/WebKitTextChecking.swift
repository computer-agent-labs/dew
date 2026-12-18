import Foundation

/// How WebKit pages check spelling, as Safari's do: misspellings underlined while typing, automatic correction as the
/// Mac has it, and no capital letter put at the start of what's typed.
///
/// The capital letter is the correction that cost clicks: with automatic correction on (the Mac's default), WebKit asks
/// macOS to capitalize the first word typed in a field, and macOS shows its suggestion bubble under it ("Jkdf ×"). That
/// bubble takes the next click into the page: WebKit hands the click to the field's input context, which closes the
/// bubble with it, and the page never gets the click. Safari's pages leave automatic correction on and don't capitalize,
/// so no bubble comes up for it; Dew's WebKit pages do the same (`prepare`).
///
/// Checking while typing is off in WebKit unless its key says otherwise, so Dew registers it on. WebKit reads the key
/// once, the first time a page checks text. A choice made from Edit › Spelling and Grammar is saved to Dew's own
/// defaults by WebKit, and wins from then on, as Safari's choices do in Safari's. Automatic correction has no
/// registered value: with none, WebKit follows the Mac's "Correct spelling automatically" setting, as Safari does.
/// Chromium pages and Dew's own text fields don't read any of this.
public enum WebKitTextChecking {
  /// WebKit's key for "Check Spelling While Typing" in its pages.
  public static let continuousSpellCheckingKey = "WebContinuousSpellCheckingEnabled"

  /// The defaults Dew registers.
  public static let registeredDefaults: [String: Bool] = [continuousSpellCheckingKey: true]

  /// Registers the defaults in `defaults` (the app's standard defaults, which WebKit reads). Call before the first web
  /// view is made: WebKit reads the keys once.
  public static func registerDefaults(in defaults: UserDefaults = .standard) {
    defaults.register(defaults: registeredDefaults)
  }

  /// WebKit's private page setting for capitalizing the first word typed (`_initialCapitalizationEnabled`, on by default).
  public static let initialCapitalizationKey = "initialCapitalizationEnabled"

  /// Turns capitalization off on a page's `WKWebViewConfiguration`, before the page is made from it. A WebKit without
  /// the setting is left as it is: a key it doesn't know would throw.
  public static func prepare(_ configuration: NSObject) {
    guard configuration.responds(to: NSSelectorFromString("_setInitialCapitalizationEnabled:")) else { return }
    configuration.setValue(false, forKey: initialCapitalizationKey)
  }
}
