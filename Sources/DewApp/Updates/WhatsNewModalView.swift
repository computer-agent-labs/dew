import DewCore
import SwiftUI

/// "What's new in 0.0.4": one line per change, grouped by version when several updates are shown at once (the app
/// skipped some). Shown once after an update (`AppDelegate.presentWhatsNewIfNeeded`) and from What's New… in the app
/// menu.
struct WhatsNewModalView: View {
  let releases: [WhatsNewHistory.Release]
  let onDismiss: () -> Void

  private var title: String {
    releases.first.map { "What's new in \($0.version)" } ?? "What's new"
  }

  private var buttons: [ContentModalButton] {
    [ContentModalButton(title: "Got it", role: .mainAction, action: onDismiss)]
  }

  var body: some View {
    ContentModalCard(title: title, icon: .icon("sparkles"), buttons: buttons) {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          ForEach(releases, id: \.build) { release in
            VStack(alignment: .leading, spacing: 6) {
              if releases.count > 1 {
                Text(release.version).font(.body.weight(.semibold))
              }
              ForEach(Array(release.notes.enumerated()), id: \.offset) { _, note in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                  Text("•").foregroundStyle(.secondary)
                  Text(note).fixedSize(horizontal: false, vertical: true)
                }
              }
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: 320)
      .fixedSize(horizontal: false, vertical: true)
    }
    .modalKeyHandling(buttons + [ContentModalButton(title: "Close", role: .cancelAction, action: onDismiss)])
    .accessibilityIdentifier("modal.whatsNew")
  }
}
