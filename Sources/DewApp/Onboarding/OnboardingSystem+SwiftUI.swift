import AppKit
import DewCore
import SwiftUI

// SwiftUI's side of OnboardingSystem (OnboardingSystem.swift): kept apart so the AppKit twin
// compiles the rest without SwiftUI.

extension OnboardingSystem {
  func view(cornerRadius: CGFloat) -> some View { SetupView(system: self, cornerRadius: cornerRadius) }

  /// Magic's tint in the preview: a violet (the new page's gradient leaves the brand accent as it is).
  var magicTint: Color { SetupLookThumbnail.defaultMagicTint }
}
