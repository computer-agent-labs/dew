import AppKit
import DewCore

// What the setup flow's suite (Testing/Suites/SetupFlowTests.swift) names from today's SwiftUI files, under the twin's
// own: the basics' line check (SetupPages.swift's `SetupBasicsDetail`), the sign-in's toast rule (SignInModalView.swift's
// `postsSignedInToast`) and the preview's spec (OnboardingSystem+SwiftUI.swift's `previewSpec`).

typealias SetupBasicsDetail = TwinSetupBasicsDetail
typealias SignInModalView = TwinSignInModal

extension OnboardingSystem {
  /// The app on the right, as the page shows it: the twin's (`twinPreviewSpec`).
  var previewSpec: SetupPreviewSpec { twinPreviewSpec }
}
