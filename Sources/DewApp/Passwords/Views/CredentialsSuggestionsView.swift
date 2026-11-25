import AppKit
import DewCore
import SwiftUI

extension PasswordsSystem {
  /// Put over a tab's page view (same frame, top-left aligned): the suggestions list under the focused login field.
  func suggestionsOverlay(tabID: UUID) -> some View {
    CredentialsSuggestionsOverlay(system: self, tabID: tabID)
  }
}

/// Positions `CredentialsListView` under the field (old `.position(x: left + 150, y: bottom + height / 2)`), converting
/// the script's CSS pixels to points (× devicePixelRatio / backing scale, so page zoom is honoured).
struct CredentialsSuggestionsOverlay: View {
  let system: PasswordsSystem
  let tabID: UUID
  @State private var listHeight: CGFloat = 0

  var body: some View {
    if let suggestion = system.controller.suggestions[tabID], suggestion.visible, system.controller.isActive,
       let pageRect = suggestion.pageRect {
      GeometryReader { geometry in
        let scale = CGFloat(suggestion.devicePixelRatio) / max(system.backingScale(), 1)
        let left = min(max(pageRect.minX * scale, 0), max(geometry.size.width - 300, 0))
        let bottom = min(pageRect.maxY * scale, geometry.size.height - 40)
        CredentialsListView(system: system, tabID: tabID, suggestion: suggestion)
          .e2eFrame("passwords.suggestions")
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
          .position(x: left + 150, y: bottom + min(listHeight, 300) / 2 + 2)
      }
      .transition(.opacity)
    }
  }
}

/// Old `CredentialsListView`: accent glass panel (dark), the page's logins ("from host"), "More Passwords", and until
/// passwords were imported "From Safari, Chrome…"; the highlighted row shows ⏎. Hovering highlights; clicking fills. On a
/// one-time-code field, only the site's logins that have a code ("One-time code from host"); a pick fills the code.
struct CredentialsListView: View {
  let system: PasswordsSystem
  let tabID: UUID
  let suggestion: PasswordsController.Suggestion
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  @State private var scrollHeight: CGFloat = 0

  /// A list modal's 14 pt; its rows sit 8 pt in, so theirs is concentric (14 − 8). They were both the old 8.
  static let cornerRadius: CGFloat = 14
  static let rowCornerRadius: CGFloat = cornerRadius - 8

  /// The rows' ink on the accent panel (its glass and accent as they are): from macOS 26 light on a dark accent, dark on
  /// a light one, the glass being nearly opaque there (white text on the dark appearance's light mandarin, or a light
  /// Magic accent, was about 1.6:1). Before macOS 26 the accent is only a tint over dark vibrancy: light text.
  private var inkScheme: ColorScheme {
    guard LiquidGlass.isAvailable, let dark = NSAppearance(named: .darkAqua) else { return .dark }
    return theme.accent.preferredColorScheme(for: dark)
  }

  var body: some View {
    VStack(spacing: 6) {
      ScrollViewReader { scroller in
        ScrollView {
          LazyVStack(spacing: 0) {
            ForEach(Array(suggestion.credentials.enumerated()), id: \.element.id) { index, credential in
              row(index: index, icon: suggestion.isCode ? "lock.rotation" : "key.fill",
                  title: credential.username.isEmpty ? "(no username)" : credential.username,
                  subtitle: suggestion.isCode ? "One-time code from \(credential.prettyHostWithLabel)" : "from \(credential.prettyHostWithLabel)")
                .id(index)
            }
            // A code field lists the logins with a code, and nothing else.
            if !suggestion.isCode {
              row(index: suggestion.credentials.count, icon: "ellipsis.circle.fill", title: "More Passwords", subtitle: "from other websites")
                .id(suggestion.credentials.count)
            }
          }
          .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { scrollHeight = $0 }
        }
        .frame(maxHeight: min(scrollHeight, 200))
        .onChange(of: suggestion.selectedIndex) { _, index in
          guard index >= 0, index <= suggestion.credentials.count else { return }
          scroller.scrollTo(index)
        }
      }

      if suggestion.showsImportRow {
        Divider()
        row(index: suggestion.credentials.count + 1, icon: "square.and.arrow.down", title: "From Safari, Chrome…",
            subtitle: "Import passwords from other browsers")
      }
    }
    .environment(\.colorScheme, inkScheme)
    .padding(8)
    .background {
      if LiquidGlass.isAvailable {
        PanelGlass(cornerRadius: Self.cornerRadius, fill: theme.accent)
      } else {
        OnboardingGlassPanel(overrideBackground: theme.accent)
      }
    }
    .smoothCornerRadius(Self.cornerRadius)
    .environment(\.colorScheme, .dark)
    .frame(maxWidth: 300)
    .glassPanelShadow(else: .low)
    // Pointer action: none — keeps the suggestions up
    .onHover { hovering in if hovering { system.controller.cancelHide(tabID) } }
  }

  private func row(index: Int, icon: String, title: String, subtitle: String) -> some View {
    let selected = suggestion.selectedIndex == index
    return Button {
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
    // A press keeps the list alive through the field's blur (clicks can arrive without a prior hover).
    // Pointer action: none — keeps the suggestions up while pressed
    .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in system.controller.cancelHide(tabID) })
    // Pointer action: none — highlights the suggestion
    .onHover { hovering in if hovering { system.controller.highlight(tabID: tabID, index: index) } }
  }
}

/// Old `UltraDarkView` (`Surface(.ultraDark)`): black 10 % luminosity + #DADADA 92 % colour burn.
struct UltraDarkSurface: View {
  var body: some View {
    ZStack {
      Color.black.opacity(0.1).blendMode(.luminosity)
      Color(red: 0xDA / 255, green: 0xDA / 255, blue: 0xDA / 255).opacity(0.92).blendMode(.colorBurn)
    }
  }
}
