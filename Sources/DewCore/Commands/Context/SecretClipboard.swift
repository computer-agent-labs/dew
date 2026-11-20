import AppKit

/// Secrets on the clipboard (nspasteboard.org's markers): what Dew copies as one, and what the command bar's "Paste and
/// go" leaves alone. Password managers (Dew's own copies, 1Password's, the Passwords app's) mark a copied secret
/// concealed; Paste and go doesn't offer it, since ⏎ on the empty bar would send it to the search engine.
public enum SecretClipboard {
  static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

  /// A password or card number: this Mac only (not Universal Clipboard), concealed and transient, so clipboard managers
  /// that follow nspasteboard.org don't keep it.
  public static func copy(_ string: String, to pasteboard: NSPasteboard) {
    _ = pasteboard.prepareForNewContents(with: .currentHostOnly)
    pasteboard.setString(string, forType: .string)
    pasteboard.setString("", forType: concealed)
    pasteboard.setString("", forType: transient)
  }

  /// The pasteboard's change count while it holds text or a link Paste and go may offer: not one marked concealed.
  /// Reads only the kinds of thing there, never the thing (no paste prompt from macOS).
  public static func offerableTextChangeCount(_ pasteboard: NSPasteboard) -> Int? {
    guard pasteboard.availableType(from: [.string, .URL]) != nil, pasteboard.availableType(from: [concealed]) == nil else { return nil }
    return pasteboard.changeCount
  }
}
