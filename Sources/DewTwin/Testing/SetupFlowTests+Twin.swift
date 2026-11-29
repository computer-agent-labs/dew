#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// What the setup flow's suite (Testing/Suites/SetupFlowTests.swift) names from today's SwiftUI files, under the twin's
// own: the sign-in's toast rule (SignInModalView.swift's `postsSignedInToast`) and the preview's spec (OnboardingSystem+SwiftUI.swift's `previewSpec`).

typealias SignInModalView = TwinSignInModal

extension OnboardingSystem {
  /// The app on the right, as the page shows it: the twin's (`twinPreviewSpec`).
  var previewSpec: SetupPreviewSpec { twinPreviewSpec }
}
