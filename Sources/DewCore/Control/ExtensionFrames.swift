import Foundation

/// Frames an extension draws in a page (a password manager's in-page menu, its unlock prompt, a webcard): agents never
/// press, type or key into them. Managers put a `chrome-extension://` frame in a closed shadow root under a login field;
/// snapshots already leave it out, but a click at its point, or keys once it had the focus, reached it, so an agent could
/// sign in through the manager without Dew's sign-in card (Aside's agents work that way).
///
/// A press is decided from DevTools' own description of the node at its point (`DOM.getNodeForLocation`, which sees into
/// closed shadow roots) and the frame's real address; keys from the frame that has the keyboard (the engine's focused
/// frame). Chrome's own PDF viewer is an extension frame too, and isn't one of these: it's the page's content.
public enum ExtensionFrames {
  /// What an agent gets back when its input would reach one.
  public static let refusal = "Nothing was sent: that's a browser extension's own part of the page (a password manager's menu, say), "
    + "which only the person uses. Ask them, or press Escape to close it."

  /// Elements that hold a document of their own.
  static let frameOwners: Set<String> = ["IFRAME", "FRAME", "EMBED", "OBJECT", "FENCEDFRAME", "PORTAL"]

  /// Chromium's built-in PDF viewer (a component extension): a PDF page's content, which agents may use.
  static let pdfViewer = "mhjfbmdgcfjbbpaeojofohoefgiehjai"

  /// Whether `address` (a frame's URL, or its `src` or `data`) is an extension's or the browser's own page rather than
  /// the web's: anything but http(s), `data:`, `blob:`, `about:`, `javascript:`, `file:` and a relative address (the
  /// page's own site). The PDF viewer isn't (by its host, parsed).
  public static func isExtensionAddress(_ address: String) -> Bool {
    let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let colon = trimmed.firstIndex(of: ":") else { return false }
    let scheme = trimmed[..<colon].lowercased()
    // A relative path with a colon later ("a/b:c") has no scheme.
    guard !scheme.isEmpty, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+-.".contains($0) }),
          scheme.first?.isLetter == true else { return false }
    if ["http", "https", "data", "blob", "about", "javascript", "file"].contains(scheme) { return false }
    // The PDF viewer by its host, parsed: `chrome-extension://<viewer>@<manager>/…` is the manager's.
    if scheme == "chrome-extension", let parts = URLComponents(string: trimmed), parts.host?.lowercased() == pdfViewer,
       parts.user == nil, parts.password == nil { return false }
    return true
  }

  /// A described node (`DOM.describeNode`'s `node`) that holds a document of its own.
  public static func isFrameOwner(_ node: [String: Any]) -> Bool {
    (node["nodeName"] as? String).map { frameOwners.contains($0.uppercased()) } ?? false
  }

  /// `DOM.describeNode`'s answer for the node at a press's point, and its frame's address when DevTools knows it
  /// (`Target.getTargetInfo` of the node's `frameId`): whether the press lands in an extension's frame. The frame's real
  /// address decides; without one, its `src` / `data` attribute.
  public static func pressRefused(describeNode answer: [String: Any], frameURL: String? = nil) -> Bool {
    guard let node = answer["node"] as? [String: Any], isFrameOwner(node) else { return false }
    if let frameURL, !frameURL.isEmpty { return isExtensionAddress(frameURL) }
    let attributes = node["attributes"] as? [String] ?? []
    var index = 0
    while index + 1 < attributes.count {
      let attribute = attributes[index].lowercased()
      if attribute == "src" || attribute == "data", isExtensionAddress(attributes[index + 1]) { return true }
      index += 2
    }
    return false
  }

  /// Whether keys go into an extension's frame: the frame that has the keyboard (`BrowserHandle.focusedFrameURL`) is one.
  public static func keysRefused(focusedFrame url: URL?) -> Bool {
    url.map { isExtensionAddress($0.absoluteString) } ?? false
  }
}
