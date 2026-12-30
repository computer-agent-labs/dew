import Foundation

/// What a certificate says that decides whether, and where, it's offered to a server asking for one. Read from its DER
/// (X.509, RFC 5280); nil when it can't be read.
public struct ClientCertificateFacts: Equatable, Sendable {
  /// Its issuer's name as it's encoded in it.
  public let issuer: Data
  public let notBefore: Date
  public let notAfter: Date
  /// Its key may prove who the person is: Key Usage, when there, has digital signature, and Extended Key Usage, when
  /// there, has client authentication (or any use).
  public let signsIn: Bool

  public init(issuer: Data, notBefore: Date, notAfter: Date, signsIn: Bool) {
    self.issuer = issuer
    self.notBefore = notBefore
    self.notAfter = notAfter
    self.signsIn = signsIn
  }

  public init?(der: Data) {
    // Certificate ::= SEQUENCE { tbsCertificate SEQUENCE { [0] version?, serial, signature, issuer, validity, … } … }
    var file = DERReader(der)
    guard let certificate = file.next(0x30) else { return nil }
    var outer = DERReader(certificate.content)
    guard let body = outer.next(0x30) else { return nil }
    var tbs = DERReader(body.content)
    if tbs.peek == 0xA0 { _ = tbs.next() }
    guard tbs.next(0x02) != nil, tbs.next(0x30) != nil, let issuer = tbs.next(0x30), let validity = tbs.next(0x30),
          tbs.next(0x30) != nil, tbs.next(0x30) != nil else { return nil }
    var dates = DERReader(validity.content)
    guard let from = dates.next().flatMap(Self.date), let until = dates.next().flatMap(Self.date) else { return nil }
    var signsIn = true
    while let field = tbs.next() {
      guard field.tag == 0xA3 else { continue }
      var wrapper = DERReader(field.content)
      guard let list = wrapper.next(0x30) else { return nil }
      var extensions = DERReader(list.content)
      while !extensions.isAtEnd {
        guard let item = extensions.next(0x30) else { return nil }
        var parts = DERReader(item.content)
        guard let id = parts.next(0x06) else { return nil }
        if parts.peek == 0x01 { _ = parts.next() }  // critical
        guard let value = parts.next(0x04) else { return nil }
        if id.content == Self.keyUsage {
          guard let allowed = Self.signs(value.content) else { return nil }
          signsIn = signsIn && allowed
        } else if id.content == Self.extendedKeyUsage {
          guard let allowed = Self.authenticates(value.content) else { return nil }
          signsIn = signsIn && allowed
        }
      }
    }
    guard tbs.isAtEnd else { return nil }
    self.init(issuer: issuer.whole, notBefore: from, notAfter: until, signsIn: signsIn)
  }

  /// `name` (a Name's DER) as Chromium compares names (RFC 5280 7.1, `bssl::NormalizeName`): its attributes, with the
  /// letter case, extra spaces and string type of their text set aside. Nil when it can't be read.
  static func normalized(_ name: Data) -> [[Data]]? {
    var file = DERReader(name)
    guard let sequence = file.next(0x30) else { return nil }
    var sets = DERReader(sequence.content)
    var result: [[Data]] = []
    while !sets.isAtEnd {
      guard let set = sets.next(0x31) else { return nil }
      var items = DERReader(set.content)
      var attributes: [Data] = []
      while !items.isAtEnd {
        guard let item = items.next(0x30) else { return nil }
        var parts = DERReader(item.content)
        guard let type = parts.next(0x06), let value = parts.next(), parts.isAtEnd else { return nil }
        if [0x0C, 0x13, 0x16, 0x1C, 0x1E].contains(value.tag) {
          guard let text = plainText(value) else { return nil }
          attributes.append(type.whole + [0x0C] + text)
        } else {
          attributes.append(type.whole + [value.tag] + value.content)
        }
      }
      guard !attributes.isEmpty else { return nil }
      result.append(attributes.sorted { $0.lexicographicallyPrecedes($1) })
    }
    return result
  }

  /// A string's text in UTF-8, ASCII letters small, spaces at its ends dropped and runs of them made one.
  private static func plainText(_ value: DERReader.Field) -> Data? {
    let bytes: [UInt8]
    switch value.tag {
    case 0x1E, 0x1C:  // BMPString, UniversalString
      guard let text = String(data: value.content, encoding: value.tag == 0x1E ? .utf16BigEndian : .utf32BigEndian) else { return nil }
      bytes = Array(text.utf8)
    default: bytes = Array(value.content)
    }
    let words = bytes.split(separator: 0x20).map { $0.map { (0x41...0x5A).contains($0) ? $0 + 0x20 : $0 } }
    let allowed: (UInt8) -> Bool
    switch value.tag {
    case 0x13: allowed = { (0x61...0x7A).contains($0) || (0x27...0x3A).contains($0) || $0 == 0x3D || $0 == 0x3F }  // PrintableString
    case 0x16: allowed = { $0 < 0x80 }  // IA5String
    default: allowed = { _ in true }
    }
    guard words.allSatisfy({ $0.allSatisfy(allowed) }) else { return nil }
    return Data(words.joined(separator: [0x20]))
  }

  private static let keyUsage = Data([0x55, 0x1D, 0x0F])
  private static let extendedKeyUsage = Data([0x55, 0x1D, 0x25])
  private static let anyUse = Data([0x55, 0x1D, 0x25, 0x00])
  private static let clientAuthentication = Data([0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02])

  /// KeyUsage ::= BIT STRING, whose first bit is digitalSignature.
  private static func signs(_ value: Data) -> Bool? {
    var reader = DERReader(value)
    guard let bits = reader.next(0x03), bits.content.count >= 1 else { return nil }
    return bits.content.count > 1 && bits.content[bits.content.startIndex + 1] & 0x80 != 0
  }

  /// ExtKeyUsageSyntax ::= SEQUENCE OF OBJECT IDENTIFIER
  private static func authenticates(_ value: Data) -> Bool? {
    var reader = DERReader(value)
    guard let list = reader.next(0x30) else { return nil }
    var uses = DERReader(list.content)
    var found = false
    while !uses.isAtEnd {
      guard let use = uses.next(0x06) else { return nil }
      if use.content == anyUse || use.content == clientAuthentication { found = true }
    }
    return found
  }

  /// UTCTime (YYMMDDHHMMSSZ, 1950 to 2049) or GeneralizedTime (YYYYMMDDHHMMSSZ).
  private static func date(_ field: DERReader.Field) -> Date? {
    guard var text = String(data: field.content, encoding: .ascii), text.hasSuffix("Z") else { return nil }
    if field.tag == 0x17, text.count == 13, let year = Int(text.prefix(2)) {
      text = (year < 50 ? "20" : "19") + text
    } else if field.tag != 0x18 || text.count != 15 {
      return nil
    }
    let digits = text.dropLast().map { $0.wholeNumberValue ?? -1 }
    guard digits.count == 14, !digits.contains(-1) else { return nil }
    func number(_ range: Range<Int>) -> Int { digits[range].reduce(0) { $0 * 10 + $1 } }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar.date(from: DateComponents(year: number(0..<4), month: number(4..<6), day: number(6..<8), hour: number(8..<10),
                                              minute: number(10..<12), second: number(12..<14)))
  }
}

/// Chromium's rule for which certificates a server is offered, and in what order (`net/ssl/client_cert_store_mac.cc`,
/// `client_cert_identity_mac.cc`), for WebKit pages, whose engine leaves the choice to the app. A Chromium page's come
/// filtered and sorted from Chromium.
public enum ClientCertificateFilter {
  public struct Candidate: Equatable, Sendable {
    public let der: Data
    /// The certificates that issued it (DER, its own issuer's first), as far as the keychain knows them.
    public let issuers: [Data]

    public init(der: Data, issuers: [Data] = []) {
      self.der = der
      self.issuers = issuers
    }
  }

  /// The indexes of `candidates` to offer, in order. `authorities`: the encoded names the server accepts (empty: any).
  /// `preferred`: the keychain's certificate for this site (Keychain Access's identity preference), offered first when it
  /// matches.
  public static func offered(_ candidates: [Candidate], authorities: [Data], preferred: Data? = nil, now: Date = Date()) -> [Int] {
    struct Match {
      let index: Int
      let facts: ClientCertificateFacts
      let chain: Int
    }
    let accepted = Set(authorities.compactMap(ClientCertificateFacts.normalized))
    func isAccepted(_ certificates: [Data]) -> Bool {
      for der in certificates {
        guard let issuer = ClientCertificateFacts(der: der).flatMap({ ClientCertificateFacts.normalized($0.issuer) }) else { return false }
        if accepted.contains(issuer) { return true }
      }
      return false
    }
    var seen: Set<Data> = []
    var matches: [Match] = []
    for (index, candidate) in candidates.enumerated() {
      guard let facts = ClientCertificateFacts(der: candidate.der), facts.signsIn, facts.notAfter >= now else { continue }
      guard authorities.isEmpty || isAccepted([candidate.der] + candidate.issuers) else { continue }
      guard seen.insert(candidate.der).inserted else { continue }
      matches.append(Match(index: index, facts: facts, chain: candidate.issuers.count))
    }
    let sorted = matches.enumerated().sorted { a, b in
      let (x, y) = (a.element, b.element)
      let first = candidates[x.index].der == preferred, second = candidates[y.index].der == preferred
      if first != second { return first }
      let valid = x.facts.notBefore <= now, other = y.facts.notBefore <= now
      if valid != other { return valid }
      if x.facts.notAfter != y.facts.notAfter { return x.facts.notAfter > y.facts.notAfter }
      if x.facts.notBefore != y.facts.notBefore { return x.facts.notBefore > y.facts.notBefore }
      if x.chain != y.chain { return x.chain < y.chain }
      return a.offset < b.offset
    }
    return sorted.map(\.element.index)
  }
}

/// Reads DER one field at a time; a length past the end reads nothing.
struct DERReader {
  struct Field {
    let tag: UInt8
    let content: Data
    /// Its tag and length too.
    let whole: Data
  }

  private var rest: Data

  init(_ data: Data) { rest = Data(data) }

  var isAtEnd: Bool { rest.isEmpty }
  var peek: UInt8? { rest.first }

  mutating func next(_ tag: UInt8) -> Field? {
    guard peek == tag else { return nil }
    return next()
  }

  mutating func next() -> Field? {
    let bytes = [UInt8](rest.prefix(6))
    guard bytes.count >= 2 else { return nil }
    var header = 2, length = Int(bytes[1])
    if length >= 0x80 {
      let count = length - 0x80
      guard (1...4).contains(count), bytes.count >= 2 + count else { return nil }
      length = bytes[2..<(2 + count)].reduce(0) { $0 << 8 | Int($1) }
      header += count
    }
    guard rest.count >= header + length else { return nil }
    let whole = Data(rest.prefix(header + length))
    rest = Data(rest.dropFirst(header + length))
    return Field(tag: bytes[0], content: Data(whole.dropFirst(header)), whole: whole)
  }
}
