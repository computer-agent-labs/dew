import XCTest
@testable import DewCore

/// What a page says about its connection (`ConnectionStatus`): the "Not secure" tag in its title pill, and the
/// Connection line in its site's settings.
final class ConnectionStatusTests: XCTestCase {
  private let secure = PageConnection(encrypted: true)

  /// Which pages carry the tag: plain http to a host on the internet, and https someone continued to past a certificate
  /// warning. Never this Mac, Dew's own pages, or a page whose warning already says it.
  func testTag() {
    let rows: [(String, String?, Bool, Bool, ConnectionStatus.Tag?)] = [
      ("http site", "http://example.com/a", false, false, .notSecure),
      ("http site, warning showing", "http://example.com/", false, true, nil),
      ("https valid", "https://example.com/", false, false, nil),
      ("https continued past its warning", "https://example.com/", true, false, .certificateError),
      ("https, its warning showing", "https://example.com/", true, true, nil),
      ("http localhost", "http://localhost:8080/", false, false, nil),
      ("http *.localhost", "http://app.localhost/", false, false, nil),
      ("http 127.0.0.1", "http://127.0.0.1:3000/", false, false, nil),
      ("http ::1", "http://[::1]:3000/", false, false, nil),
      ("http 127 lookalike", "http://127.evil.com/", false, false, .notSecure),
      ("http LAN", "http://192.168.1.4/", false, false, .notSecure),
      ("Dew page", "dew://settings", false, false, nil),
      ("file", "file:///tmp/a.html", false, false, nil),
      ("about", "about:blank", false, false, nil),
      ("no URL", nil, false, false, nil),
    ]
    for (label, url, passed, warning, want) in rows {
      let got = ConnectionStatus.tag(url: url.flatMap(URL.init(string:)), passedCertificateError: passed, showsWarning: warning)
      XCTAssertEqual(got, want, label)
    }
  }

  /// The Connection line for each kind of page, from its address and what its engine says.
  func testStatus() {
    let rows: [(String, String, PageConnection?, Int?, ConnectionStatus?)] = [
      ("https valid", "https://example.com/", secure, nil, .secure(issuer: "Example CA")),
      // Nothing to say rather than a claim: before the engine knows anything, and on an engine's own error page at an
      // https address (a load that never reached the server).
      ("https, engine has nothing yet", "https://example.com/", nil, nil, nil),
      ("https, not encrypted (a failed load's error page)", "https://example.com/", PageConnection(encrypted: false), nil, nil),
      ("https mixed", "https://example.com/", PageConnection(encrypted: true, mixedContent: true), nil, .mixed),
      ("https continued past its warning", "https://example.com/",
       PageConnection(encrypted: true, certificateError: true, mixedContent: true), nil, .passedCertificateError),
      ("https warning showing", "https://example.com/", nil, -202, .certificateWarning(code: -202)),
      ("http site", "http://example.com/", nil, nil, .notSecure(host: "example.com")),
      ("http localhost", "http://localhost:8080/", nil, nil, .local),
      ("Dew page", "dew://history", nil, nil, nil),
      ("file", "file:///tmp/a.html", nil, nil, nil),
    ]
    for (label, url, connection, code, want) in rows {
      let got = ConnectionStatus.of(url: URL(string: url), connection: connection, warningCode: code, issuer: "Example CA")
      XCTAssertEqual(got, want, label)
    }
    // The warning for a site with no secure connection, at its http address or the https one it tried first.
    for url in ["http://example.com/", "https://example.com/"] {
      XCTAssertEqual(ConnectionStatus.of(url: URL(string: url), connection: nil, insecureSiteWarning: true),
                     .insecureSiteWarning(host: "example.com"), url)
    }
  }

  /// The http line says what the http warning says, so the two agree; a certificate line names what's wrong with it, in
  /// the failure color, and offers the certificate.
  func testLineWords() {
    let http = ConnectionStatus.notSecure(host: "example.com")
    XCTAssertEqual(http.title, "This site isn't secure")
    XCTAssertEqual(http.detail,
                   "example.com doesn't support a secure connection, so others on your network could see or change what you send.")
    XCTAssertFalse(http.isAlert)
    XCTAssertFalse(http.hasCertificate)

    let warning = ConnectionStatus.insecureSiteWarning(host: "example.com")
    XCTAssertEqual(warning.title, "Not secure")
    XCTAssertEqual(warning.detail, http.detail)
    XCTAssertFalse(warning.isAlert)
    XCTAssertFalse(warning.hasCertificate)

    XCTAssertEqual(ConnectionStatus.certificateWarning(code: -201).detail, "Its certificate has expired or isn't valid yet.")
    XCTAssertEqual(ConnectionStatus.certificateWarning(code: -299).detail, "Its certificate isn't valid.")
    XCTAssertTrue(ConnectionStatus.certificateWarning(code: -202).isAlert)
    XCTAssertTrue(ConnectionStatus.passedCertificateError.isAlert)
    XCTAssertTrue(ConnectionStatus.passedCertificateError.hasCertificate)

    XCTAssertEqual(ConnectionStatus.secure(issuer: nil).detail, "Its certificate is valid.")
    XCTAssertFalse(ConnectionStatus.secure(issuer: nil).isAlert)
  }
}
