import Foundation

/// A list that goes on past this page, said at the top: how many rows are here, what the page says there are, and what leads
/// to the next ones. Without it a page of 48 reads as the whole list.
extension DewSnapshot {
  /// `this isn't all of the list: 48 rows here, "1–48 of 1,214 results"; next: @310 link "Next"`, or that it may not be
  /// when the page only hints at it ("60 messages" over 15 rows); nil when nothing says there's more, or the page says
  /// this is the last of it.
  var goesOn: String? {
    guard all, part == nil else { return nil }
    let list = longest
    var said: String?, isLast = false
    for item in items where item.kind != .landmark && item.kind != .frame {
      guard let range = Self.range(item.name) else { continue }
      if range.upTo >= range.of { isLast = true } else if said == nil { said = item.name }
    }
    if said == nil, let list, groups[list.group].total > list.rows { said = "\(groups[list.group].total) in all" } else { said = said.map(Self.quote) }
    if said == nil, isLast { return nil }

    // A plain "Next" is also a wizard's or a carousel's: it counts with a word on how much there is, or as a link among
    // page numbers. "Show more" is also an article's: it counts right after rows.
    let enabled = items.indices.filter {
      items[$0].kind == .control && items[$0].ref != nil && ["link", "button"].contains(items[$0].role) && !items[$0].states.contains("disabled")
    }
    let numbers = enabled.filter { Int(items[$0].name) != nil }.count
    // The page's own mark counts on a control whose name is a way on, too: it can sit on anything.
    let next = enabled.first { items[$0].leadsOn && (Self.leads(items[$0].name) != nil || Int(items[$0].name) != nil) } ?? enabled.first { index in
      switch Self.leads(items[index].name) {
      case .toMore: said != nil || list.map { $0.rows >= 5 && (1...8).contains(index - $0.items.upperBound) } ?? false
      case .next: said != nil || numbers >= 2 && list != nil
      case nil: false
      }
    }
    let sure = said != nil || next != nil
    if !sure, let list, list.rows >= 5 {
      let near = Array(items[max(0, list.items.lowerBound - 8)..<list.items.lowerBound]) + items[list.items.upperBound...].dropFirst().prefix(8)
      said = near.first { $0.kind == .text && Self.hints($0.name, over: list.rows) }.map { Self.quote($0.name) }
    }
    guard next != nil || said != nil else { return nil }
    let facts = (list.map { ["\($0.rows) rows here"] } ?? []) + (said.map { [$0] } ?? [])
    let way = next.map { "next: " + Self.line(items[$0]) } ?? "no control here leads to the rest (it may come as you scroll)"
    return (sure ? "this isn't all of the list: " : "this may not be all of the list: ") + (facts + [way]).joined(separator: "; ")
  }

  /// The group with the most rows here, and the items from its first to its last.
  private var longest: (group: Int, rows: Int, items: ClosedRange<Int>)? {
    var rows = [Set<Int>](repeating: [], count: groups.count), spans = [ClosedRange<Int>?](repeating: nil, count: groups.count)
    var menuDepth: Int?
    for (index, item) in items.enumerated() {
      // A menu's links are rows of one shape too, but not the page's list.
      if let depth = menuDepth, item.depth <= depth { menuDepth = nil }
      if menuDepth == nil, LineMaker.isMenu(item) { menuDepth = item.depth }
      guard menuDepth == nil else { continue }
      for place in item.places where place.row >= 0 && rows.indices.contains(place.group) {
        rows[place.group].insert(place.row)
        spans[place.group] = (spans[place.group]?.lowerBound ?? index)...index
      }
    }
    guard let most = rows.indices.max(by: { (rows[$0].count, $1) < (rows[$1].count, $0) }), rows[most].count >= Self.rowsLeast, let span = spans[most] else { return nil }
    return (most, rows[most].count, span)
  }

  /// "60 messages" beside 15 rows, or "Scroll for more".
  static func hints(_ words: String, over rows: Int) -> Bool {
    guard words.count <= 80 else { return false }
    let lower = words.lowercased()
    if lower.contains("more"), lower.contains("scroll") || lower.contains("loading") { return true }
    let parts = words.split(separator: " ", maxSplits: 1).map(String.init)
    guard parts.count == 2, parts[1].count <= 24, parts[1].allSatisfy({ $0.isLetter || $0 == " " }),
          parts[0].range(of: #"^(\d{1,3}([,.]\d{3})+|\d+)\+?$"#, options: .regularExpression) != nil, let count = Int(parts[0].filter(\.isNumber)) else { return false }
    return count > rows
  }

  /// How far a line like "1–48 of 1,214 results", "Page 2 of 9" or "Showing 100 of 842" says the page goes, and of how many.
  static func range(_ words: String) -> (upTo: Int, of: Int)? {
    guard words.count <= 120, words.contains(where: \.isNumber) else { return nil }
    let all = NSRange(words.startIndex..., in: words)
    for pattern in ranges {
      guard let match = pattern.firstMatch(in: words, range: all) else { continue }
      func number(_ group: Int) -> Int? {
        Range(match.range(at: group), in: words).flatMap { Int(words[$0].filter(\.isNumber)) }
      }
      if let upTo = number(1), let of = number(2), of > 0 { return (upTo, of) }
    }
    return nil
  }

  private static let ranges: [NSRegularExpression] = {
    let number = #"(\d{1,3}(?:[,. \u00a0\u202f']\d{3})+|\d+)"#
    let of = #"\s*(?:of|von|de|di|van|av|af|sur|z|из)\s*(?:about |over |more than |~|≈)?\s*"#
    return [
      #"(?<![\d.,/])\d[\d,.]*\s?[-–—]\s?"# + number + of + number,
      #"\b(?:page|seite|página|pagina|sida|side|strona|страница)\s+"# + number + #"(?:"# + of + #"|\s*/\s*)"# + number,
      #"\b(?:showing|shown|viewing|displaying|showed)\s+(?:the )?(?:first |top )?"# + number + of + number,
      #"^"# + number + of + number + #"\s+(?:results|items|products|rows|entries|records|matches|messages|orders|people|files|posts)\b"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
  }()

  enum Leading { case next, toMore }

  /// Whether a control's words are the ones that lead to a list's next rows.
  static func leads(_ name: String) -> Leading? {
    guard name.count <= 40 else { return nil }
    let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.joined(separator: " ")
    if words.isEmpty { return ["›", "»", ">", "→", ">>"].contains(name.trimmingCharacters(in: .whitespaces)) ? .next : nil }
    if nextWords.contains(words) { return .next }
    return moreWords.contains { words == $0 || words.hasPrefix($0 + " ") } ? .toMore : nil
  }

  private static let nextWords: Set<String> = [
    "next", "next page", "go to next page", "next results", "older", "older posts", "older entries", "weiter", "nächste", "nächste seite",
    "suivant", "suivante", "page suivante", "siguiente", "página siguiente", "próximo", "próxima", "próxima página", "seguinte", "successivo",
    "successiva", "pagina successiva", "volgende", "volgende pagina", "nästa", "neste", "næste", "następna", "далее", "следующая", "次へ", "次のページ",
    "下一页", "下一頁", "다음",
  ]
  private static let moreWords = [
    "load more", "show more", "see more", "view more", "more results", "show older", "load older", "mehr laden", "mehr anzeigen", "weitere laden",
    "charger plus", "voir plus", "afficher plus", "cargar más", "ver más", "mostrar más", "carregar mais", "ver mais", "carica altri", "mostra altri",
    "もっと見る", "加载更多", "더 보기",
  ]
}
