import DewCore
import SwiftUI

/// `dew://acknowledgements`: the licences of what ships with Dew, read at every
/// build into `Acknowledgements.deflate` (scripts/generate-acknowledgements.py), and the sources of the currency rates
/// Dew has. Drawn by Dew, never loaded in the engine. Rows start closed, as Chromium's own credits do; a filter at the
/// top. Links open as Dew pages, in a new page.
struct AcknowledgementsPageView: View {
  @Environment(AppState.self) private var app
  @Environment(Palette.self) private var palette: Palette?
  @State private var data: Acknowledgements?
  @State private var loaded = false
  @State private var query = ""
  @State private var open: Set<String> = []
  /// Each open entry's licence in pieces (`Acknowledgements.chunks`), cut once when it opens.
  @State private var pieces: [String: [Acknowledgements.Chunk]] = [:]
  private var theme: CommandTheme { CommandTheme(palette) }

  /// One line of the page's list. The list is flat, so a licence's pieces are lazy like its rows: only what's in sight
  /// is laid out, however long the licence (ScreenAI's 721,000 characters in one Text took minutes).
  private enum Item: Identifiable {
    case title(Acknowledgements.Section)
    case currency(CurrencyAcknowledgements)
    case row(Acknowledgements.Entry, Card)
    case detail(Acknowledgements.Entry, Card)
    case piece(Acknowledgements.Entry, Int, Acknowledgements.Chunk, Card, last: Bool)

    var id: String {
      switch self {
      case .title(let section): "title.\(section.id)"
      case .currency: "currency"
      case .row(let entry, _): "row.\(entry.id)"
      case .detail(let entry, _): "detail.\(entry.id)"
      case .piece(let entry, let index, _, _, _): "piece.\(entry.id).\(index)"
      }
    }
  }

  /// Where a line sits in its section's card: its top and bottom corners, and a divider under it (an entry's last line,
  /// but the section's last).
  private struct Card { var top = false, bottom = false, divider = false }

  var body: some View {
    let sections = data?.filtered(query) ?? []
    let rates = CurrencyAcknowledgements(app.backend?.currencyRates.rates).filtered(query)
    let showsRates = Acknowledgements.words(query).isEmpty || !rates.isEmpty
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        header
        ForEach(items(sections, rates: showsRates ? rates : nil)) { item($0) }
        if loaded && data == nil {
          Text("This build of Dew has no list of its licences.")
            .font(.system(size: 13.5)).foregroundStyle(.secondary).padding(.top, 22)
        } else if !query.isEmpty && sections.isEmpty && rates.isEmpty {
          Text("Nothing here matches “\(query)”.").font(.system(size: 13.5)).foregroundStyle(.secondary).padding(.top, 22)
        }
      }
      .frame(maxWidth: 680, alignment: .leading)
      .padding(.horizontal, 32)
      .padding(.top, 64)
      .padding(.bottom, 40)
      .frame(maxWidth: .infinity)
    }
    .tint(theme.accent)
    .environment(\.openURL, OpenURLAction { url in
      guard let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme) else { return .discarded }
      app.commandSystem?.env.context.createTab(url: url, options: TabOpenOptions())
      return .handled
    })
    .task {
      guard !loaded else { return }
      data = await Task.detached(priority: .userInitiated) { Acknowledgements.bundled() }.value
      loaded = true
    }
    .e2eFrame("acknowledgements.page")
  }

  /// The list: Dew's components, the currency rates, then the other sections; an open entry's details and licence
  /// pieces right under its row.
  private func items(_ sections: [Acknowledgements.Section], rates: CurrencyAcknowledgements?) -> [Item] {
    var out: [Item] = []
    func add(_ section: Acknowledgements.Section) {
      out.append(.title(section))
      for (index, entry) in section.entries.enumerated() {
        let first = index == 0, lastEntry = index == section.entries.count - 1
        guard open.contains(entry.id) else {
          out.append(.row(entry, Card(top: first, bottom: lastEntry, divider: !lastEntry)))
          continue
        }
        let chunks = pieces[entry.id] ?? []
        out.append(.row(entry, Card(top: first)))
        out.append(.detail(entry, Card(bottom: lastEntry && chunks.isEmpty, divider: !lastEntry && chunks.isEmpty)))
        for (i, chunk) in chunks.enumerated() {
          let last = i == chunks.count - 1
          out.append(.piece(entry, i, chunk, Card(bottom: last && lastEntry, divider: last && !lastEntry), last: last))
        }
      }
    }
    if let dew = sections.first(where: { $0.id == "dew" }) { add(dew) }
    if let rates { out.append(.currency(rates)) }
    for section in sections where section.id != "dew" { add(section) }
    return out
  }

  @ViewBuilder
  private func item(_ item: Item) -> some View {
    switch item {
    case .title(let section): title(section)
    case .currency(let rates): currency(rates).padding(.top, 22)
    case .row(let entry, let card): row(entry).background(slice(card))
    case .detail(let entry, let card): detail(entry, card: card).background(slice(card))
    case .piece(let entry, let index, let chunk, let card, let last): piece(entry, index, chunk, last: last, card: card).background(slice(card))
    }
  }

  // MARK: Header

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Acknowledgements").font(.system(size: 26, weight: .bold))
      Text("Dew is built on open-source software and public data. Their licences ask that these notices go with it.")
        .font(.system(size: 14)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      HStack(spacing: 8) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("Filter by name or licence", text: $query)
          .textFieldStyle(.plain)
          .font(.system(size: 13.5))
          .e2eFrame("acknowledgements.filter")
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(nsColor: .textBackgroundColor).opacity(0.78)))
      .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
      .padding(.top, 6)
    }
  }

  // MARK: Licences

  private func title(_ section: Acknowledgements.Section) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Text(section.title).font(.system(size: 17, weight: .semibold))
      Text("\(section.entries.count)").font(.system(size: 13)).foregroundStyle(.tertiary)
      Spacer()
      if let source = section.source.flatMap(URL.init(string:)) {
        Link("Source code", destination: source).foregroundStyle(theme.accent).font(.system(size: 12.5))
      }
    }
    .padding(.top, 22)
    .padding(.bottom, 8)
    .e2eFrame("acknowledgements.section.\(section.id)")
  }

  private func row(_ entry: Acknowledgements.Entry) -> some View {
    disclosure(id: entry.id, name: entry.name, subtitle: entry.subtitle) {
      if pieces[entry.id] == nil, let data { pieces[entry.id] = data.chunks(of: entry) }
    }
  }

  /// A row that opens and closes what's under it, the same for a licence and a currency source: the chevron, the
  /// name, a quiet subtitle on the right, and Expanded or Collapsed to VoiceOver.
  private func disclosure(id: String, name: String, subtitle: String, opening: @escaping () -> Void = {}) -> some View {
    let isOpen = open.contains(id)
    return Button {
      if isOpen {
        open.remove(id)
      } else {
        opening()
        open.insert(id)
      }
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.tertiary)
          .rotationEffect(.degrees(isOpen ? 90 : 0))
          .accessibilityHidden(true)
        Text(verbatim: name).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
        Spacer(minLength: 8)
        Text(verbatim: subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
      }
      .padding(.horizontal, 14)
      .padding(.vertical, 9)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
    .e2eFrame("acknowledgements.row.\(id)")
  }


  private func detail(_ entry: Acknowledgements.Entry, card: Card) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if let note = entry.note { Text(verbatim: note).font(.system(size: 12.5)).foregroundStyle(.secondary) }
      if let homepage = entry.homepage.flatMap(URL.init(string:)), ["https", "http"].contains(homepage.scheme?.lowercased() ?? "") {
        Link(destination: homepage) {
          Text(verbatim: homepage.absoluteString).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(theme.accent).font(.system(size: 12.5))
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.leading, 34)
    .padding(.trailing, 14)
    .padding(.bottom, 8)
    .e2eFrame("acknowledgements.open.\(entry.id)")
  }

  /// One piece of the licence text, in the grey box the pieces make together: a paragraph's space above where the text
  /// had one, a gap and a rule between the entry's texts.
  private func piece(_ entry: Acknowledgements.Entry, _ index: Int, _ chunk: Acknowledgements.Chunk, last: Bool, card: Card) -> some View {
    let first = index == 0
    return VStack(alignment: .leading, spacing: 0) {
      if chunk.startsText && !first {
        Rectangle().fill(Color.primary.opacity(0.1)).frame(height: 0.5).padding(.vertical, 10)
      }
      Text(verbatim: chunk.text)
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(.secondary)
        .textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 10)
    .padding(.top, first ? 10 : (chunk.separator == "\n\n" && !chunk.startsText ? 13 : 0))
    .padding(.bottom, last ? 10 : 0)
    .background(UnevenRoundedRectangle(topLeadingRadius: first ? 8 : 0, bottomLeadingRadius: last ? 8 : 0,
                                       bottomTrailingRadius: last ? 8 : 0, topTrailingRadius: first ? 8 : 0, style: .continuous)
      .fill(Color.primary.opacity(0.04)))
    .padding(.leading, 34)
    .padding(.trailing, 14)
    .padding(.bottom, last ? 10 : 0)
    .e2eFrame("acknowledgements.piece.\(entry.id).\(index)")
  }

  /// A line's part of its section's white card: the card's corners on its first and last lines, a divider under an
  /// entry's last line.
  private func slice(_ card: Card) -> some View {
    UnevenRoundedRectangle(topLeadingRadius: card.top ? 14 : 0, bottomLeadingRadius: card.bottom ? 14 : 0,
                           bottomTrailingRadius: card.bottom ? 14 : 0, topTrailingRadius: card.top ? 14 : 0, style: .continuous)
      .fill(Color(nsColor: .textBackgroundColor).opacity(0.78))
      .overlay(alignment: .bottom) {
        if card.divider { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 14) }
      }
  }

  // MARK: Currency rates

  /// The sources of the rates Dew has: each one's name, currencies and
  /// links, and what its terms ask Dew to say. The conversion itself cites its sources under its row.
  private func currency(_ rates: CurrencyAcknowledgements) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Currency rates").font(.system(size: 17, weight: .semibold))
      Text("Lazy Search converts currencies on your Mac with these rates. Conversions are for information only, not for transactions.")
        .font(.system(size: 12.5)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      if rates.isEmpty {
        Text("Dew hasn't fetched currency rates yet, so it converts with none.")
          .font(.system(size: 13)).foregroundStyle(.secondary)
          .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(card)
      } else {
        VStack(alignment: .leading, spacing: 0) {
          ForEach(Array(rates.sources.enumerated()), id: \.element.id) { index, source in
            rateSource(source, last: index == rates.sources.count - 1 && rates.pegs.isEmpty)
          }
          if !rates.pegs.isEmpty { pegs(rates.pegs) }
        }
        .background(card)
      }
    }
    .e2eFrame("acknowledgements.section.currency")
  }

  /// A source's row, closed at first like a licence's; open: its currencies, what its terms ask, and its links.
  private func rateSource(_ source: CurrencyAcknowledgements.Source, last: Bool) -> some View {
    let id = "rates.\(source.id)"
    return VStack(alignment: .leading, spacing: 0) {
      disclosure(id: id, name: source.name, subtitle: source.currencies.count == 1 ? source.currencies[0] : "\(source.currencies.count) currencies")
      if open.contains(id) {
        VStack(alignment: .leading, spacing: 5) {
          Text(verbatim: source.currencies.joined(separator: ", "))
            .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          ForEach(source.lines, id: \.self) { Text(verbatim: $0).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true) }
          if let notice = source.notice {
            Text(verbatim: notice).font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
          }
          HStack(spacing: 14) {
            if let page = source.page { Link("Their page", destination: page).foregroundStyle(theme.accent) }
            if let terms = source.terms { Link("Terms of use", destination: terms).foregroundStyle(theme.accent) }
            if let licence = source.licence { Link(source.licenceName, destination: licence).foregroundStyle(theme.accent) }
          }
          .font(.system(size: 12.5))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 34)
        .padding(.trailing, 14)
        .padding(.bottom, 10)
        .e2eFrame("acknowledgements.rates.\(source.id)")
      }
    }
    .overlay(alignment: .bottom) {
      if !last { Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 0.5).padding(.leading, 14) }
    }
  }

  private func pegs(_ pegs: [CurrencyAcknowledgements.Peg]) -> some View {
    let id = "rates.pegs"
    return VStack(alignment: .leading, spacing: 0) {
      disclosure(id: id, name: "Official pegs", subtitle: pegs.count == 1 ? "1 currency" : "\(pegs.count) currencies")
      if open.contains(id) {
        VStack(alignment: .leading, spacing: 5) {
          Text("Fixed rates, set by law or treaty, each cited to the bank that holds it.")
            .font(.system(size: 12)).foregroundStyle(.secondary)
          ForEach(pegs) { peg in
            if let page = peg.page {
              Link(peg.name, destination: page).foregroundStyle(theme.accent).font(.system(size: 12.5)).multilineTextAlignment(.leading)
            } else {
              Text(verbatim: peg.name).font(.system(size: 12.5))
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 34)
        .padding(.trailing, 14)
        .padding(.bottom, 10)
        .e2eFrame("acknowledgements.rates.pegs")
      }
    }
  }

  private var card: some View {
    RoundedRectangle(cornerRadius: 14, style: .continuous)
      .fill(Color(nsColor: .textBackgroundColor).opacity(0.78))
      .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
  }
}
