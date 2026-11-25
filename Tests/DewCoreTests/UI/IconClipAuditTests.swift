import AppKit
import SwiftUI
import XCTest
@testable import DewCore

/// Sweep of every place the app draws an icon under a clip (`folder.badge.minus` was cut in the command bar).
///
/// Each site is described twice, as it was (`before`, the port) and as it is now (`after`): font, box and
/// the nearest clip. Every icon that can reach the site is rendered off-screen and its pixels outside the clip are
/// counted (`GlyphClipAudit`). Where the site's icon view lives in DewCore, the real view is rendered too and its ink
/// compared with the `after` model (so the model can't drift from the code).
///
/// Opt-in (it renders tens of thousands of glyphs): `TEST_RUNNER_DEW_ICON_AUDIT_DIR=/tmp/icon-clip-audit` writes
/// `report.md` and before/after PNGs there; `TEST_RUNNER_DEW_ICON_AUDIT_FULL=1` also runs every SF Symbol on this Mac
/// through the workspace-icon sites.
@MainActor
final class IconClipAuditTests: XCTestCase {
  private typealias A = GlyphClipAudit

  private struct Site {
    var id: String
    var title: String
    var location: String
    var icons: [String]
    var iconSet: String
    var before: (String) -> A.Config
    var after: (String) -> A.Config
    /// The real icon view (DewCore) with the site's parameters, when it has one.
    var real: ((String) -> AnyView)?
    var note: String = ""
    /// Always rendered as before/after PNGs (besides the three worst).
    var featured: [String] = []
    /// The slot the real view is proposed in the app (it is centred there), when its layout depends on it.
    var realSlot: CGSize?
  }

  private struct Result {
    var site: Site
    var before: [A.Measurement]
    var after: [A.Measurement]
    var realMismatches: [String]
  }

  func testIconClipAuditReport() throws {
    guard let dir = ProcessInfo.processInfo.environment["DEW_ICON_AUDIT_DIR"] else {
      throw XCTSkip("set DEW_ICON_AUDIT_DIR (TEST_RUNNER_DEW_ICON_AUDIT_DIR) to run the icon clip audit")
    }
    let full = ProcessInfo.processInfo.environment["DEW_ICON_AUDIT_FULL"] == "1"
    let out = URL(fileURLWithPath: dir)
    let sites = makeSites(full: full)
    var results: [Result] = []
    for site in sites {
      var before: [A.Measurement] = []
      var after: [A.Measurement] = []
      var mismatches: [String] = []
      for icon in site.icons {
        if let m = A.measure(icon, config: site.before(icon)) { before.append(m) }
        let afterConfig = site.after(icon)
        guard let m = A.measure(icon, config: afterConfig) else { continue }
        after.append(m)
        if let real = site.real {
          // In the slot, the model's box is centred like the real view.
          let slot = site.realSlot ?? m.box
          let model = m.ink.offsetBy(dx: (slot.width - m.box.width) / 2, dy: (slot.height - m.box.height) / 2)
          if let ink = realInk(real(icon), box: slot, style: afterConfig.style), !same(ink, model) {
            mismatches.append("\(icon) real \(fmt(ink)) vs model \(fmt(model))")
          }
        }
      }
      results.append(Result(site: site, before: before, after: after, realMismatches: mismatches))
      writePNGs(for: site, before: before, out: out)
    }
    let keycaps = cheatSheetKeycapWidths()
    try (report(results, full: full) + keycapReport(keycaps)).write(to: out.appendingPathComponent("report.md"), atomically: true,
                                                                    encoding: .utf8)
    for result in results {
      XCTAssertEqual(result.after.filter(\.clipped).map(\.icon), [], "\(result.site.id): icons still clipped")
      XCTAssertEqual(result.realMismatches, [], "\(result.site.id): the real view differs from the model")
    }
  }

  // MARK: Sites

  private func makeSites(full: Bool) -> [Site] {
    let registry = registryIcons()
    let literals = A.sourceLiteralIcons()
    let emoji = A.workspaceEmoji(every: full ? 4 : 12)
    let workspaceCurated = SymbolCatalog.all + emoji + A.letterIcons
    let workspace = full ? Array(Set(workspaceCurated + A.allSystemSymbols())).sorted() : workspaceCurated
    let workspaceSet = full ? "workspace icons: every SF Symbol on this Mac (the icon picker), picker emoji, letters"
      : "workspace icons: icon picker (`SymbolCatalog`), picker emoji, letters"
    let commandIcons = Array(Set(registry + workspaceCurated + ["doc.on.doc", "safari", "globe"])).sorted()
    let commandWorkspace = full ? Array(Set(commandIcons + workspace)).sorted() : commandIcons
    let allLiterals = Array(Set(literals + registry)).sorted()

    func natural(_ size: CGFloat, _ weight: Font.Weight = .regular) -> A.Style { A.Style(pointSize: size, weight: weight) }
    func boxClip(_ kind: A.ClipKind = .rect) -> (CGSize) -> A.Clip { { A.Clip.box($0, kind) } }
    func cfg(_ style: A.Style, _ w: CGFloat?, _ h: CGFloat? = nil, clip: ((CGSize) -> A.Clip)? = nil) -> A.Config {
      A.Config(style: style, box: w.map { CGSize(width: $0, height: h ?? $0) }, clip: clip)
    }
    func glyph(_ icon: String) -> IconSpec { icon.hasPrefix(A.customPrefix) ? .custom(String(icon.dropFirst(A.customPrefix.count))) : .symbol(icon) }
    func wsIcon(_ icon: String) -> WorkspaceIcon { .symbolOrEmoji(icon) }
    /// ModalOptionRow's glyph size (`ModalSearchList.swift`, old rule).
    func optionRowSize(_ icon: String) -> CGFloat {
      // The raw icon string (a workspace's "a" is `.symbol("a")`, drawn as `a.circle.fill` at 16 pt).
      guard icon.contains("circle.fill") else { return 16 }
      let chars = Array(icon)
      return chars.count > 1 && chars[1] == "." ? 27 : 20
    }

    let topBar = ["sidebar.left", "magnifyingglass", "target", "circle.circle", "custom:dew.sparkle", "sidebar.right", "globe",
                  "arrow.down.circle", "chevron.left", "chevron.right", "checkmark", "pip.exit",
                  "rectangle.righthalf.inset.fill.arrow.right"]
    let tabActions = ["ellipsis", "checkmark", "speaker.slash.fill", "speaker.wave.2.fill", "arrowtriangle.right.fill",
                      "arrow.left", "lock.fill", "lock.open.fill", "lock", "lock.open", "pip", "pip.exit", "xmark.square.fill",
                      "square", "highlighter"]
    let browserFallbacks = ["safari.fill", "line.3.crossed.swirl.circle.fill", "flame.fill", "a.square.fill", "o.circle.fill",
                            "bolt.fill", "v.circle.fill", "e.circle.fill", "f.circle.fill"]
    let gridTiles = ["☀️", "🌙", "💻", "🔮", "sum", "key.icloud.fill", "shield.checkerboard", "magnifyingglass", "star.fill",
                     "safari"] + browserFallbacks

    let topBarCfg = topBarConfig()
    let tabActionCfg = tabActionConfig()
    let overflowCfg = overflowConfig()

    return [
      // Command bar
      Site(id: "command-row", title: "Command bar row icon", location: "CommandBar/LazySearchRowViews.swift:45",
           icons: commandWorkspace, iconSet: "registry rows + workspace rows + ⌘ secondary icons",
           before: { _ in cfg(natural(16), 20, 17, clip: boxClip()) },
           after: { icon in
             // Symbols fitted into 20 × 17 (template); emoji and custom symbols keep their 16 pt size.
             let fitted = !icon.hasPrefix(A.customPrefix) && !IconTextKind.isSingleEmoji(icon)
             return cfg(A.Style(pointSize: 16, fitted: fitted), 20, 17)
           },
           real: { AnyView(CommandRowIcon(icon: glyph($0))) },
           note: "IconGlyph clipped to 20 × 17, then the row's `smoothCornerRadius(0)`; symbols drawn at 16 pt instead of fitted",
           featured: ["folder.badge.minus", "plus.rectangle.on.folder"]),
      Site(id: "command-row-subtitle", title: "Command bar row subtitle icon", location: "CommandBar/LazySearchRowViews.swift:63",
           icons: Array(Set(workspace + ["speaker.slash.fill", "speaker.wave.2.fill"])).sorted(), iconSet: workspaceSet + ", mute state",
           before: { _ in cfg(natural(12), 16, clip: boxClip()) }, after: { _ in cfg(natural(12), 16) },
           real: { AnyView(IconGlyph(icon: glyph($0), color: .secondary, font: .system(size: 12, weight: .regular), size: 16)) }),
      Site(id: "command-header", title: "Command bar header icon", location: "CommandBar/LazySearchView.swift:72",
           icons: commandIcons, iconSet: "registry rows (highlighted row's icon), filter icons",
           before: { _ in cfg(natural(18, .medium), 20, clip: boxClip(.rounded(3))) }, after: { _ in cfg(natural(18, .medium), 20) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 18).weight(.medium), size: 20, imageCornerRadius: 3)) },
           note: "IconGlyph rect + `smoothCornerRadius(3)` for every icon; now r3 for images only",
           featured: ["folder.badge.minus"]),
      Site(id: "modal-header-done", title: "List modal header, chosen row's icon", location: "Modals/Design/ModalSearchList.swift:165",
           icons: allLiterals, iconSet: "every icon literal in Sources + registry",
           before: { _ in cfg(natural(20, .medium), 20, clip: boxClip()) }, after: { _ in cfg(natural(20, .medium), 20) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 20).weight(.medium), size: 20)) }),
      Site(id: "modal-option-row", title: "List modal row icon", location: "Modals/Design/ModalSearchList.swift:355",
           icons: Array(Set(allLiterals + workspace)).sorted(), iconSet: "every icon literal + " + workspaceSet,
           before: { cfg(natural(optionRowSize($0)), 30, clip: boxClip()) }, after: { cfg(natural(optionRowSize($0)), 30) },
           real: { icon in AnyView(IconGlyph(icon: glyph(icon), font: .system(size: optionRowSize(icon), weight: .regular), size: 30)) },
           note: "16 pt, 20 pt for `…circle.fill`, 27 pt for letter circles"),
      Site(id: "modal-hint", title: "List modal hint pill", location: "Modals/Design/ModalSearchList.swift:422",
           icons: ["💡", "🔒"], iconSet: "hint emoji",
           before: { _ in cfg(natural(24), 30, clip: boxClip()) }, after: { _ in cfg(natural(24), 30) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 24), size: 30)) }),
      // Modals
      Site(id: "dialog", title: "Dialog icon", location: "Modals/Design/ModalDialogView.swift:104",
           icons: allLiterals, iconSet: "every icon literal in Sources + registry",
           before: { _ in cfg(natural(30, .semibold), 30, clip: boxClip()) }, after: { _ in cfg(natural(30, .semibold), 30) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 30, weight: .semibold), size: 30)) }),
      Site(id: "dialog-wide", title: "Dialog icon (wide dialogs)", location: "Modals/Design/ModalDialogView.swift:104",
           icons: allLiterals, iconSet: "every icon literal in Sources + registry",
           before: { _ in cfg(natural(35, .bold), 40, clip: boxClip()) }, after: { _ in cfg(natural(35, .bold), 40) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 35).bold(), size: 40)) }),
      Site(id: "action-button", title: "Modal action button icon", location: "Modals/Design/ModalActionButton.swift:48",
           icons: ["puzzlepiece.extension.fill", "envelope.open.fill", "lock.fill", "tornado"], iconSet: "button icons",
           before: { _ in cfg(natural(12), 15, clip: boxClip()) }, after: { _ in cfg(natural(12), 15) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 12), size: 15)) }),
      Site(id: "shortcut-remap", title: "Shortcut remapping row icon", location: "Modals/Screens/ShortcutsRemappingView.swift:176",
           icons: Array(Set(registry + ["exclamationmark.triangle.fill"])).sorted(), iconSet: "registry rows",
           before: { _ in cfg(natural(14, .medium), 16, clip: boxClip()) }, after: { _ in cfg(natural(14, .medium), 16) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 14, weight: .medium), size: 16)) }),
      Site(id: "grid-tile", title: "Preference / onboarding / import grid tile", location: "Modals/Screens/PreferenceComponents.swift:146",
           icons: gridTiles, iconSet: "colour schemes, engines, browser fallbacks",
           before: { _ in cfg(natural(28), 28, clip: boxClip(.rounded(3))) },
           after: { _ in A.Config(style: natural(28), box: nil) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 28), size: nil, imageCornerRadius: 3)) },
           note: "now glyphs at their own size, only images 28 × 28 r3"),
      Site(id: "save-password", title: "Save password prompt key", location: "Passwords/Views/SavePasswordViews.swift:84",
           icons: ["key.fill"], iconSet: "literal",
           before: { _ in cfg(natural(20), 18, clip: boxClip()) }, after: { _ in cfg(natural(20), 18) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 20), size: 18)) }),
      Site(id: "credentials", title: "Credential suggestion row icon", location: "Passwords/Views/CredentialsSuggestionsView.swift:88",
           icons: ["key.fill", "ellipsis.circle.fill", "square.and.arrow.down"], iconSet: "literals",
           before: { _ in cfg(natural(13), 16, clip: boxClip()) }, after: { _ in cfg(natural(13), 16) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 13), size: 16)) }),
      Site(id: "import-passwords", title: "Import passwords source icon", location: "Passwords/Views/ImportPasswordsView.swift:75",
           icons: ["line.3.crossed.swirl.circle.fill", "apple.logo", "ellipsis"], iconSet: "Chrome fallback, literals",
           before: { _ in cfg(natural(20), 23, clip: boxClip()) },
           after: { _ in cfg(natural(20), 23, clip: { A.Clip.centered(CGSize(width: 35, height: 35), in: $0, .rounded(7)) }) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 20), size: 23)) }),
      Site(id: "website-data-workspace", title: "Website data: workspace icon", location: "Modals/Screens/WebsiteDataManagerView.swift:90",
           icons: workspace + ["globe"], iconSet: workspaceSet,
           before: { _ in cfg(natural(13), 18, clip: boxClip()) }, after: { _ in cfg(natural(13), 18) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 13), size: 18)) }),
      Site(id: "archived-workspace", title: "Archived workspace card icon", location: "Modals/Screens/ArchivedWorkspacesModalView.swift:129",
           icons: workspace, iconSet: workspaceSet,
           before: { _ in cfg(natural(15, .medium), 18, clip: boxClip()) }, after: { _ in cfg(natural(15, .medium), 18) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 15, weight: .medium), size: 18)) }),
      Site(id: "archived-page", title: "Archived workspace page favicon fallback", location: "Modals/Screens/ArchivedWorkspacesModalView.swift:216",
           icons: ["globe"], iconSet: "fallback",
           before: { _ in cfg(natural(13), 15, clip: boxClip(.rounded(3.2))) }, after: { _ in cfg(natural(13), 15) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 13), size: 15, imageCornerRadius: 3.2)) }),
      Site(id: "site-prefs", title: "Site preferences favicon fallback", location: "Modals/Screens/SitePreferencesViews.swift:43, :214",
           icons: ["globe"], iconSet: "fallback",
           before: { _ in cfg(natural(13), 15, clip: boxClip()) }, after: { _ in cfg(natural(13), 15) },
           real: { AnyView(IconGlyph(icon: glyph($0), size: 15)) }),
      Site(id: "spinner", title: "Spinner modal emoji", location: "Modals/Views/SpinnerModalView.swift:18",
           icons: ["☁️", "⏬", "🫧", "🔓"], iconSet: "spinner reasons",
           before: { _ in cfg(natural(50, .bold), 55, clip: boxClip()) }, after: { _ in cfg(natural(50, .bold), 55) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 50).bold(), size: 55)) }),
      Site(id: "onboarding", title: "Onboarding page emoji (large)", location: "Onboarding/OnboardingViews.swift:43",
           icons: ["✨", "😎", "🪄", "🧡", "🎉"], iconSet: "onboarding pages",
           before: { _ in cfg(natural(55, .semibold), 65, clip: boxClip()) }, after: { _ in cfg(natural(55, .semibold), 65) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 55, weight: .semibold), size: 65)) }),
      Site(id: "onboarding-small", title: "Onboarding page emoji", location: "Onboarding/OnboardingViews.swift:43",
           icons: ["✨", "😎", "🪄", "🧡", "🎉"], iconSet: "onboarding pages",
           before: { _ in cfg(natural(36, .semibold), 45, clip: boxClip()) }, after: { _ in cfg(natural(36, .semibold), 45) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 36, weight: .semibold), size: 45)) }),
      Site(id: "sync-browser", title: "Import: browser icon fallback", location: "Import/Views/SyncBrowserViews.swift:105",
           icons: browserFallbacks, iconSet: "browser fallbacks",
           before: { _ in cfg(natural(28), 32, clip: boxClip()) }, after: { _ in cfg(natural(28), 32) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 28), size: 32)) }),
      Site(id: "prefs-category", title: "Preferences category icon", location: "Modals/Screens/PreferencesModalView.swift:39",
           icons: ["paintpalette", "globe", "keyboard", "person.circle", "arrow.clockwise.icloud", "testtube.2", "link",
                   "custom:dew.sparkle.filled", "key.fill"], iconSet: "categories",
           before: { _ in A.Config(style: natural(21, .medium), box: nil, clip: boxClip()) },
           after: { _ in A.Config(style: natural(21, .medium), box: nil) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(size: 21, weight: .medium), size: nil)) }),
      Site(id: "prefs-row", title: "Preference toggle / picker row icon", location: "Modals/Screens/PreferenceComponents.swift:38, :78",
           icons: allLiterals.filter { !$0.hasPrefix(A.customPrefix) }, iconSet: "every icon literal in Sources + registry",
           before: { _ in A.Config(style: natural(13), box: nil, clip: boxClip()) }, after: { _ in A.Config(style: natural(13), box: nil) },
           real: { AnyView(IconGlyph(icon: glyph($0), size: nil)) }),
      Site(id: "extensions-section", title: "Extensions manager section icon", location: "Extensions/Views/ExtensionsManagerView.swift:295",
           icons: workspace + ["key.fill", "shield.checkerboard", "star.fill", "circle.slash", "paperclip"], iconSet: workspaceSet,
           before: { _ in A.Config(style: natural(17), box: nil, clip: boxClip()) }, after: { _ in A.Config(style: natural(17), box: nil) },
           real: { AnyView(IconGlyph(icon: glyph($0), font: .system(.title2), size: nil)) }),
      Site(id: "rename-page", title: "Rename page favicon fallback", location: "Modals/Views/RenameTabModalView.swift:41",
           icons: ["safari"], iconSet: "fallback",
           before: { _ in cfg(natural(13), 25, clip: boxClip()) }, after: { _ in cfg(natural(13), 25) },
           real: { AnyView(IconGlyph(icon: glyph($0), size: 25)) }),
      Site(id: "extension-default-fallback", title: "Extension default chooser: fallback glyph", location: "Modals/Design/ModalSearchList.swift:355 (ExtensionDefaultsFlows)",
           icons: ["puzzlepiece.extension.fill"], iconSet: "image fallback",
           before: { _ in cfg(natural(23), 30, clip: boxClip(.circle)) }, after: { _ in cfg(natural(23), 30) },
           real: { _ in AnyView(IconGlyph(icon: .image(URL(fileURLWithPath: "/nonexistent/icon.png"), fallback: "puzzlepiece.extension.fill"),
                                           font: .system(size: 23), size: 30, applyCircleMask: true)) },
           note: "the circle mask now applies to loaded images only"),
      // Sidebar / top bar
      Site(id: "workspace-tile", title: "Workspace tile", location: "Sidebar/Rows/WorkspaceViews.swift:42",
           icons: workspace, iconSet: workspaceSet,
           before: { _ in A.Config(style: natural(18, .medium), box: nil, clip: boxClip()) },
           after: { icon in
             // Symbols wider than 38 pt are fitted to 32 pt of ink (`maxGlyphWidth` 38).
             let tile: (CGSize) -> A.Clip = { A.Clip.centered(CGSize(width: 38, height: 38), in: $0) }
             let size = A.naturalSize(icon, style: natural(18, .medium))
             guard !IconTextKind.isSingleEmoji(icon), size.width > 38 else { return A.Config(style: natural(18, .medium), box: nil, clip: tile) }
             return A.Config(style: A.Style(pointSize: 18, weight: .medium, fitted: true),
                             box: CGSize(width: 38 - WorkspaceIconGlyph.fittedWidthInset, height: 38), clip: tile)
           },
           real: { AnyView(WorkspaceIconGlyph(icon: wsIcon($0), font: .system(size: 18).weight(.medium), size: 24,
                                              ignoreSizeForIcons: true, imageCornerRadius: 5, maxGlyphWidth: 38)) },
           note: "`smoothCornerRadius(0)` on the glyph's own box; after: no clip, the 38 × 38 tile as the bound (symbols wider than 38 pt fitted to 32)",
           realSlot: CGSize(width: 38, height: 38)),
      Site(id: "workspace-header", title: "Workspace Settings popover icon button (was the workspace header's)",
           location: "Sidebar/Rows/WorkspaceViews.swift:230",
           icons: workspace, iconSet: workspaceSet,
           before: { _ in A.Config(style: natural(20), box: nil, clip: boxClip(.rounded(5))) },
           after: { icon in
             // Symbols wider than 33 pt are fitted to 27 pt of ink (`maxGlyphWidth` 33); the button no longer clips
             // (`clipsLabel: false`).
             let size = A.naturalSize(icon, style: natural(20))
             guard !IconTextKind.isSingleEmoji(icon), size.width > 33 else { return A.Config(style: natural(20), box: nil) }
             return A.Config(style: A.Style(pointSize: 20, fitted: true), box: CGSize(width: 33 - WorkspaceIconGlyph.fittedWidthInset, height: 35))
           },
           real: { AnyView(WorkspaceIconGlyph(icon: wsIcon($0), font: .system(size: 20), size: 25, ignoreSizeForIcons: true,
                                              imageCornerRadius: 5, maxGlyphWidth: 33)) },
           note: "r5 on the glyph's own box, then the button's r10; after: no clip (the button rounds only its background), symbols wider than 33 pt fitted to 27 pt so they stay in the 35 pt button",
           realSlot: CGSize(width: 35, height: 35)),
      Site(id: "workspace-title", title: "Workspace title section icon (above the first page)", location: "Sidebar/Rows/WorkspaceViews.swift:164",
           icons: workspace, iconSet: workspaceSet,
           before: { _ in A.Config(style: natural(14), box: nil) },
           after: { icon in
             // Symbols wider than 24 pt are fitted to 18 pt of ink (`maxGlyphWidth` 24); the rest keep their natural
             // width in the 18 pt high slot. The button doesn't clip (`clipsLabel: false`).
             let size = A.naturalSize(icon, style: natural(14))
             guard !IconTextKind.isSingleEmoji(icon), size.width > 24 else { return A.Config(style: natural(14), box: nil) }
             return A.Config(style: A.Style(pointSize: 14, fitted: true), box: CGSize(width: 24 - WorkspaceIconGlyph.fittedWidthInset, height: 18))
           },
           real: { AnyView(WorkspaceIconGlyph(icon: wsIcon($0), font: .system(size: 14), size: 18, ignoreSizeForIcons: true,
                                              imageCornerRadius: 4, maxGlyphWidth: 24)) },
           note: "new (2026-09-29): the workspace title section moved to the sidebar footer, back above the first page on 10-01 (same icon); no clip, symbols wider than 24 pt fitted to 18 pt",
           realSlot: CGSize(width: 24, height: 18)),
      Site(id: "breadcrumb", title: "Title-bar workspace breadcrumb", location: "TopBar/TopBarView.swift:327",
           icons: workspace, iconSet: workspaceSet,
           before: { _ in A.Config(style: natural(13, .medium), box: nil, clip: boxClip(.rounded(4))) },
           after: { _ in cfg(natural(13, .medium), 20) },
           real: { AnyView(WorkspaceIconGlyph(icon: wsIcon($0), font: .body.weight(.medium), size: 20, imageCornerRadius: 4)) },
           note: "r4 on the glyph's own box; after: a 20 pt box, r4 for images only"),
      Site(id: "top-bar-button", title: "Top bar buttons, hovered (×1.2 inside the r5 clip)", location: "DewCore/DesignSystem/ButtonStyles.swift:48 (TopBarButtonStyle)",
           icons: topBar, iconSet: "top bar, find bar, popup action bar",
           before: { _ in topBarCfg }, after: { _ in topBarCfg },
           note: "kept: clip ≤ 35 × 28, r5, with the hover scale inside it; the popup bar's labels are 25 × 30 frames, modelled as their glyph"),
      Site(id: "tab-row-action", title: "Page row action buttons", location: "DewCore/DesignSystem/ButtonStyles.swift:403 (tabActionStyle .icon)",
           icons: tabActions, iconSet: "row actions: ⋯, select box, caret, lock, mute, pip…",
           before: { _ in tabActionCfg }, after: { _ in tabActionCfg },
           note: "kept: r6 clip, 25 wide × the 26 pt row"),
      Site(id: "extension-overflow", title: "Extension overflow ⋮", location: "Extensions/Views/ExtensionTitleRowViews.swift:119",
           icons: ["ellipsis"], iconSet: "literal",
           before: { _ in overflowCfg }, after: { _ in overflowCfg },
           note: "kept: `.tabIcon` r6, max 25 wide, `.fixedSize()`; the glyph is rotated −90° (modelled unrotated against the rotated clip)"),
    ]
  }

  /// `TopBarButtonStyle`: label + 5 padding, at most 35 wide, 28 tall, hover ×1.2 inside the r5 clip.
  private func topBarConfig() -> A.Config {
    A.Config(style: A.Style(pointSize: Metrics.topBarSymbolSize), box: nil, innerScale: 1.2, clip: { box in
      A.Clip.centered(CGSize(width: min(Metrics.topBarButtonMaxWidth, box.width + 10), height: Metrics.topBarButtonHeight), in: box,
                      .rounded(5))
    })
  }

  /// `tabActionStyle(.icon)`: 13 pt bold, 25 wide, the row's 26 pt height, r6.
  private func tabActionConfig() -> A.Config {
    A.Config(style: A.Style(pointSize: 13, weight: .bold), box: nil, clip: { box in
      A.Clip.centered(CGSize(width: 25, height: 26), in: box, .rounded(Metrics.tabActionCornerRadius))
    })
  }

  /// Rotated −90°: the clip is `min(w + 12, 25)` wide by `h + 12` tall around the unrotated glyph, i.e. `h + 12` wide by
  /// `min(w + 12, 25)` tall around the drawn (rotated) one.
  private func overflowConfig() -> A.Config {
    A.Config(style: A.Style(pointSize: 13, weight: .bold), box: nil, clip: { box in
      A.Clip.centered(CGSize(width: box.height + 12, height: min(box.width + 12, 25)), in: box, .rounded(Metrics.tabActionCornerRadius))
    })
  }

  // MARK: Icon sets

  /// Every command row's icon and subtitle icon (symbols, custom symbols) from the registry.
  private func registryIcons() -> [String] {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    var icons = Set<String>()
    func add(_ spec: IconSpec?) {
      switch spec {
      case .symbol(let s)?: if A.isSymbolOrEmoji(s) { icons.insert(s) }
      case .custom(let s)?: icons.insert(A.customPrefix + s)
      case .favicon(_, let f)?, .image(_, let f)?: if A.isSymbolOrEmoji(f) { icons.insert(f) }
      default: break
      }
    }
    for command in env.paletteCommands() {
      add(command.row.icon)
      add(command.row.subtitleIcon)
    }
    return icons.sorted()
  }

  // MARK: Keycaps

  /// Every command's shortcut as the cheat sheet draws it (popped-out 20 pt keycaps in a row), its width and the
  /// column it must fit (92 pt, 110 with Split Screen on, the only way shift combos show). The column sits against the
  /// scroll view's trailing edge, which clips.
  private func cheatSheetKeycapWidths() -> [(keys: [String], width: CGFloat, column: CGFloat)] {
    let env = CommandEnvironment(context: PreviewCommandContext.sample(), settingsPersistence: InMemorySettingsPersistence())
    var seen = Set<[String]>()
    var out: [(keys: [String], width: CGFloat, column: CGFloat)] = []
    for command in env.paletteCommands() {
      let keys = command.shortcutStrings
      guard !keys.isEmpty, seen.insert(keys).inserted else { continue }
      let row = HStack(spacing: 0) {
        ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
          KeycapView(token: key, poppedOut: true, size: 20, style: key == "shift" ? .secondary : .plain, filled: true)
        }
      }
      var size = CGSize.zero
      ImageRenderer(content: row.environment(Palette(setting: .light))).render { s, _ in size = s }
      out.append((keys, size.width, keys.contains("shift") ? 110 : 92))
    }
    return out.sorted { $0.width - $0.column > $1.width - $1.column }
  }

  private func keycapReport(_ widths: [(keys: [String], width: CGFloat, column: CGFloat)]) -> String {
    let over = widths.filter { $0.width > $0.column + 0.5 }
    var lines = ["", "## Cheat sheet keycaps (`Modals/Screens/CommandCheatSheetView.swift:131`)", ""]
    lines.append("\(widths.count) distinct shortcuts. Before: \(over.count) wider than their fixed column (92 pt, 110 with Split Screen), whose trailing edge is the scroll view's, which cut the rest. After: the column is at least 92 / 110 and grows to the keycaps' width (`.fixedSize()` + `minWidth`), so nothing is cut:")
    lines.append("")
    for w in over { lines.append("- `\(w.keys.joined(separator: " "))`: \(String(format: "%.1f", w.width)) pt in \(Int(w.column))") }
    if over.isEmpty, let widest = widths.first {
      lines.append("- none (widest: `\(widest.keys.joined(separator: " "))`, \(String(format: "%.1f", widest.width)) pt in \(Int(widest.column)))")
    }
    lines.append("")
    return lines.joined(separator: "\n")
  }

  // MARK: Real views

  private func realInk(_ view: AnyView, box: CGSize, style: A.Style) -> CGRect? {
    let margin = A.margin(for: style)
    let content = view.foregroundStyle(Color.black).frame(width: box.width, height: box.height).padding(margin)
    guard let image = A.render(content, size: CGSize(width: box.width + 2 * margin, height: box.height + 2 * margin)) else { return nil }
    return A.inkBounds(image)?.offsetBy(dx: -margin, dy: -margin)
  }

  private func same(_ a: CGRect, _ b: CGRect) -> Bool {
    abs(a.minX - b.minX) <= 0.5 && abs(a.maxX - b.maxX) <= 0.5 && abs(a.minY - b.minY) <= 0.5 && abs(a.maxY - b.maxY) <= 0.5
  }

  // MARK: PNGs

  /// Before / after renders of the site's worst icons (most pixels lost before), 6×, the box outlined in red and the
  /// clip in blue.
  private func writePNGs(for site: Site, before: [A.Measurement], out: URL) {
    let clipped = before.filter(\.clipped)
    let worst = clipped.sorted { $0.lostPixels > $1.lostPixels }.prefix(3)
    let featured = clipped.filter { site.featured.contains($0.icon) && !worst.map(\.icon).contains($0.icon) }
    for m in featured + worst {
      let b = site.before(m.icon)
      let a = site.after(m.icon)
      let strip = HStack(spacing: 24) {
        panel("before", icon: m.icon, config: b, clipped: true, real: nil)
        panel("after", icon: m.icon, config: a, clipped: true, real: site.real?(m.icon))
      }
      .padding(12)
      .background(Color(white: 0.93))
      guard let image = A.cgImage(strip) else { continue }
      let name = m.icon.hasPrefix(A.customPrefix) ? String(m.icon.dropFirst(A.customPrefix.count)) : m.icon
      A.writePNG(image, to: out.appendingPathComponent("png/\(site.id)-\(sanitized(name)).png"))
    }
  }

  private func panel(_ label: String, icon: String, config: A.Config, clipped: Bool, real: AnyView?) -> some View {
    let box = A.boxSize(icon, config: config)
    let clip = config.clip?(box)
    let canvas = max(box.width, box.height, clip?.rect.width ?? 0, clip?.rect.height ?? 0) + 16
    return VStack(spacing: 4) {
      ZStack {
        Group {
          if let real {
            real
          } else {
            A.glyph(icon, style: config.style)
          }
        }
        .foregroundStyle(Color.black)
        .frame(width: box.width, height: box.height, alignment: config.alignment)
        .scaleEffect(config.innerScale)
        .applyIf(clip != nil) { view in
          view.clipShape(ClipShape(clip: clip!, box: box))
        }
        .background {
          // What the clip cuts, faint.
          if real == nil, clip != nil {
            A.glyph(icon, style: config.style).foregroundStyle(Color.red.opacity(0.25))
              .frame(width: box.width, height: box.height, alignment: config.alignment)
              .scaleEffect(config.innerScale)
          }
        }
        Rectangle().stroke(Color.red.opacity(0.6), lineWidth: 0.25).frame(width: box.width, height: box.height)
        if let clip {
          ClipShape(clip: clip, box: box).stroke(Color.blue.opacity(0.5), lineWidth: 0.25).frame(width: box.width, height: box.height)
        }
      }
      .frame(width: canvas, height: canvas)
      Text(label).font(.system(size: 5)).foregroundStyle(Color.secondary)
    }
  }

  /// A clip as a shape in the box's frame (it may extend past it).
  private struct ClipShape: Shape {
    let clip: A.Clip
    let box: CGSize
    func path(in rect: CGRect) -> Path { clip.path }
  }

  private func sanitized(_ s: String) -> String {
    let scalars = s.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) || $0 == "." ? String($0) : String(format: "u%04X", $0.value) }
    return scalars.joined()
  }

  // MARK: Report

  private func fmt(_ r: CGRect) -> String {
    String(format: "(%.1f, %.1f, %.1f × %.1f)", r.minX, r.minY, r.width, r.height)
  }

  private func report(_ results: [Result], full: Bool) -> String {
    var lines: [String] = []
    let total = results.reduce(0) { $0 + $1.before.count }
    let clippedBefore = results.reduce(0) { $0 + $1.before.filter(\.clipped).count }
    let clippedAfter = results.reduce(0) { $0 + $1.after.filter(\.clipped).count }
    lines.append("# Icon clip audit")
    lines.append("")
    lines.append("Generated by `IconClipAuditTests.testIconClipAuditReport` (off-screen `ImageRenderer`, 2×). \(full ? "Full run: every SF Symbol on this Mac through the workspace-icon sites." : "Curated run: the icon picker's symbols for workspace-icon sites.")")
    lines.append("")
    lines.append("A glyph is **clipped** when at least 2 of its pixels (alpha ≥ \(A.inkAlpha)) fall outside the site's clip and the ink reaches ≥ 0.5 pt past it. *Before* is the site as first ported, *after* is this branch. Where the icon view is in DewCore, the real view is also rendered and its ink compared with the *after* model (column \"real = model\").")
    lines.append("")
    lines.append("Totals: \(results.count) sites, \(total) site × icon pairs; clipped before: **\(clippedBefore)**, after: **\(clippedAfter)**.")
    lines.append("")
    lines.append("| Site | Location | Icons | Before | Clipped before | After | Clipped after | Real = model |")
    lines.append("|---|---|---|---|---|---|---|---|")
    for r in results {
      let sample = r.site.icons.first ?? ""
      let bConfig = r.site.before(sample)
      let aConfig = r.site.after(sample)
      let bClip = r.before.first?.clip?.label ?? (bConfig.clip == nil ? "none" : "own box")
      let aClip = r.after.first?.clip?.label ?? "none"
      let real = r.site.real == nil ? "–" : (r.realMismatches.isEmpty ? "yes" : "**\(r.realMismatches.count) differ**")
      lines.append("| \(r.site.title) | `\(r.site.location)` | \(r.site.icons.count) (\(r.site.iconSet)) | \(bConfig.description); clip \(bClip) | **\(r.before.filter(\.clipped).count)** | \(aConfig.description); clip \(aClip) | **\(r.after.filter(\.clipped).count)** | \(real) |")
    }
    lines.append("")
    lines.append("## Clipped icons per site (before), worst first")
    for r in results {
      let clipped = r.before.filter(\.clipped).sorted { $0.overflow > $1.overflow }
      lines.append("")
      lines.append("### \(r.site.title) — `\(r.site.location)`")
      if !r.site.note.isEmpty { lines.append("") ; lines.append(r.site.note) }
      lines.append("")
      if clipped.isEmpty {
        lines.append("Nothing clipped.")
      } else {
        lines.append("\(clipped.count) of \(r.before.count) clipped. Worst (overflow past the clip, pixels lost at 2×):")
        lines.append("")
        for m in clipped.prefix(25) {
          lines.append("- `\(m.icon)`: \(String(format: "%.1f", m.overflow)) pt, \(m.lostPixels) px (ink \(fmt(m.ink)) in \(A.Style.number(m.box.width)) × \(A.Style.number(m.box.height)))")
        }
        if clipped.count > 25 {
          let rest = clipped.dropFirst(25).prefix(200).map { "`\($0.icon)`" }.joined(separator: ", ")
          lines.append("- … and \(clipped.count - 25) more: \(rest)\(clipped.count > 225 ? ", …" : "")")
        }
      }
      let after = r.after.filter(\.clipped)
      if !after.isEmpty {
        lines.append("")
        lines.append("Still clipped after: " + after.map { "`\($0.icon)` \(String(format: "%.1f", $0.overflow)) pt" }.joined(separator: ", "))
      }
      if !r.realMismatches.isEmpty {
        lines.append("")
        lines.append("Real view differs from the model: " + r.realMismatches.prefix(10).joined(separator: "; "))
      }
    }
    lines.append("")
    return lines.joined(separator: "\n")
  }
}
