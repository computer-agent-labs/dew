import AppKit
import DewCore
import SwiftUI

/// Old `WelcomeWindow` → `MultiStepModalView`: wallpaper fading in from black, then the glass panel springs in with the
/// progress dots / back arrow, the page icon, the brand font 28 title, 20 pt subtitle, the page content and the onboarding
/// buttons (180 pt, 260 pt with Skip). The last page hides the panel and completes.
struct OnboardingView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let system: OnboardingSystem

  @State private var backgroundVisible: Bool
  @State private var showPanel: Bool
  @State private var hoveringBack = false

  init(system: OnboardingSystem) {
    self.system = system
    _backgroundVisible = State(initialValue: system.skipsIntro)
    _showPanel = State(initialValue: system.skipsIntro)
  }

  private var model: OnboardingModel { system.model }
  private var page: OnboardingPage { model.page }
  private var showingPanel: Bool { showPanel && !model.isLastPage }
  private static let pageSwitchDuration = 0.5

  var body: some View {
    ZStack {
      if showingPanel {
        OnboardingGlassPanel()
          .compositingGroup()
          .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: UnitPoint(x: 0.5, y: 0.8))))
          .glassSpecular(cornerRadius: 16, showShadow: true)
          .layoutPriority(-1)
          .overlay(alignment: .top) { progressBar }
      }

      VStack(spacing: 20) {
        if !model.isLastPage {
          if !page.largeStyle { Spacer(minLength: 30) }

          IconGlyph(icon: .symbol(page.icon), font: .system(size: page.largeStyle ? 55 : 36, weight: .semibold), size: page.largeStyle ? 65 : 45)

          VStack(spacing: 4) {
            Text(page.title)
              .font(DewFont.display(28, weight: .bold))
              .foregroundColor(.primary)
            if !page.subtitle.isEmpty {
              Text(page.subtitle)
                .font(.system(size: 20))
                .multilineTextAlignment(.center)
                .foregroundColor(.secondary.opacity(0.6))
            }
          }
          .padding(.bottom, 5)

          if !page.largeStyle {
            pageContent
              .id(page)
              .transition(.asymmetric(
                insertion: .opacity.animation(.easeInOut(duration: Self.pageSwitchDuration).delay(Self.pageSwitchDuration)),
                removal: .opacity.animation(.easeInOut(duration: Self.pageSwitchDuration))))
            Spacer(minLength: 0)
          }

          VStack(alignment: .center, spacing: 5) {
            OnboardingButton(title: model.nextText, main: true, disabled: !model.enableNavigation) {
              Task { await model.next() }
            }
            if page.skippable {
              OnboardingButton(title: page.skipText(defaultBrowserName: system.defaultBrowserName, dewIsDefault: system.dewIsDefault),
                               main: false, disabled: !model.enableNavigation) {
                model.skip()
              }
            }
          }
          .frame(width: page.skippable ? 260 : 180, alignment: .center)
          .opacity(model.enableNavigation ? 1 : 0)
        }
      }
      .opacity(showPanel ? 1 : 0)
      .padding(.vertical, 20)
      .frame(maxWidth: 750, maxHeight: 700, alignment: page.largeStyle ? .center : .top)
      .padding(.horizontal, 50)
    }
    .padding(100)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(background)
    .animationWrapper(showingPanel ? .spring(response: 1, dampingFraction: 0.7).delay(1) : .easeInOut(duration: 0.5).delay(0.5), value: showingPanel)
    .animationWrapper(.easeInOut(duration: Self.pageSwitchDuration), value: model.enableNavigation)
    .animationWrapper(.easeInOut(duration: Self.pageSwitchDuration), value: model.index)
    .onChange(of: model.index) { _, _ in system.pageDidChange() }
    .onChange(of: system.wallpaperColors) { _, colors in palette?.apply(wallpaper: colors) }
    .onAppear {
      palette?.showsWallpaper = true
      palette?.apply(wallpaper: system.wallpaperColors)
    }
    .onDisappear { palette?.showsWallpaper = false }
    .task {
      if system.skipsIntro { return }
      if system.wallpaper == nil { await system.loadWallpaper() }
      // Old: the photo fades in from black (0.8 s, then 1 s), then the panel appears.
      try? await Task.sleep(nanoseconds: system.wallpaper == nil ? 200_000_000 : 800_000_000)
      withAppAnimation(.easeIn(duration: 1)) { backgroundVisible = true }
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      showPanel = true
    }
  }

  // MARK: Pieces

  private var background: some View {
    ZStack {
      if let image = system.wallpaper {
        Color.clear
          .overlay(Image(decorative: image, scale: 1).resizable().scaledToFill())
          .clipped()
      } else {
        LinearGradient(colors: [Color(white: 0.05), Color(white: 0.16)], startPoint: .top, endPoint: .bottom)
      }
      Color.black.opacity(backgroundVisible ? 0 : 1)
    }
    .ignoresSafeArea()
  }

  private var progressBar: some View {
    HStack(spacing: 10) {
      Button { model.previous() } label: {
        Image(systemName: "arrow.left")
          .font(.system(size: 24).weight(.bold))
          .foregroundColor(theme.accent)
      }
      .buttonStyle(.plain)
      .scaleEffect(hoveringBack ? 1.08 : 1)
      .compositingGroup()
      .cmdHover { hoveringBack = $0 }
      .opacity(model.showsBackButton ? 1 : 0)
      .disabled(!model.showsBackButton)
      .frame(maxWidth: .infinity, alignment: .trailing)

      ZStack(alignment: .topLeading) {
        HStack(spacing: 7) {
          ForEach(0..<model.pages.count, id: \.self) { _ in
            Circle().fill(Color.primary).opacity(0.5).frame(width: 8, height: 8)
          }
        }
        RoundedRectangle(cornerRadius: 20)
          .fill(theme.accent)
          .frame(width: model.progressWidth(), height: 8, alignment: .leading)
      }

      Color.clear.frame(maxWidth: .infinity, maxHeight: 1)
    }
    .padding(20)
  }

  @ViewBuilder private var pageContent: some View {
    switch page {
    case .account:
      OnboardingAccountView(system: system)
    case .colorScheme:
      OnboardingColorSchemeView(system: system)
    case .preferences:
      CustomizePreferencesView(env: system.env, showsTheme: false)
        .frame(maxWidth: 650)
    case .migrate:
      if let importer = system.importer, let flow = system.importFlow {
        MigrateBrowserView(importer: importer, flow: flow, onSkip: { model.skip() })
          .onAppear { model.enableNavigation = false }
      }
    case .defaultBrowser, .done:
      EmptyView()
    }
  }
}

/// Old `ColorSchemeView`: the four themes (2 columns, help popovers) and "Shuffle background", 320 pt wide.
struct OnboardingColorSchemeView: View {
  let system: OnboardingSystem
  @State private var revision = 0

  var body: some View {
    let context = system.env.context
    VStack {
      LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 150), alignment: .top), count: 2), alignment: .center, spacing: 10) {
        ForEach(ColorSchemeSetting.allCases, id: \.self) { setting in
          PrefGridTile(icon: .symbol(setting.icon), title: setting.title, help: setting.subtitle,
                       selected: { _ = revision; return context.colorScheme == setting }()) {
            system.env.context.colorScheme = setting
            revision += 1
          }
        }
      }
      .padding(1)

      Button("Shuffle background") { system.shuffleWallpaper() }
        .buttonStyle(.simple(Color.secondary.opacity(0.7)))
    }
    .frame(maxWidth: 320)
  }
}

/// Old `NavigationButton` `.onboardingMain` (accent fill, background-coloured 15 pt semibold, ⏎) and
/// `.onboardingSecondary` (clear → background@20 % on hover, accent text, Esc); radius 7, opacity 0.85 → 1 on hover.
struct OnboardingButton: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let title: String
  let main: Bool
  var disabled = false
  let action: () -> Void
  @State private var hovered = false

  var body: some View {
    Button(action: action) {
      Text(title)
        .font(.system(size: 15))
        .fontWeight(main ? .semibold : .medium)
        .foregroundColor(main ? theme.background : theme.accent)
        .lineLimit(1)
        .padding(10)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .background(main ? theme.accent : theme.background.opacity(hovered ? 0.2 : 0))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .opacity(hovered ? 1 : 0.85)
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .keyboardShortcut(main ? .defaultAction : .cancelAction)
    .cmdHover { hovered = $0 }
  }
}

/// Old `OldGlassPanel` (within window): background gradient 60 % → 90 % (× 0.6 with Magic), a saturated full-screen-UI
/// material, and the specular glass gradient at 33 %.
struct OnboardingGlassPanel: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  /// Old `overrideBackground` (the credentials list uses the accent).
  var overrideBackground: Color?

  var body: some View {
    let background = overrideBackground ?? theme.background
    ZStack {
      LinearGradient(colors: [background.opacity(0.6), background.opacity(0.9)], startPoint: .bottom, endPoint: .top)
        .opacity(theme.isMagic ? 0.6 : 1)
      OnboardingVisualEffect()
        .saturation(1.8)
      OnboardingGlass.gradient.opacity(0.33)
    }
  }
}

enum OnboardingGlass {
  /// Old `GlassPanel.glassGradient`.
  static let gradient = LinearGradient(
    stops: [
      .init(color: .white.opacity(0.3), location: 0),
      .init(color: .white.opacity(0.01), location: 0.4),
      .init(color: .white.opacity(0.01), location: 0.6),
      .init(color: .white.opacity(0.1), location: 1),
    ],
    startPoint: UnitPoint(x: 0.1, y: 0),
    endPoint: UnitPoint(x: 0.25, y: 1.25))
}

private struct OnboardingVisualEffect: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = .fullScreenUI
    view.blendingMode = .withinWindow
    view.state = .active
    return view
  }

  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

extension View {
  /// Old `glassSpecular`: continuous corners, a 1.4 pt specular ring and a soft shadow.
  func glassSpecular(cornerRadius: CGFloat, showShadow: Bool) -> some View {
    self
      .smoothCornerRadius(cornerRadius)
      .overlay(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
          .strokeBorder(OnboardingGlass.gradient, lineWidth: 1.4)
          .allowsHitTesting(false))
      .shadow(color: .black.opacity(showShadow ? 0.1 : 0), radius: 4, x: 0, y: 2)
  }
}

/// The optional first page: who's signed in, or the Dew logo; signing in (from the page's "Sign in") moves on.
struct OnboardingAccountView: View {
  @Environment(Palette.self) private var palette: Palette?
  let system: OnboardingSystem

  var body: some View {
    let account = system.env.backend?.account
    VStack(spacing: 12) {
      if let account, account.isSignedIn, let profile = account.profile {
        AccountAvatar(profile: profile, size: 60)
        Text("Signed in as \(profile.email)").foregroundColor(.secondary)
      } else {
        DewImage.symbol(.dewLogoFill).font(.system(size: 54)).foregroundColor(CommandTheme(palette).accent)
      }
    }
    .onChange(of: account?.isSignedIn ?? false) { _, signedIn in
      if signedIn, system.model.page == .account { system.model.skip() }
    }
  }
}
