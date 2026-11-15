import CoreText
import Foundation

/// Bundled fonts: the brand font (variable `wght` 100–900), for onboarding /
/// "welcome home" / Recap headings; everything else is the system font (SF Pro, 13pt body).
public enum DewFont {
  public static let brandFamily = "BrandDisplay"

  private static let registration: Bool = {
    guard let url = Bundle.dewCore.url(forResource: "BrandDisplay", withExtension: "ttf") else { return false }
    var error: Unmanaged<CFError>?
    if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
    // Already registered in this process counts as success.
    let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
    return code == CTFontManagerError.alreadyRegistered.rawValue
  }()

  /// Registers the bundled fonts for this process (idempotent, thread-safe). Returns success.
  @discardableResult
  public static func registerBundledFonts() -> Bool {
    registration
  }
}
