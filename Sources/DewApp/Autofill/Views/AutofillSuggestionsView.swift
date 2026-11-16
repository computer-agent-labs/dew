import AppKit
import DewCore
import SwiftUI

extension AutofillSystem {
  /// Put over a tab's page view (same frame, top-left aligned): the saved addresses under the focused address field.
  func suggestionsOverlay(tabID: UUID) -> some View {
    AutofillSuggestionsOverlay(system: self, tabID: tabID)
  }
}

/// Positions `AutofillListView` under the field, as `CredentialsSuggestionsOverlay` does for logins (CSS px →
/// points: × devicePixelRatio / backing scale, so page zoom is honoured).
struct AutofillSuggestionsOverlay: View {
  let system: AutofillSystem
  let tabID: UUID
  @State private var listHeight: CGFloat = 0

  var body: some View {
    GeometryReader { geometry in
      if let suggestion = system.controller.suggestions[tabID], suggestion.visible, system.controller.isActive,
         let pageRect = suggestion.pageRect {
        let scale = CGFloat(suggestion.devicePixelRatio) / max(system.passwords?.backingScale() ?? 2, 1)
        let left = min(max(pageRect.minX * scale, 0), max(geometry.size.width - 300, 0))
        let bottom = min(pageRect.maxY * scale, geometry.size.height - 40)
        AutofillListView(system: system, tabID: tabID, suggestion: suggestion)
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
          .position(x: left + 150, y: bottom + min(listHeight, 300) / 2 + 2)
          .transition(.opacity)
      }
    }
    .allowsHitTesting(system.controller.suggestions[tabID]?.visible == true)
  }
}

/// The passwords' suggestion list (`CredentialsListView`: accent glass, ⏎ on the highlighted row) for addresses: each
/// entry's value for the focused field ("Jane Appleseed" in a name field, "12 Main St" in a street one) over a line of
/// the rest, then "Manage addresses…". Hovering highlights; clicking fills the whole form.
struct AutofillListView: View {
  let system: AutofillSystem
  let tabID: UUID
  let suggestion: AutofillController.Suggestion
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var scrollHeight: CGFloat = 0

  private var inkScheme: ColorScheme {
    guard LiquidGlass.isAvailable, let dark = NSAppearance(named: .darkAqua) else { return .dark }
    return theme.accent.preferredColorScheme(for: dark)
  }

  var body: some View {
    VStack(spacing: 6) {
      ScrollViewReader { scroller in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(Array(suggestion.addresses.enumerated()), id: \.element.id) { index, address in
              let value = AutofillController.value(of: address, for: suggestion.field)
              let rest = [address.label, address.summary].filter { !$0.isEmpty && $0 != value }.joined(separator: " · ")
              row(index: index, icon: "house.fill", title: value, subtitle: rest.isEmpty ? address.title : rest)
                .id(index)
            }
            // Brand and last four only; the number is read after Touch ID, to fill.
            ForEach(Array(suggestion.cards.enumerated()), id: \.element.id) { index, card in
              row(index: index, icon: "creditcard.fill", title: card.displayName, subtitle: card.summary.isEmpty ? "Fill with Touch ID" : card.summary)
                .id(index)
            }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrollHeight = $0 }
        }
        .frame(maxHeight: min(scrollHeight, 200))
        .onChange(of: suggestion.selectedIndex) { _, index in
          guard index >= 0, index < suggestion.entryCount else { return }
          scroller.scrollTo(index)
        }
      }
      Divider()
      row(index: suggestion.entryCount, icon: "ellipsis.circle.fill", title: suggestion.kind == .card ? "Manage cards…" : "Manage addresses…",
          subtitle: "In Settings")
    }
    .environment(\.colorScheme, inkScheme)
    .padding(8)
    .background {
      if LiquidGlass.isAvailable {
        PanelGlass(cornerRadius: CredentialsListView.cornerRadius, fill: theme.accent)
      } else {
        OnboardingGlassPanel(overrideBackground: theme.accent)
      }
    }
    .smoothCornerRadius(CredentialsListView.cornerRadius)
    .environment(\.colorScheme, .dark)
    .frame(maxWidth: 300)
    .glassPanelShadow(else: .low)
    // Pointer action: none — keeps the suggestions up
    .onHover { hovering in if hovering { system.controller.cancelHide(tabID) } }
  }

  private func row(index: Int, icon: String, title: String, subtitle: String) -> some View {
    let selected = suggestion.selectedIndex == index
    return Button {
      // The person's click: not `dew ui click` (an agent mustn't fill what it can then read).
      guard AutofillSystem.isPersonEvent(NSApp.currentEvent) else { return }
      system.controller.selectRow(tabID: tabID, index: index)
    } label: {
      HStack(alignment: .center, spacing: 7) {
        IconGlyph(icon: .symbol(icon), color: .primary.opacity(0.8), font: .system(size: 13), size: 16)
        VStack(alignment: .leading, spacing: 2) {
          Text(title).fontWeight(.medium).lineLimit(1).foregroundColor(.primary)
          Text(subtitle).font(.subheadline).lineLimit(1).foregroundColor(.secondary)
        }
        Spacer(minLength: 0)
        if selected {
          KeycapView(token: "return", highlighted: true, size: 20, style: .text)
        }
      }
      .padding(.vertical, 10)
      .padding(.horizontal, 12)
      .background(UltraDarkSurface().opacity(selected ? 1 : 0))
      .smoothCornerRadius(CredentialsListView.rowCornerRadius)
      .contentShape(Rectangle())
    }
    .buttonStyle(.dewPlain)
    // A press keeps the list alive through the field's blur.
    // Pointer action: none — keeps the suggestions up while pressed
    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in system.controller.cancelHide(tabID) })
    // Pointer action: none — highlights the suggestion
    .onHover { hovering in if hovering { system.controller.highlight(tabID: tabID, index: index) } }
  }
}

/// `.saveAddress` ("Save password?"'s sibling): "Save address?" / "Update address?" with the address the page sent, and
/// "Save address" / "Not now". A prompt whose page is gone (the tab closed) shows nothing and closes.
struct SaveAddressModalView: View {
  let system: AutofillSystem?
  let tabID: UUID

  var body: some View {
    if let system, let pending = system.controller.pendingSaves[tabID] {
      let verb = pending.isUpdate ? "Update" : "Save"
      ModalDialogView(
        title: "\(verb) address?",
        icon: .symbol("house.fill"),
        text: pending.isUpdate ? "Update your saved address with what you entered?" : "Save this address to fill it in next time?",
        buttons: [
          ModalButton(title: "\(verb) address", style: .mainAction) {
            system.confirmSave(tabID: tabID)
            system.env?.modals.dismiss()
          },
          ModalButton(title: "Not now", style: .cancelAction) {
            system.dismissSave(tabID: tabID)
            system.env?.modals.dismiss()
          },
        ]) {
          // Verbatim: an email isn't turned into a link.
          VStack(spacing: 2) {
            ForEach(Array(Self.lines(pending.address).enumerated()), id: \.offset) { _, line in
              Text(verbatim: line).lineLimit(2)
            }
          }
          .font(.callout)
          .foregroundColor(.secondary)
          .multilineTextAlignment(.center)
          .frame(maxWidth: .infinity)
        }
    } else {
      Color.clear.frame(height: 1).onAppear { system?.env?.modals.dismiss() }
    }
  }

  /// The address as it's written on an envelope (name, company, street lines, "City, Region Postcode", country), then
  /// phone and email.
  static func lines(_ address: SavedAddress) -> [String] {
    let a = address.trimmed
    let place = [[a.city, a.region].filter { !$0.isEmpty }.joined(separator: ", "), a.postcode].filter { !$0.isEmpty }.joined(separator: " ")
    return ([a.fullName, a.company] + a.streetLines + [place, a.country, a.phone, a.email]).filter { !$0.isEmpty }
  }
}
