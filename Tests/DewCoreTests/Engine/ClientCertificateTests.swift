import XCTest
@testable import DewCore

/// Which certificates a server that asks for one is offered (`ClientCertificateFilter`), and the person's answers, kept
/// by server, port and profile until Dew quits (`ClientCertificateChoices`, `TabRuntime`).
@MainActor
final class ClientCertificateTests: XCTestCase {
  // MARK: Which are offered

  private let now = Date(timeIntervalSince1970: 1_800_000_000)  // 2027-01-15
  private let day: TimeInterval = 86400

  func testACertificateAsOpenSSLWritesItIsRead() throws {
    let der = try XCTUnwrap(Data(base64Encoded: """
      MIIBlzCCAT2gAwIBAgIBBzAKBggqhkjOPQQDAjAqMQ0wCwYDVQQKDARBY21lMRkwFwYDVQQDDBBBY21lIEVtcGxveWVlIENBMB4XDTI2MTIzMD\
      E3NDQ0OVoXDTI3MTAyNjE3NDQ0OVowJTENMAsGA1UECgwEQWNtZTEUMBIGA1UEAwwLQWxleCBSaXZlcmEwWTATBgcqhkjOPQIBBggqhkjOPQMB\
      BwNCAAROAHZGV10bjQe424PhGigsyi/s7/JhJrCC4XJo2rXwJIQgwsM2Smk8c//24O2e1GgDLzaA7lNRfW5+Al+BJJP2o1kwVzAJBgNVHRMEAj\
      AAMA4GA1UdDwEB/wQEAwIFoDAdBgNVHSUEFjAUBggrBgEFBQcDBAYIKwYBBQUHAwIwGwYDVR0RBBQwEoEQYWxleEBleGFtcGxlLmNvbTAKBggq\
      hkjOPQQDAgNIADBFAiEA3oYb3YItkuh2eFBOJYp//KKfNnwEd54m54M/ZSM0mkECIBKej8/VZnRCciK0nmjeP+FChLWhs9XFJ5JagBDfdLOM
      """))
    let facts = try XCTUnwrap(ClientCertificateFacts(der: der))
    XCTAssertTrue(facts.signsIn, "digital signature, and client authentication among its uses")
    XCTAssertEqual(facts.notBefore, ISO8601DateFormatter().date(from: "2026-12-30T17:44:49Z"))
    XCTAssertEqual(facts.notAfter, ISO8601DateFormatter().date(from: "2027-10-26T17:44:49Z"))
    XCTAssertTrue(facts.issuer.range(of: Data("Acme Employee CA".utf8)) != nil)
    for length in [0, 1, 40, der.count / 2, der.count - 1] {
      XCTAssertNil(ClientCertificateFacts(der: der.prefix(length)), "cut at \(length)")
    }
  }

  func testOnlyCertificatesThatCanSignInAndTheServerAcceptsAreOffered() {
    let signature: [UInt8] = [0x03, 0x02, 0x07, 0x80], encipherment: [UInt8] = [0x03, 0x02, 0x05, 0x20]
    let client: [UInt8] = [0x2B, 6, 1, 5, 5, 7, 3, 2], mail: [UInt8] = [0x2B, 6, 1, 5, 5, 7, 3, 4], any: [UInt8] = [0x55, 0x1D, 0x25, 0x00]
    let rows: [(label: String, der: Data, issuers: [Data], authorities: [String], offered: Bool)] = [
      ("no usage in it", make(), [], [], true),
      ("digital signature", make(usage: signature), [], [], true),
      ("another key usage only", make(usage: encipherment), [], [], false),
      ("a key usage that can't be read", make(usage: [0x04, 0x00]), [], [], false),
      ("client authentication", make(uses: [mail, client]), [], [], true),
      ("any use", make(uses: [any]), [], [], true),
      ("mail only", make(uses: [mail]), [], [], false),
      ("expired", make(from: -20, until: -1), [], [], false),
      ("not valid yet", make(from: 5, until: 20), [], [], true),
      ("its authority accepted", make(issuer: "A"), [], ["B", "A"], true),
      ("another authority", make(issuer: "A"), [], ["B"], false),
      ("an authority further up", make(issuer: "A"), [make(issuer: "Root")], ["Root"], true),
      ("not a certificate", Data([1, 2, 3]), [], [], false),
    ]
    for row in rows {
      let offered = ClientCertificateFilter.offered([.init(der: row.der, issuers: row.issuers)], authorities: row.authorities.map(name), now: now)
      XCTAssertEqual(offered, row.offered ? [0] : [], row.label)
    }
  }

  func testAuthoritiesAreComparedAsChromiumDoes() {
    let organization = (Data([0x55, 0x04, 0x0A]), UInt8(0x0C), Data("Acme".utf8))
    func common(_ tag: UInt8, _ text: Data) -> (Data, UInt8, Data) { (Data([0x55, 0x04, 0x03]), tag, text) }
    let issuer = [[organization], [common(0x0C, Data("Acme Employee CA".utf8))]]
    let rows: [(label: String, authority: [[(Data, UInt8, Data)]], offered: Bool)] = [
      ("another string type", [[organization], [common(0x13, Data("Acme Employee CA".utf8))]], true),
      ("another case", [[organization], [common(0x0C, Data("ACME employee ca".utf8))]], true),
      ("extra spaces", [[organization], [common(0x0C, Data("  Acme  Employee CA ".utf8))]], true),
      ("16-bit text", [[organization], [common(0x1E, "Acme Employee CA".data(using: .utf16BigEndian)!)]], true),
      ("another name", [[organization], [common(0x0C, Data("Acme EmployeeCA".utf8))]], false),
      ("another order", [[common(0x0C, Data("Acme Employee CA".utf8))], [organization]], false),
      ("in one set", [[organization, common(0x0C, Data("Acme Employee CA".utf8))]], false),
      ("characters its type can't have", [[organization], [common(0x13, Data("Acme Employee CA@".utf8))]], false),
      ("a type compared as it is", [[organization], [common(0x14, Data("Acme Employee CA".utf8))]], false),
    ]
    for row in rows {
      XCTAssertEqual(ClientCertificateFilter.offered([.init(der: make(issuerName: name(issuer)))], authorities: [name(row.authority)], now: now),
                     row.offered ? [0] : [], row.label)
    }
    let pair = [organization, common(0x0C, Data("CA".utf8))]
    XCTAssertEqual(ClientCertificateFilter.offered([.init(der: make(issuerName: name([pair])))], authorities: [name([pair.reversed()])], now: now), [0],
                   "a set has no order")
    XCTAssertEqual(ClientCertificateFilter.offered([.init(der: make())], authorities: [Data([1, 2])], now: now), [], "one that can't be read isn't any")
  }

  func testTheyAreOfferedInChromiumsOrder() {
    let certificates: [(String, ClientCertificateFilter.Candidate)] = [
      ("not valid yet", .init(der: make(from: 5, until: 900))),
      ("expires soon", .init(der: make(until: 10))),
      ("expires late, long chain", .init(der: make(serial: 2, until: 300), issuers: [make(issuer: "x"), make(issuer: "y")])),
      ("expires late", .init(der: make(serial: 3, until: 300), issuers: [make(issuer: "x")])),
      ("expires late, newer", .init(der: make(from: -1, until: 300))),
      ("expires late again", .init(der: make(serial: 3, until: 300))),
    ]
    func order(preferred: Int? = nil) -> [String] {
      ClientCertificateFilter.offered(certificates.map(\.1), authorities: [], preferred: preferred.map { certificates[$0].1.der }, now: now)
        .map { certificates[$0].0 }
    }
    XCTAssertEqual(order(), ["expires late, newer", "expires late", "expires late, long chain", "expires soon", "not valid yet"],
                   "the same certificate twice is offered once")
    XCTAssertEqual(order(preferred: 1).first, "expires soon", "the keychain's own pick for the site leads")
  }

  // MARK: What's remembered

  private let one = Data([1]), two = Data([2])

  func testAnAnswerIsKeptByServerPortAndProfile() throws {
    for index in [Int?.some(1), nil] {
      let choices = ClientCertificateChoices()
      let first = request("portal.test")
      try XCTUnwrap(ask(choices, first)).choose(index)
      XCTAssertEqual(first.answers, [index])
      let again = request("PORTAL.test")
      XCTAssertNil(ask(choices, again, page: 2), "answered with no card, Cancel as much as a certificate")
      XCTAssertEqual(again.answers, [index])
      let rows: [(String, Asked, ProfileKind)] = [
        ("another port", request("portal.test", port: 8443), .shared),
        ("another host", request("www.portal.test"), .shared),
        ("a proxy of that name", request("portal.test", isProxy: true), .shared),
        ("separate cookies", request("portal.test"), .isolated(id: "w")),
        ("a private page", request("portal.test"), .incognito(id: "p")),
      ]
      for (label, other, profile) in rows {
        XCTAssertNotNil(ask(choices, other, profile: profile, page: 3), label)
        XCTAssertEqual(other.answers, [], label)
      }
    }
  }

  func testOnePagesRequestsShareACardAndAnAnswerSettlesOtherPagesCards() throws {
    let choices = ClientCertificateChoices()
    let first = request("a.test"), second = request("a.test"), other = request("a.test")
    let card = try XCTUnwrap(ask(choices, first))
    XCTAssertNil(ask(choices, second), "its favicon, say: the card up already is for it too")
    let otherCard = try XCTUnwrap(ask(choices, other, page: 2))
    var closed: [Int] = []
    card.onClose = { closed.append(1) }
    otherCard.onClose = { closed.append(2) }
    card.choose(0)
    XCTAssertEqual([first, second, other].map(\.answers), [[0], [0], [0]])
    XCTAssertEqual(closed.sorted(), [1, 2])
    otherCard.choose(nil)
    XCTAssertEqual(other.answers, [0], "answered once")
    XCTAssertEqual(choices.status(of: card.server)?.answer, .certificate(one), "what the server got, not what a card left over says")
  }

  func testAChosenCertificateThatIsNoLongerOfferedIsAskedAboutAgain() throws {
    let choices = ClientCertificateChoices()
    try XCTUnwrap(ask(choices, request("a.test"))).choose(1)
    let moved = request("a.test", certificates: [two, one])
    XCTAssertNil(ask(choices, moved))
    XCTAssertEqual(moved.answers, [0], "the same certificate, wherever it's listed")
    XCTAssertNotNil(ask(choices, request("a.test", certificates: [one])), "gone from the keychain")
  }

  func testWithNothingMatchingNothingIsAskedUntilTheKeychainMayHaveChanged() {
    let choices = ClientCertificateChoices()
    let nothing = request("a.test", certificates: [])
    XCTAssertNil(ask(choices, nothing))
    XCTAssertEqual(nothing.answers, [nil])
    let server = ClientCertificateChoices.Server(profile: .shared, host: "a.test", port: 443)
    XCTAssertEqual(choices.status(of: server), .init(answer: .withoutOne, canChoose: false))
    XCTAssertFalse(choices.mustForget(before: URL(string: "https://a.test/")!, profile: .shared), "its connections stay")
    choices.keychainMayHaveChanged()
    XCTAssertFalse(choices.mustForget(before: URL(string: "https://b.test/")!, profile: .shared))
    XCTAssertFalse(choices.mustForget(before: URL(string: "https://a.test/")!, profile: .isolated(id: "w")))
    XCTAssertTrue(choices.mustForget(before: URL(string: "https://a.test/")!, profile: .shared))
    XCTAssertFalse(choices.mustForget(before: URL(string: "https://a.test/")!, profile: .shared), "once")
    XCTAssertNotNil(ask(choices, request("a.test")), "a certificate was added since")
  }

  func testAServerHasOpenedOnlyWithTheAnswerItHas() throws {
    let choices = ClientCertificateChoices()
    let server = ClientCertificateChoices.Server(profile: .shared, host: "a.test", port: 443)
    choices.pageOpened(from: server)
    XCTAssertNil(choices.status(of: server), "it never asked")
    try XCTUnwrap(ask(choices, request("a.test"))).choose(nil)
    XCTAssertEqual(choices.status(of: server)?.hasOpened, false)
    choices.pageOpened(from: server)
    XCTAssertEqual(choices.status(of: server)?.hasOpened, true)
    choices.forget(server)
    try XCTUnwrap(ask(choices, request("a.test"))).choose(0)
    XCTAssertEqual(choices.status(of: server)?.hasOpened, false, "another answer")
  }

  func testAPageThatGoesTakesItsCardAndNothingIsRemembered() throws {
    let choices = ClientCertificateChoices()
    let gone = request("a.test")
    XCTAssertNotNil(ask(choices, gone))
    choices.pageGone(ObjectIdentifier(page(1)))
    XCTAssertEqual(gone.answers, [nil])
    XCTAssertTrue(choices.mustForget(before: URL(string: "https://a.test/x")!, profile: .shared))
    XCTAssertNotNil(ask(choices, request("a.test")), "asked the next time")
  }

  func testAPageOnItsWayToTheServerThatAsksKeepsItsCard() throws {
    let choices = ClientCertificateChoices()
    let early = request("a.test"), other = request("b.test")
    let question = try XCTUnwrap(ask(choices, early))
    XCTAssertNotNil(ask(choices, other))
    choices.pageGone(ObjectIdentifier(page(1)), for: .init(profile: .shared, url: URL(string: "https://a.test/x")))
    XCTAssertEqual(early.answers, [], "the server asked before the page said it goes there")
    XCTAssertEqual(other.answers, [nil])
    let main = request("a.test")
    XCTAssertNil(ask(choices, main), "the same card")
    question.choose(1)
    XCTAssertEqual([early.answers, main.answers], [[1], [1]])
  }

  func testForgettingAServerAsksThereAgainAndAPrivateSessionsAnswersGoWithIt() throws {
    let choices = ClientCertificateChoices()
    let servers = ["a.test", "b.test"].map { ClientCertificateChoices.Server(profile: .shared, host: $0, port: 443) }
    for server in servers { try XCTUnwrap(ask(choices, request(server.host))).choose(0) }
    choices.forget(servers[0])
    XCTAssertNotNil(ask(choices, request("a.test")))
    XCTAssertNil(ask(choices, request("b.test")), "the others are kept")
    let session = ProfileKind.incognito(id: "p")
    try XCTUnwrap(ask(choices, request("a.test"), profile: session)).choose(0)
    choices.sessionEnded(session)
    XCTAssertNil(choices.status(of: .init(profile: session, host: "a.test", port: 443)))
    XCTAssertNotNil(ask(choices, request("a.test"), profile: session))
  }

  func testAPagesServerIsItsAddresss() {
    let rows: [(String, String?, Int)] = [
      ("https://Portal.test/x", "portal.test", 443), ("https://portal.test:8443/", "portal.test", 8443),
      ("https://[::1]:9000/", "::1", 9000), ("http://portal.test/", nil, 0), ("about:blank", nil, 0),
    ]
    for (address, host, port) in rows {
      let server = ClientCertificateChoices.Server(profile: .shared, url: URL(string: address))
      XCTAssertEqual(server?.host, host, address)
      if host != nil { XCTAssertEqual(server?.port, port, address) }
    }
  }

  // MARK: Helpers

  private final class Asked: ClientCertificateRequest {
    let host: String, port: Int, isProxy: Bool, certificates: [Data]
    private(set) var answers: [Int?] = []
    init(host: String, port: Int, isProxy: Bool, certificates: [Data]) {
      self.host = host; self.port = port; self.isProxy = isProxy; self.certificates = certificates
    }
    func respond(selectedIndex: Int?) { answers.append(selectedIndex) }
  }

  private func request(_ host: String, port: Int = 443, isProxy: Bool = false, certificates: [Data]? = nil) -> Asked {
    Asked(host: host, port: port, isProxy: isProxy, certificates: certificates ?? [one, two])
  }

  private var pages: [Int: NSObject] = [:]
  private func page(_ number: Int) -> NSObject {
    if pages[number] == nil { pages[number] = NSObject() }
    return pages[number]!
  }

  private func ask(_ choices: ClientCertificateChoices, _ request: Asked, profile: ProfileKind = .shared, page number: Int = 1) -> ClientCertificateQuestion? {
    choices.ask(request, profile: profile, browser: ObjectIdentifier(page(number)))
  }

  private func field(_ tag: UInt8, _ content: Data) -> Data {
    let count = content.count
    let length: [UInt8] = count < 0x80 ? [UInt8(count)] : [0x82, UInt8(count >> 8), UInt8(count & 0xFF)]
    return Data([tag] + length) + content
  }

  /// Name ::= SEQUENCE { SET { SEQUENCE { commonName, UTF8String } } }
  private func name(_ text: String) -> Data {
    name([[(Data([0x55, 0x04, 0x03]), 0x0C, Data(text.utf8))]])
  }

  private func name(_ sets: [[(type: Data, tag: UInt8, text: Data)]]) -> Data {
    field(0x30, sets.reduce(Data()) { all, set in
      all + field(0x31, set.reduce(Data()) { $0 + field(0x30, field(0x06, $1.type) + field($1.tag, $1.text)) })
    })
  }

  /// A certificate with the fields that matter here, its days counted from `now`.
  private func make(issuer: String = "A", serial: UInt8 = 1, from: Double = -10, until: Double = 100, usage: [UInt8]? = nil,
                    uses: [[UInt8]]? = nil, issuerName: Data? = nil) -> Data {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "UTC")
    format.dateFormat = "yyyyMMddHHmmss'Z'"
    func date(_ days: Double) -> Data { field(0x18, Data(format.string(from: now + days * day).utf8)) }
    var extensions = Data()
    if let usage { extensions += field(0x30, field(0x06, Data([0x55, 0x1D, 0x0F])) + field(0x01, Data([0xFF])) + field(0x04, Data(usage))) }
    if let uses {
      let list = uses.reduce(Data()) { $0 + field(0x06, Data($1)) }
      extensions += field(0x30, field(0x06, Data([0x55, 0x1D, 0x25])) + field(0x04, field(0x30, list)))
    }
    var body = field(0xA0, field(0x02, Data([2]))) + field(0x02, Data([serial])) + field(0x30, Data()) + (issuerName ?? name(issuer))
    body += field(0x30, date(from) + date(until)) + name("Alex") + field(0x30, Data())
    if !extensions.isEmpty { body += field(0xA3, field(0x30, extensions)) }
    return field(0x30, field(0x30, body) + field(0x30, Data()) + field(0x03, Data([0])))
  }
}
