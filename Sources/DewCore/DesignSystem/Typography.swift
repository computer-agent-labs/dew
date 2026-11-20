import CoreText
import Foundation

/// Bundled fonts. The brand font (variable `wght` 100–900) is only for onboarding / "welcome home" / Recap
/// headings; everything else is the system font (SF Pro, 13pt body). Press Start 2P (SIL Open Font License,
/// `Licenses/manual.json`) is the pixel font of the mascot's pet name on the Welcome member card.
public enum DewFont {
  public static let brandFamily = "BrandDisplay"
  /// Press Start 2P's PostScript name.
  public static let pixelPostScriptName = "PressStart2P-Regular"

  private static let registration: Bool = ["BrandDisplay", "PressStart2P-Regular"].map(DewFont.register).allSatisfy { $0 }

  private static func register(_ resource: String) -> Bool {
    guard let url = Bundle.dewCore.url(forResource: resource, withExtension: "ttf") else { return false }
    var error: Unmanaged<CFError>?
    if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) { return true }
    // Already registered in this process counts as success.
    let code = error.map { CFErrorGetCode($0.takeRetainedValue()) }
    return code == CTFontManagerError.alreadyRegistered.rawValue
  }

  /// Registers the bundled fonts for this process (idempotent, thread-safe). Returns success.
  @discardableResult
  public static func registerBundledFonts() -> Bool {
    registration
  }
}
