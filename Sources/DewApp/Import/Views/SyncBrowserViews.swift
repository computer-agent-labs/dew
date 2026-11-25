import AppKit
import DewCore
import SwiftUI

/// `.syncBrowserView`: the in-app migration modal, matching Setup's calm single-column glass design, step header,
/// typography, browser rows, profile picker, grouped item well, callouts, and "All moved in" summary.
struct SyncBrowserModalView: View {
  @Environment(Palette.self) private var palette: Palette?
  private var theme: CommandTheme { CommandTheme(palette) }
  let importer: ImportSystem
  let flow: ImportFlow

  /// The 18 pt of the app's other sheets (Settings, the dialogs).
  static let cornerRadius: CGFloat = 18
  /// Consistent sheet height across every step so the modal never grows or shrinks; tall lists scroll inside.
  static let preferredHeight: CGFloat = 568
  /// In a short window the card stops this far above the window's bottom (the scrollable area gives way first).
  static let bottomClearance: CGFloat = 24

  var height: CGFloat = Self.preferredHeight

  var body: some View {
    VStack(spacing: 0) {
      MigrateBrowserView(importer: importer, flow: flow)
    }
    .padding(.horizontal, 28)
    .padding(.top, 20)
    .padding(.bottom, 18)
    .frame(height: height)
    .background {
      if LiquidGlass.isAvailable {
        PanelGlass(cornerRadius: Self.cornerRadius, rimInset: 1)
          .overlay {
            if SetupGlassLook.neutral { SetupNeutralFrost(cornerRadius: Self.cornerRadius) }
          }
      } else {
        theme.background
      }
    }
    .panelOverlay(showShadow: false, showOverlay: true, cornerRadius: Self.cornerRadius)
    .e2eFrame("import.sheet")
    .padding(.bottom, Self.bottomClearance)
    .onDisappear { importer.importViewDidClose(flow) }
  }
}

/// Multi-step in-app browser migration flow:
/// Pick browser → [Pick your profiles (when 2+)] → What comes over → All moved in.
struct MigrateBrowserView: View {
  let importer: ImportSystem
  @Bindable var flow: ImportFlow
  /// Onboarding: "Maybe later" skips the step. Nil in the modal ("Cancel" closes it).
  var onSkip: (() -> Void)?

  private struct ModalScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var contentHeight: CGFloat = 0
    var visibleHeight: CGFloat = 0
  }

  @State private var showsAllBrowsers = false
  @State private var isBack = false
  @State private var continueToken: UUID?
  @State private var profileScroll = ModalScrollMetrics()
  @State private var itemsScroll = ModalScrollMetrics()

  /// Rows shown before "More browsers" (fills the consistent sheet height cleanly alongside "More browsers").
  private static let shownBeforeMore = 4

  private var stepCount: Int { flow.showsProfiles ? 4 : 3 }

  private var stepNumber: Int {
    switch flow.stage {
    case .chooseBrowser: return 1
    case .profiles: return 2
    case .confirm, .importing: return flow.showsProfiles ? 3 : 2
    case .finished: return stepCount
    }
  }

  private var showsBack: Bool {
    switch flow.stage {
    case .chooseBrowser, .importing, .finished: return false
    case .profiles, .confirm: return true
    }
  }

  private var stageTitle: String {
    switch flow.stage {
    case .chooseBrowser:
      if let single = flow.presetTypes?.first, flow.presetTypes?.count == 1 {
        return "Import \(single.title.lowercased())"
      }
      return "Bring it all over"
    case .profiles:
      return "Pick your profiles"
    case .confirm, .importing:
      if flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess {
        return "Allow access"
      }
      return "What comes over"
    case .finished:
      return "All moved in"
    }
  }

  private var stageKey: String {
    switch flow.stage {
    case .chooseBrowser: return "pick"
    case .profiles: return "profiles"
    case .confirm, .importing: return "what"
    case .finished: return "done"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      headerRow

      SetupTitle(title: stageTitle, subtitle: "")
        .padding(.top, 14)
        .e2eFrame("import.title")

      Group {
        switch flow.stage {
        case .chooseBrowser:
          chooserContent
        case .profiles:
          profilesContent
        case .confirm, .importing:
          whatComesOverContent
        case .finished:
          allMovedInContent
        }
      }
      .padding(.top, 14)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .layoutPriority(-1)
      .id(stageKey)
      .transition(.asymmetric(
        insertion: .opacity.combined(with: .offset(x: isBack ? -10 : 10)),
        removal: .opacity
      ))

      footerActions
        .padding(.top, 14)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .animationWrapper(.easeInOut(duration: 0.22), value: stageKey)
    .overlay {
      Color.clear.e2eFrame("import.stage.\(stageKey)").allowsHitTesting(false)
    }
  }

  // MARK: Header

  private var headerRow: some View {
    HStack(spacing: 10) {
      SetupStepHeader(step: stepNumber, count: stepCount, canGoBack: !busy, showsBack: showsBack, idPrefix: "import") {
        isBack = true
        importer.goBack(flow)
      }
      Spacer(minLength: 8)
      if flow.stage != .chooseBrowser, let browser = flow.browser {
        browserPill(browser)
      }
    }
  }

  /// Subtle right-aligned browser context badge on steps 2–4 (no preview pane in the modal).
  private func browserPill(_ browser: ImportBrowser) -> some View {
    var profileNote: String? = nil
    if flow.stage != .profiles, flow.showsProfiles {
      let included = flow.includedProfiles.count
      let total = flow.profiles.count
      profileNote = included == total ? "\(total) profiles" : "\(included) of \(total) profiles"
    }
    return HStack(spacing: 6) {
      SetupAppIcon(image: importer.iconImage(for: browser), size: 18, fallback: browser.iconFallback)
      Text(verbatim: browser.displayName)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.primary)
        .lineLimit(1)
      if let profileNote {
        Text(verbatim: "· \(profileNote)")
          .font(.system(size: 11.5).monospacedDigit())
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    }
    .padding(.leading, 5)
    .padding(.trailing, 9)
    .frame(height: 26)
    .background {
      Capsule().fill(Color.primary.opacity(0.055))
        .overlay { Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5) }
    }
    .e2eFrame("import.browserPill")
  }

  // MARK: Step 1 — Pick browser

  private var orderedSources: [ImportBrowserOption] { SetupImport.sources(flow) }

  private var showsSigmaOS: Bool { importer.isLegacySigmaOSAvailable && flow.presetTypes == nil }

  private var chooserContent: some View {
    let sources = orderedSources
    let showsSigma = showsSigmaOS
    let totalRows = sources.count + (showsSigma ? 1 : 0)
    return VStack(alignment: .leading, spacing: 0) {
      if totalRows == 0 {
        emptyBrowsersView
      } else if showsAllBrowsers || totalRows <= Self.shownBeforeMore + 1 {
        let contentHeight = CGFloat(totalRows) * 56 + CGFloat(max(0, totalRows - 1)) * 10 + 2
        ScrollView(.vertical) {
          VStack(spacing: 10) {
            ForEach(sources) { browserRow($0) }
            if showsSigma { dewRow }
          }
          .padding(1)
          .e2eFrame("import.list.rows")
        }
        .scrollIndicators(totalRows > Self.shownBeforeMore + 1 ? .visible : .automatic)
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: min(contentHeight, 58), maxHeight: contentHeight)
        .layoutPriority(-1)
        .e2eFrame("import.list")
      } else {
        let collapsedRows = Self.shownBeforeMore + 1
        let collapsedHeight = CGFloat(collapsedRows) * 56 + CGFloat(collapsedRows - 1) * 10 + 2
        let visibleSources = Array(sources.prefix(Self.shownBeforeMore))
        let hiddenSources = Array(sources.dropFirst(Self.shownBeforeMore))
        ScrollView(.vertical) {
          VStack(spacing: 10) {
            ForEach(visibleSources) { browserRow($0) }
            moreBrowsersRow(rest: hiddenSources, includesSigmaOS: showsSigma)
          }
          .padding(1)
          .e2eFrame("import.list.rows")
        }
        .scrollIndicators(.automatic)
        .scrollBounceBehavior(.basedOnSize)
        .frame(minHeight: min(collapsedHeight, 58), maxHeight: collapsedHeight)
        .layoutPriority(-1)
        .e2eFrame("import.list")
      }
      Spacer(minLength: 0).layoutPriority(-2)
    }
  }

  private var emptyBrowsersView: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("No supported browsers found")
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(.primary)
      Text("Install a supported browser on this Mac to bring over your tabs, bookmarks, passwords, and history.")
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineSpacing(2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(14)
    .background { SetupListWell() }
    .e2eFrame("import.empty")
  }

  private func browserRow(_ option: ImportBrowserOption) -> some View {
    let selected = flow.browser == option.browser
    return Button {
      continueToken = nil
      importer.chooseBrowser(option.browser, in: flow)
    } label: {
      SetupChoiceRow(selected: selected, title: option.browser.displayName, detail: SetupImport.detail(option)) {
        SetupAppIcon(image: importer.iconImage(for: option.browser), size: 32, fallback: option.browser.iconFallback)
      } trailing: {
        SetupRadio(on: selected)
      }
      .opacity(option.hasData ? 1 : 0.6)
    }
    .buttonStyle(SignInPressStyle())
    .accessibilityAddTraits(selected ? .isSelected : [])
    .e2eFrame("import.row.\(option.browser.rawValue)")
  }

  private var dewRow: some View {
    Button {
      importer.importLegacy()
    } label: {
      SetupChoiceRow(title: "SigmaOS", detail: "Workspaces, locked pages and bookmarks") {
        SetupAppIcon(image: importer.legacySigmaOSIconImage(), size: 32, fallback: "sum")
      } trailing: {
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 18)
      }
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("import.row.sigmaos")
  }

  private func moreBrowsersRow(rest: [ImportBrowserOption], includesSigmaOS: Bool) -> some View {
    var names = rest.map(\.browser.displayName)
    if includesSigmaOS { names.append("SigmaOS") }
    var clusterImages = rest.prefix(3).map { importer.iconImage(for: $0.browser) }
    if clusterImages.count < 3, includesSigmaOS { clusterImages.append(importer.legacySigmaOSIconImage()) }
    return Button {
      withAppAnimation(.easeInOut(duration: 0.22)) { showsAllBrowsers = true }
    } label: {
      SetupChoiceRow(title: "More browsers", detail: Self.moreCaption(names)) {
        SetupIconCluster(images: clusterImages)
      } trailing: {
        Image(systemName: "chevron.right")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
          .frame(width: 18)
      }
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("import.moreBrowsers")
  }

  /// "Zen, Brave, Firefox and 4 more": as many names as fit the row's line.
  private static func moreCaption(_ names: [String]) -> String {
    for shown in stride(from: min(4, names.count), through: 1, by: -1) {
      let rest = names.count - shown
      let caption = names.prefix(shown).joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
      if caption.count <= 38 { return caption }
    }
    return "\(names.count) more"
  }

  // MARK: Step 2 — Pick your profiles

  private static let profileRowHeight: CGFloat = 42

  private var profilesContent: some View {
    let profiles = flow.profiles
    let totalHeight = CGFloat(profiles.count) * Self.profileRowHeight
    let rows = LazyVStack(spacing: 0) {
      ForEach(Array(profiles.enumerated()), id: \.element.id) { index, profile in
        profileRow(profile, last: index == profiles.count - 1)
      }
    }
    return VStack(alignment: .leading, spacing: 0) {
      ScrollView(.vertical) {
        rows.scrollTargetLayout()
      }
      .scrollIndicators(.hidden)
      .scrollBounceBehavior(.basedOnSize)
      .scrollTargetBehavior(.viewAligned)
      .onScrollGeometryChange(for: ModalScrollMetrics.self) { geo in
        ModalScrollMetrics(offset: geo.contentOffset.y + geo.contentInsets.top,
                           contentHeight: geo.contentSize.height,
                           visibleHeight: geo.containerSize.height)
      } action: { _, value in
        profileScroll = value
      }
      .frame(minHeight: min(totalHeight, Self.profileRowHeight), maxHeight: totalHeight)
      .overlay(alignment: .trailing) {
        modalScrollIndicator(metrics: profileScroll)
      }
      .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
      .background { SetupListWell() }
      .layoutPriority(-1)
      .e2eFrame("import.profiles")

      Spacer(minLength: 0).layoutPriority(-2)
    }
  }

  /// Always-visible subtle capsule thumb whenever a list overflows its available height.
  @ViewBuilder
  private func modalScrollIndicator(metrics: ModalScrollMetrics) -> some View {
    if metrics.contentHeight > metrics.visibleHeight + 2, metrics.visibleHeight > 20 {
      let trackInset: CGFloat = 6
      let trackHeight = max(20, metrics.visibleHeight - trackInset * 2)
      let ratio = min(1, max(0.2, metrics.visibleHeight / max(1, metrics.contentHeight)))
      let thumbH = max(24, trackHeight * ratio)
      let maxScroll = max(1, metrics.contentHeight - metrics.visibleHeight)
      let progress = min(1, max(0, metrics.offset / maxScroll))
      let thumbY = progress * (trackHeight - thumbH)
      VStack(spacing: 0) {
        Capsule()
          .fill(Color.primary.opacity(0.22))
          .frame(width: 4, height: thumbH)
          .offset(y: thumbY)
        Spacer(minLength: 0)
      }
      .frame(height: trackHeight)
      .padding(.trailing, 4)
      .allowsHitTesting(false)
    }
  }

  private func profileRow(_ profile: ImportProfile, last: Bool) -> some View {
    let on = flow.isIncluded(profile)
    return Button {
      importer.toggleProfile(profile, in: flow)
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "person.crop.circle")
          .font(.system(size: 16, weight: .regular))
          .foregroundStyle(.secondary)
          .frame(width: 20)
        Text(verbatim: profile.name)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.middle)
        Spacer(minLength: 8)
        SetupCheckbox(on: on, size: 15)
      }
      .opacity(on ? 1 : 0.55)
      .padding(.leading, 12)
      .padding(.trailing, 16)
      .frame(height: Self.profileRowHeight)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last {
          Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 0.5)
            .padding(.leading, 42)
        }
      }
    }
    .buttonStyle(.dewPlain)
    .accessibilityValue(Text(on ? "On" : "Off"))
    .e2eFrame("import.profile.\(profile.name)")
  }

  // MARK: Step 3 — What comes over (confirm & importing)

  private var importing: Bool { flow.stage == .importing }
  private var busy: Bool { importing || flow.access == .checking || flow.access == .authorizingFolder }

  private var itemRows: [SetupImportRow] {
    let rows = SetupImport.rows(flow)
    guard let preset = flow.presetTypes.map(Set.init) else { return rows }
    return rows.compactMap { row in
      let narrowed = row.types.intersection(preset)
      guard !narrowed.isEmpty else { return nil }
      var copy = row
      copy.types = narrowed
      if narrowed == [.cookies], row.types.contains(.passwords) {
        copy.id = "logins"
        copy.title = "Logins"
        copy.count = flow.summary?.succeeded.contains(.cookies) == true
          ? SetupImport.format(flow.summary?.cookies ?? 0)
          : flow.kind(of: .cookies)?.count.map(SetupImport.format)
      } else if narrowed == [.passwords], row.types.contains(.cookies) {
        copy.title = "Passwords"
        copy.count = flow.summary?.succeeded.contains(.passwords) == true
          ? SetupImport.format(flow.summary?.passwords ?? 0)
          : flow.kind(of: .passwords)?.count.map(SetupImport.format)
      }
      return copy
    }
  }

  private var whatComesOverContent: some View {
    let browser = flow.browser ?? .chrome
    let rows = itemRows
    return scrollableMiddle {
      itemsWell(rows, done: false)
      callout(browser: browser, done: false, topPadding: 12)
    }
  }

  // MARK: Step 4 — All moved in (finished)

  private var allMovedInContent: some View {
    let browser = flow.browser ?? .chrome
    let rows = itemRows
    return scrollableMiddle {
      itemsWell(rows, done: true)
      if flow.folderCount > 0 {
        foldersRow
          .padding(.top, 10)
      }
      callout(browser: browser, done: true, topPadding: 10)
    }
  }

  /// Scrollable middle body for confirm / waiting / finished steps: never scrolls when everything fits the 568 pt
  /// sheet, and scrolls the whole section cleanly in short windows (e.g. 440 pt) or tall permission guides.
  private func scrollableMiddle<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ScrollView(.vertical) {
      VStack(alignment: .leading, spacing: 0) {
        content()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize)
    .onScrollGeometryChange(for: ModalScrollMetrics.self) { geo in
      ModalScrollMetrics(offset: geo.contentOffset.y + geo.contentInsets.top,
                         contentHeight: geo.contentSize.height,
                         visibleHeight: geo.containerSize.height)
    } action: { _, value in
      itemsScroll = value
    }
    .overlay(alignment: .trailing) {
      modalScrollIndicator(metrics: itemsScroll)
    }
  }

  private func itemsWell(_ rows: [SetupImportRow], done: Bool) -> some View {
    let isScanningPlaceholder = !done && flow.scanning && rows.allSatisfy { $0.count == nil }
    return VStack(spacing: 0) {
      if isScanningPlaceholder {
        ProgressView()
          .controlSize(.small)
          .frame(maxWidth: .infinity, minHeight: 112)
      } else {
        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
          itemRow(row, done: done, last: index == rows.count - 1)
        }
      }
    }
    .padding(.vertical, 3)
    .background { SetupListWell() }
    .e2eFrame("import.items")
  }

  private func isRowOn(_ row: SetupImportRow) -> Bool {
    row.types.isSubset(of: flow.selectedTypes)
  }

  private func toggleRow(_ row: SetupImportRow) {
    guard flow.stage == .confirm else { return }
    if isRowOn(row) {
      flow.selectedTypes.subtract(row.types)
    } else {
      flow.selectedTypes.formUnion(row.types)
    }
  }

  private func itemRow(_ row: SetupImportRow, done: Bool, last: Bool) -> some View {
    let on = isRowOn(row)
    let summary = flow.summary
    let landed = summary?.succeeded.isDisjoint(with: row.types) == false
    let failed = done && !landed && !(summary?.failures.filter { row.types.contains($0.key) && $0.value != .unsupported }.isEmpty ?? true)
    let lit = done ? landed : on
    let sourceName = flow.browser?.displayName ?? "your browser"
    return Button {
      toggleRow(row)
    } label: {
      HStack(spacing: 10) {
        if done, landed {
          SetupRowBadge(symbol: row.symbol, done: true)
            .frame(width: 20)
        } else {
          Image(systemName: Self.outline(row.symbol))
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 20)
        }
        if done {
          Text(verbatim: row.landsAs ?? row.title)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
        } else {
          HStack(spacing: 5) {
            Text(verbatim: row.title)
              .font(.system(size: 13, weight: .semibold))
            if let landsAs = row.landsAs {
              Image(systemName: "arrow.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.tertiary)
              Text(verbatim: landsAs)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            }
          }
          .lineLimit(1)
        }
        Spacer(minLength: 6)
        itemTrailing(row, on: on, done: done, landed: landed, failed: failed, sourceName: sourceName)
      }
      .foregroundStyle(.primary)
      .opacity(lit ? 1 : 0.52)
      .padding(.leading, 12)
      .padding(.trailing, 16)
      .frame(height: 34)
      .contentShape(Rectangle())
      .overlay(alignment: .bottom) {
        if !last {
          Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 0.5)
            .padding(.leading, 42)
        }
      }
    }
    .buttonStyle(.dewPlain)
    .accessibilityValue(done ? Text(verbatim: "") : Text(on ? "On" : "Off"))
    .allowsHitTesting(flow.stage == .confirm)
    .e2eFrame("import.item.\(row.id)")
  }

  private static func outline(_ symbol: String) -> String {
    symbol == "key.fill" ? "key.horizontal" : symbol.replacingOccurrences(of: ".fill", with: "")
  }

  @ViewBuilder
  private func itemTrailing(_ row: SetupImportRow, on: Bool, done: Bool, landed: Bool, failed: Bool, sourceName: String) -> some View {
    if done {
      if failed {
        Text("Didn’t come over")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      } else if !landed {
        Text(verbatim: "Left in \(sourceName)")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
      } else if let count = row.count {
        Text(verbatim: count)
          .font(.system(size: 12).monospacedDigit())
          .foregroundStyle(.secondary)
      }
    } else {
      if let count = row.count {
        Text(verbatim: count)
          .font(.system(size: 12).monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Group {
        let progress = flow.progress
        if importing, on, let progress, row.types.isSubset(of: Set(progress.done)) {
          Image(systemName: "checkmark.circle.fill")
            .font(.system(size: 15))
            .foregroundStyle(Color.green)
        } else if importing, on, let current = progress?.current, row.types.contains(current) {
          ProgressView().controlSize(.mini)
        } else {
          SetupCheckbox(on: on, size: 15)
        }
      }
      .frame(width: 15, height: 15)
      .padding(.leading, 2)
    }
  }

  /// "2 extensions from folders · Review ›": dedicated action row opening `dew://unpacked-extensions`.
  private var foldersRow: some View {
    let n = flow.folderCount
    return Button {
      importer.finishImport(flow)
      importer.commands.extensions?.openUnpackedExtensionsPage()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "folder")
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(.secondary)
          .frame(width: 20)
        Text("\(n) extension\(n == 1 ? "" : "s") from folders")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.primary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .lineLimit(1)
        HStack(spacing: 3) {
          Text("Review")
            .font(.system(size: 12, weight: .semibold))
          Image(systemName: "chevron.right")
            .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(SetupColors.accent)
      }
      .padding(.leading, 12)
      .padding(.trailing, 16)
      .frame(height: 38)
      .background { SetupListWell() }
      .contentShape(Rectangle())
    }
    .buttonStyle(SignInPressStyle())
    .e2eFrame("import.extensions.folders")
  }

  // MARK: Callouts

  @ViewBuilder
  private func callout(browser: ImportBrowser, done: Bool, topPadding: CGFloat) -> some View {
    let hasData = importer.hasData(browser)
    if let problem = flow.problem, flow.access != .waitingForBrowserData, flow.access != .waitingForFullDiskAccess {
      let partial = flow.summary.map { !$0.succeeded.isEmpty } ?? false
      SetupPromptCallout(icon: "exclamationmark",
                         title: (done || partial) ? "Not everything came over" : "Nothing came over",
                         detail: problem.message,
                         actions: problemActions(problem))
        .padding(.top, topPadding)
        .e2eFrame("import.problem")
    } else if flow.access == .waitingForBrowserData {
      SetupPromptCallout(icon: "lock.fill",
                         title: "Dew needs access to \(browser.displayName)’s data",
                         detail: "Turn it on in System Settings › Files & Folders.",
                         actions: waitActions(settings: .browserData))
        .padding(.top, topPadding)
        .e2eFrame("import.waiting")
    } else if flow.access == .waitingForFullDiskAccess {
      VStack(alignment: .leading, spacing: 8) {
        SetupPromptCallout(icon: "lock.shield.fill",
                           title: "Waiting for Full Disk Access",
                           detail: "Turn on **Dew** in System Settings. The import goes on by itself.",
                           actions: waitActions(settings: .fullDiskAccess))
        HStack(spacing: 10) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
            .resizable()
            .frame(width: 28, height: 28)
            // Pointer action: permission-drag
            .onDrag { NSItemProvider(contentsOf: Bundle.main.bundleURL) ?? NSItemProvider() }
            .dewToolTip("Drag into the Full Disk Access list")
          Text("Not in the list? Drag this icon into it.")
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { SetupListWell() }
      }
      .padding(.top, topPadding)
      .e2eFrame("import.waiting")
    } else if done {
      SetupPromptCallout(icon: "checkmark", title: "\(browser.displayName) stays as it was", done: true)
        .padding(.top, topPadding)
        .e2eFrame("import.doneCallout")
    } else if flow.access == .authorizingFolder {
      SetupPromptCallout(icon: "folder.fill", title: "Choose Authorize in the window that opened")
        .padding(.top, topPadding)
    } else if flow.access == .checking {
      SetupPromptCallout(icon: "lock.fill", title: "Checking access to \(browser.appName)…")
        .padding(.top, topPadding)
    } else if !hasData {
      SetupPromptCallout(icon: "exclamationmark", title: "No \(browser.displayName) data found on this Mac")
        .padding(.top, topPadding)
    } else if let prompt = flow.activePrompt ?? flow.upcomingPrompts.first {
      switch prompt {
      case .keychain:
        SetupPromptCallout(icon: "key.fill", title: "Your Mac will ask for your password",
                           detail: "The one you unlock it with. Then click **Allow**.")
          .padding(.top, topPadding)
          .e2eFrame("import.headsUp")
      case .browserData:
        SetupPromptCallout(icon: "lock.fill", title: "Let Dew read \(browser.displayName)’s data",
                           detail: "Click **Authorize** in the window that opens.")
          .padding(.top, topPadding)
          .e2eFrame("import.headsUp")
      case .fullDiskAccess:
        SetupPromptCallout(icon: "lock.shield.fill", title: "Let Dew read \(browser.displayName)",
                           detail: "Click **Authorize** in the window that opens.")
          .padding(.top, topPadding)
          .e2eFrame("import.headsUp")
      }
    }
  }

  private func problemActions(_ problem: ImportProblem) -> [SetupCalloutAction] {
    var actions: [SetupCalloutAction] = []
    let retryFirst = problem.kind == .folderNotAuthorized
    if retryFirst, problem.canRetry {
      actions.append(SetupCalloutAction(title: "Try again", id: "retry", kind: .filled) { importer.retryDeclined(flow) })
    }
    if let permission = problem.settingsPermission {
      actions.append(SetupCalloutAction(title: "Open Settings", id: "settings", kind: retryFirst ? .tinted : .filled) {
        if permission == .keychain { importer.openSettings(for: permission) } else { importer.allowInSettings(flow) }
      })
    }
    if !retryFirst, problem.canRetry {
      actions.append(SetupCalloutAction(title: "Try again", id: "retry", kind: problem.settingsPermission == nil ? .filled : .tinted) {
        importer.retryDeclined(flow)
      })
    }
    if problem.canContinueWithout {
      actions.append(SetupCalloutAction(title: "Continue without", id: "continue", kind: .quiet) {
        importer.finishWithoutDeclined(flow)
      })
    }
    return actions
  }

  private func waitActions(settings: ImportPermission) -> [SetupCalloutAction] {
    // Open System Settings is the modal's primary button below and Cancel is its secondary button, so the callout only
    // carries the recovery check (Try again, or Quit & Reopen once macOS holds a grant back).
    [
      flow.mayNeedRelaunch
        ? SetupCalloutAction(title: "Quit & Reopen", id: "relaunch", kind: .tinted) { importer.relaunchToContinue(flow) }
        : SetupCalloutAction(title: "Try again", id: "retry", kind: .tinted) {
            importer.allowAccess(flow) { importer.startImport(flow) }
          },
    ]
  }

  // MARK: Footer actions

  @ViewBuilder
  private var footerActions: some View {
    VStack(spacing: 4) {
      switch flow.stage {
      case .chooseBrowser:
        let sources = orderedSources
        if sources.isEmpty && !showsSigmaOS {
          SetupPrimaryButton(title: "Done", id: "import.primary") {
            if let onSkip { onSkip() } else { importer.dismiss() }
          }
        } else {
          let picked = flow.browser
          SetupPrimaryButton(title: picked.map { "Continue with \($0.displayName)" } ?? "Continue",
                             disabled: picked == nil || continueToken != nil, id: "import.primary") {
            isBack = false
            let token = UUID()
            continueToken = token
            Task {
              defer { if continueToken == token { continueToken = nil } }
              await importer.continueFromChooseBrowser(flow)
            }
          }
          SetupSecondaryButton(title: onSkip != nil ? "Maybe later" : "Cancel", id: "import.secondary") {
            if let onSkip { onSkip() } else { importer.dismiss() }
          }
        }

      case .profiles:
        SetupPrimaryButton(title: "Continue", disabled: flow.includedProfiles.isEmpty, id: "import.primary") {
          isBack = false
          importer.continueFromProfiles(flow)
        }
        SetupSecondaryButton(title: onSkip != nil ? "Maybe later" : "Cancel", id: "import.secondary") {
          if let onSkip { onSkip() } else { importer.dismiss() }
        }

      case .confirm:
        if flow.access == .waitingForBrowserData || flow.access == .waitingForFullDiskAccess {
          let permission: ImportPermission = flow.access == .waitingForFullDiskAccess ? .fullDiskAccess : .browserData
          SetupPrimaryButton(title: "Open System Settings", id: "import.primary") {
            importer.openSettings(for: permission)
          }
          SetupSecondaryButton(title: onSkip != nil ? "Maybe later" : "Cancel", id: "import.secondary") {
            if let onSkip { onSkip() } else { importer.dismiss() }
          }
        } else {
          let hasData = flow.browser.map(importer.hasData) ?? false
          SetupPrimaryButton(title: "Bring it over", disabled: busy || !hasData || flow.nothingSelected, id: "import.primary") {
            importer.startImport(flow)
          }
          .accessibilityIdentifier("import.start")
          SetupSecondaryButton(title: onSkip != nil ? "Maybe later" : "Cancel", id: "import.secondary") {
            if let onSkip { onSkip() } else { importer.dismiss() }
          }
        }

      case .importing:
        let progress = flow.progress
        let title = progress?.phase == .saving ? "Putting it in place"
          : progress?.phase == .waitingForKeychain ? "Waiting for your password"
          : progress == nil ? "Checking with your Mac"
          : "Bringing it over"
        SetupPrimaryButton(title: title, progress: progress?.fraction ?? 0, id: "import.primary") {}
        SetupSecondaryButton(title: progress?.cancelling == true ? "Stopping…" : "Stop import",
                             id: "import.secondary",
                             disabled: progress?.cancelling == true) {
          importer.cancelImport(flow)
        }

      case .finished:
        SetupPrimaryButton(title: "Done", id: "import.primary") {
          importer.finishImport(flow)
        }
      }
    }
  }
}
