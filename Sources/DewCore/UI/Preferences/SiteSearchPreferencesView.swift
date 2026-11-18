import SwiftUI

/// Settings › General › Site Search: the keywords that search a site from Lazy Search ("yt", Tab, "lofi" searches
/// YouTube). The person's own first, each edited in place (its keyword and its address, saved on ↩ or when the field
/// loses focus) with a row under them that adds one; then the built-in ones, read-only. A keyword of theirs named as a
/// built-in one replaces it, and both rows say so. A page of its own, as Websites › Data is, so General's Search card
/// stays one row however many keywords there are.
struct SiteSearchPreferencesView: View {
  let env: CommandEnvironment
  /// The link back to General; nil in a sheet over Settings (its ✕ closes it).
  let back: (() -> Void)?
  @State private var keyword = ""
  @State private var address = ""
  /// Why the keyword being added wasn't; cleared once it's edited.
  @State private var problem: SiteSearchKeywords.Problem?
  /// What the built-in list is narrowed to.
  @State private var find = ""
  /// Your keywords' rows, measured: in the sheet they scroll past `keywordsMaxHeight`.
  @State private var keywordsHeight: CGFloat = 0
  static let keywordsMaxHeight: CGFloat = 150

  /// The keyword column, the same in both cards, so the names and addresses line up down the page.
  static let keywordWidth: CGFloat = 76

  @Environment(\.settingsInSheet) private var inSheet

  var body: some View {
    if inSheet { sheetBody } else { pageBody }
  }

  /// In its sheet (sub-views are sheets): your keywords, then the built-in ones in one card that fills
  /// the rest of the sheet, the find field at its top and the groups scrolling inside it, as Website data's list does
  /// (a column of cards scrolling under the sheet's edge read as a web page).
  private var sheetBody: some View {
    let custom = env.settings.settings.siteSearchShortcuts
    return VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing - 8) {
      // Your keywords scroll past about three, so the add row and the built-in list stay in the sheet.
      SettingsGroup("Your keywords", footer: "In the address, %s is where your search goes.") {
        let entries = SiteSearchKeywords.entries(custom)
        if !entries.isEmpty {
          ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
              ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { SettingsHairline() }
                SiteSearchKeywordRow(entry: entry, settings: env.settings)
                  .id("\(entry.keyword)|\(entry.address)")
              }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keywordsHeight = $0 }
          }
          .scrollBounceBehavior(.basedOnSize)
          .frame(height: min(max(keywordsHeight, 1), Self.keywordsMaxHeight))
        }
        addRow
      }
      VStack(alignment: .leading, spacing: SettingsMetrics.labelSpacing) {
        Text("Built in")
          .font(SettingsMetrics.groupLabelFont)
          .foregroundColor(SettingsMetrics.secondaryText)
          .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
          .accessibilityAddTraits(.isHeader)
        VStack(spacing: 0) {
          // The sheets' search field (Website data, Agent access use it too).
          PrefSearchField(placeholder: "Find a site or keyword", text: $find, compact: true)
            .accessibilityIdentifier("preferences.siteSearch.find")
            .e2eFrame("preferences.siteSearch.find")
            .settingsRowPadding()
          SettingsHairline()
          ScrollView(.vertical, showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(Self.builtInGroups(matching: find), id: \.title) { group in
                // The group label style "Your keywords" and "Built in" use; rows with hairlines, as every list's rows.
                Text(group.title)
                  .font(SettingsMetrics.groupLabelFont)
                  .foregroundColor(SettingsMetrics.secondaryText)
                  .padding(.horizontal, SettingsMetrics.rowHorizontalPadding)
                  .padding(.top, 12)
                  .padding(.bottom, 4)
                ForEach(Array(group.sites.enumerated()), id: \.element.keyword) { index, site in
                  if index > 0 { SettingsHairline() }
                  builtInRow(site, replaced: custom[site.keyword] != nil)
                }
              }
            }
            // The last row ends inside the card, not cut by its edge.
            .padding(.bottom, 12)
          }
          .settingsBottomFade()
          .e2eFrame("preferences.siteSearch.list")
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .settingsCard()
      }
      .frame(maxHeight: .infinity, alignment: .top)
    }
  }

  private var pageBody: some View {
    let custom = env.settings.settings.siteSearchShortcuts
    return VStack(alignment: .leading, spacing: 8) {
      if let back { SettingsBackLink("General", id: "preferences.siteSearch.back", action: back) }
      ScrollView(.vertical, showsIndicators: false) {
        VStack(alignment: .leading, spacing: SettingsMetrics.groupSpacing) {
          // How to use a keyword is the sheet's subtitle; the card's footer is about its addresses only.
          SettingsGroup("Your keywords", footer: "In the address, %s is where your search goes.") {
            ForEach(SiteSearchKeywords.entries(custom)) { entry in
              SiteSearchKeywordRow(entry: entry, settings: env.settings)
                .id("\(entry.keyword)|\(entry.address)")
            }
            addRow
          }
          SettingsGroup("Built in", footer: "Search engines and popular sites with a search of their own.") {
            SiteSearchField(text: $find, placeholder: "Find a site or keyword", label: "Find a built-in keyword",
                            id: "preferences.siteSearch.find", commitsOnBlur: false, commit: {})
              .settingsRowPadding()
          }
          ForEach(Self.builtInGroups(matching: find), id: \.title) { group in
            SettingsGroup(group.title) {
              ForEach(group.sites, id: \.keyword) { site in
                builtInRow(site, replaced: custom[site.keyword] != nil)
              }
            }
          }
        }
        .padding(.top, 4)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .settingsBottomFade()
      .e2eFrame("preferences.siteSearch.list")
    }
    .frame(height: back == nil ? nil : SettingsMetrics.pageHeight, alignment: .top)
  }

  private var addRow: some View {
    let canAdd = !keyword.trimmingCharacters(in: .whitespaces).isEmpty && !address.trimmingCharacters(in: .whitespaces).isEmpty
    return VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        SiteSearchField(text: $keyword, placeholder: "Keyword", label: "New keyword", id: "preferences.siteSearch.new.keyword",
                        commitsOnBlur: false, commit: add)
          .frame(width: Self.keywordWidth)
        SiteSearchField(text: $address, placeholder: "https://example.com/search?q=%s", label: "New keyword's address",
                        id: "preferences.siteSearch.new.address", commitsOnBlur: false, commit: add)
        SettingsButton("Add", id: "siteSearch.add", action: add)
          .disabled(!canAdd)
      }
      if let problem { SiteSearchNote(text: problem.message, isProblem: true, id: "preferences.siteSearch.new.problem") }
    }
    .settingsRowPadding()
    .onChange(of: keyword) { _, _ in problem = nil }
    .onChange(of: address) { _, _ in problem = nil }
  }

  private func add() {
    // ↩ in an empty row, or with only one field filled in, isn't a mistake to point out yet.
    guard !keyword.trimmingCharacters(in: .whitespaces).isEmpty, !address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
    if let problem = env.settings.settings.setSiteSearch(keyword: keyword, address: address) {
      self.problem = problem
    } else {
      keyword = ""
      address = ""
    }
  }

  /// The built-in keywords in Settings' groups (the first few, then the search engines, shopping…), narrowed to those
  /// whose name or keyword has every word of `find`: over 250, one long list would bury them.
  static func builtInGroups(matching find: String) -> [(title: String, sites: [SiteSearch])] {
    let words = find.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    let shown = SiteSearch.builtIn.filter { site in words.allSatisfy { site.name.lowercased().contains($0) || site.keyword.contains($0) } }
    var groups: [(title: String, sites: [SiteSearch])] = []
    let first = shown.filter { $0.category == nil }
    if !first.isEmpty { groups.append(("Popular", first)) }
    for category in SiteSearch.categories {
      let sites = shown.filter { $0.category == category.id }
      if !sites.isEmpty { groups.append((category.title, sites)) }
    }
    return groups
  }

  private func builtInRow(_ site: SiteSearch, replaced: Bool) -> some View {
    HStack(spacing: 8) {
      SiteSearchKeywordChip(keyword: site.keyword)
        .frame(width: Self.keywordWidth, alignment: .leading)
      SettingsRowText(title: site.name, subtitle: replaced ? "Replaced by your “\(site.keyword)” keyword." : nil)
        .padding(.leading, 8)
      Spacer(minLength: 8)
    }
    .opacity(replaced ? 0.5 : 1)
    .settingsRowPadding()
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("preferences.siteSearch.builtIn.\(site.keyword)")
    .e2eFrame("preferences.siteSearch.builtIn.\(site.keyword)")
  }
}

/// One of the person's keywords, edited in place: its keyword, its address, ✕. An edit that can't be saved stays in the
/// fields with why under them, and what was saved keeps working until it's fixed.
private struct SiteSearchKeywordRow: View {
  let entry: SiteSearchKeywords.Entry
  let settings: CommandSettingsStore
  @State private var keyword: String
  @State private var address: String
  @State private var problem: SiteSearchKeywords.Problem?

  init(entry: SiteSearchKeywords.Entry, settings: CommandSettingsStore) {
    self.entry = entry
    self.settings = settings
    _keyword = State(initialValue: entry.keyword)
    _address = State(initialValue: entry.address)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        SiteSearchField(text: $keyword, placeholder: "Keyword", label: "Keyword", id: "preferences.siteSearch.keyword.\(entry.keyword)",
                        commit: commit)
          .frame(width: SiteSearchPreferencesView.keywordWidth)
        SiteSearchField(text: $address, placeholder: "https://example.com/search?q=%s", label: "Address of “\(entry.keyword)”",
                        id: "preferences.siteSearch.address.\(entry.keyword)", commit: commit)
        Button { settings.settings.removeSiteSearch(keyword: entry.keyword) } label: {
          Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
        }
        .buttonStyle(.dewPlain)
        .dewToolTip("Remove this keyword")
        .accessibilityLabel("Remove “\(entry.keyword)”")
        .accessibilityIdentifier("preferences.siteSearch.remove.\(entry.keyword)")
        .e2eFrame("preferences.siteSearch.remove.\(entry.keyword)")
      }
      if let problem {
        SiteSearchNote(text: problem.message, isProblem: true, id: "preferences.siteSearch.problem.\(entry.keyword)")
      } else if let builtIn = SiteSearchKeywords.replacedBuiltIn(entry.keyword) {
        SiteSearchNote(text: "Replaces the built-in \(builtIn.name) keyword.", isProblem: false,
                       id: "preferences.siteSearch.replaces.\(entry.keyword)")
      }
    }
    .settingsRowPadding()
    .e2eFrame("preferences.siteSearch.row.\(entry.keyword)")
  }

  private func commit() {
    // Emptied, a field comes back as it was (✕ is how a keyword is removed).
    if keyword.trimmingCharacters(in: .whitespaces).isEmpty { keyword = entry.keyword }
    if address.trimmingCharacters(in: .whitespaces).isEmpty { address = entry.address }
    guard SiteSearchKeywords.normalizedKeyword(keyword) != entry.keyword || SiteSearchKeywords.normalizedAddress(address) != entry.address else {
      problem = nil
      return
    }
    problem = settings.settings.setSiteSearch(keyword: keyword, address: address, replacing: entry.keyword)
  }
}

/// A built-in keyword as you type it: monospaced in the neutral chip Settings › Shortcuts draws keys in.
private struct SiteSearchKeywordChip: View {
  let keyword: String

  var body: some View {
    Text(keyword)
      .font(.system(size: 12, weight: .medium, design: .monospaced))
      .foregroundColor(.primary)
      .padding(.horizontal, 8)
      .frame(height: 24)
      .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
  }
}

/// A field of a keyword row, in the filled box "Always open in" adds a rule with (the example text is ours, dim like a
/// placeholder: a field's own prompt keeps the system colour). `commit` runs on ↩, and when the field loses focus too
/// unless `commitsOnBlur` is off (the row that adds: clicking away from a half-typed keyword doesn't add it).
private struct SiteSearchField: View {
  @Binding var text: String
  let placeholder: String
  let label: String
  let id: String
  var commitsOnBlur = true
  let commit: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    ZStack(alignment: .leading) {
      if text.isEmpty {
        Text(placeholder)
          .font(SettingsMetrics.titleFont)
          .foregroundColor(Color.primary.opacity(0.3))
          .lineLimit(1)
          .padding(.horizontal, 8)
          .allowsHitTesting(false)
      }
      TextField("", text: $text)
        .textFieldStyle(.plain)
        .font(SettingsMetrics.titleFont)
        .autocorrectionDisabled()
        .padding(.horizontal, 8)
        .focused($focused)
        .onSubmit(commit)
        .onChange(of: focused) { _, isFocused in if !isFocused, commitsOnBlur { commit() } }
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
    .frame(height: 24)
    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    .e2eFrame(id)
  }
}

/// The line under a keyword row: what it replaces (grey), or why it can't be saved (the alert colour, with its sign).
private struct SiteSearchNote: View {
  let text: String
  let isProblem: Bool
  let id: String

  var body: some View {
    HStack(spacing: 4) {
      if isProblem { Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.alert) }
      Text(text).foregroundColor(isProblem ? .primary : SettingsMetrics.secondaryText)
    }
    .font(SettingsMetrics.subtitleFont)
    .fixedSize(horizontal: false, vertical: true)
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier(id)
    .e2eFrame(id)
  }
}
