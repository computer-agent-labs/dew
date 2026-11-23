#if !DEW_E2E
import SwiftUI

// In-view instrumentation the harness defines (Sources/DewApp/Testing), as nothing in a build without it.
extension View {
  /// `E2EScreenshotsAppearActive`: captures show the window active.
  func e2eAppearsActive() -> some View { self }
}
#endif
