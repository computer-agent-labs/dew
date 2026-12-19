import Foundation

/// A Peek's or pop-up's certificate warning (`TabRuntime.popupCertificateWarning(for:)`): its load error while it's a
/// certificate's, an insecure site's (`LoadError.httpsFirst`) or another of the engine's security warnings
/// (`LoadError.securityWarning`), for the warning over its card, as a page's error card shows over the page.
@MainActor
@Observable
public final class PopupCertificateWarning {
  public private(set) var error: LoadError?
  /// Its site only looks like a well-known one: Dew's hint for it (`LookalikeHint`), while it shows.
  public private(set) var safetyTip: SafetyTip?

  public init() {}

  func update(_ state: BrowserState) {
    if safetyTip != state.safetyTip { safetyTip = state.safetyTip }
    let error = state.lastError.flatMap {
      ErrorPageContent.NetError.certErrors.contains($0.code) || $0.httpsFirst || $0.securityWarning != nil ? $0 : nil
    }
    if self.error != error { self.error = error }
  }
}
