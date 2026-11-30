#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Names that suites and scenes use (UIReportsTests, UIScenarios), on the app's views: the values, read and set where
// the app keeps them.

/// The update card's switches and sizes the UI scenarios use (WhatsNewModalView.swift's `WhatsNewModalView.opensOnEarlier`,
/// `notesHeight`): the app's `WhatsNew`'s.
@MainActor
enum WhatsNewModalView {
  static var opensOnEarlier: Bool {
    get { WhatsNew.opensOnEarlier }
    set { WhatsNew.opensOnEarlier = newValue }
  }
  static var notesHeight: CGFloat { WhatsNew.notesHeight }
}

/// Where the send sheet looks for crash reports (ReportModalViews.swift's `ReportSheetView.crashDirectories`; E2E points
/// it at a made-up folder): the app's `ReportSheet.crashDirectories`.
@MainActor
enum ReportSheetView {
  static var crashDirectories: [URL] {
    get { ReportSheet.crashDirectories }
    set { ReportSheet.crashDirectories = newValue }
  }
}
