#if DEW_HARNESS_BUNDLE
@testable import Dew
#endif
import AppKit
import DewCore

// Names that suites and scenes use (UIReportsTests, UIScenarios), on the twin's views (the AppKit app's before the Dew
// names): the values, read and set where the twin keeps them.

/// The update card's switches and sizes the UI scenarios use (WhatsNewModalView.swift's `WhatsNewModalView.opensOnEarlier`,
/// `notesHeight`): the twin's `TwinWhatsNew`'s.
@MainActor
enum WhatsNewModalView {
  static var opensOnEarlier: Bool {
    get { TwinWhatsNew.opensOnEarlier }
    set { TwinWhatsNew.opensOnEarlier = newValue }
  }
  static var notesHeight: CGFloat { TwinWhatsNew.notesHeight }
}

/// Where the send sheet looks for crash reports (ReportModalViews.swift's `ReportSheetView.crashDirectories`; E2E points
/// it at a made-up folder): the twin's `TwinReportSheet.crashDirectories`.
@MainActor
enum ReportSheetView {
  static var crashDirectories: [URL] {
    get { TwinReportSheet.crashDirectories }
    set { TwinReportSheet.crashDirectories = newValue }
  }
}
