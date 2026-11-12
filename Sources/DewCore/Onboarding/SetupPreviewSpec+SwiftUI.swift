import SwiftUI

// SwiftUI's side of SetupPreviewSpec (SetupPreviewSpec.swift): kept apart so the AppKit twin
// compiles the spec without SwiftUI. The twin declares its own colour under this name.

/// A colour the preview's spec carries (the page's accent, Magic's tint): SwiftUI's.
public typealias SetupPreviewColor = Color
