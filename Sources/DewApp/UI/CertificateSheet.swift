import AppKit
import DewCore
import Security

/// What a page says about its connection right now (`ConnectionStatus`), with the certificates Show certificate shows:
/// the page's own (its engine's `connection()`), or the ones its certificate warning turned down (the runtime's).
@MainActor
struct PageConnectionReadout {
  let status: ConnectionStatus
  /// DER, the server's own first.
  let certificates: [Data]
  let host: String?

  /// Nil for a page with no connection to speak of (Dew's own pages, file:, extension pages), no browser, a page that
  /// failed to load (its error card shows: there's no connection to describe, only a certificate warning's or an insecure
  /// site's), or an https page its engine has nothing on yet.
  static func read(_ tab: BrowserTab, app: AppState) -> PageConnectionReadout? {
    guard !tab.isNativePage, let url = tab.url else { return nil }
    let browser = app.runtime.browser(for: tab)
    if let warning = app.runtime.shownCertificateWarning(on: tab) {
      guard let status = ConnectionStatus.of(url: url, connection: nil, warningCode: warning.code) else { return nil }
      return PageConnectionReadout(status: status, certificates: warning.certificates, host: url.host())
    }
    // The warning for a site with no secure connection: its words, and no certificate (there's none to show).
    if let error = tab.liveState.loadState.error, error.httpsFirst {
      let address = error.failedURL ?? url
      guard let status = ConnectionStatus.of(url: address, connection: nil, insecureSiteWarning: true) else { return nil }
      return PageConnectionReadout(status: status, certificates: [], host: address.host())
    }
    // Any other error card: the page never reached the server (refused, timed out, offline), so its engine's connection
    // is its own error page's, which says nothing about the site.
    if AgentErrorCard.shows(tab.liveState.loadState.error) { return nil }
    let connection = browser?.connection()
    let issuer = connection?.certificates.first.flatMap(CertificateNames.issuer(of:))
    guard let status = ConnectionStatus.of(url: url, connection: connection, issuer: issuer) else { return nil }
    return PageConnectionReadout(status: status, certificates: connection?.certificates ?? [], host: url.host())
  }

  /// There's a certificate to show.
  var canShowCertificate: Bool { status.hasCertificate && !certificates.isEmpty }
}

/// Names read from a certificate (DER).
enum CertificateNames {
  /// Whose it is, as Keychain Access names it.
  static func subject(of der: Data) -> String? {
    guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
          let name = SecCertificateCopySubjectSummary(certificate) as String?, !name.isEmpty else { return nil }
    return name
  }

  /// The authority that issued it by its own name ("Acme Employee CA"), else its organization: what tells one person's
  /// certificates apart.
  static func issuingAuthority(of der: Data) -> String? {
    guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
          let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1IssuerName] as CFArray, nil) as? [String: Any],
          let parts = (values[kSecOIDX509V1IssuerName as String] as? [String: Any])?[kSecPropertyKeyValue as String] as? [[String: Any]]
    else { return nil }
    func part(_ oid: CFString) -> String? {
      parts.first { $0[kSecPropertyKeyLabel as String] as? String == oid as String }?[kSecPropertyKeyValue as String] as? String
    }
    return part(kSecOIDCommonName) ?? part(kSecOIDOrganizationName)
  }

  static func expiry(of der: Data) -> Date? { ClientCertificateFacts(der: der)?.notAfter }

  /// Who issued it: the issuer's organization ("Let's Encrypt"), else its common name.
  static func issuer(of der: Data) -> String? {
    guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
          let values = SecCertificateCopyValues(certificate, [kSecOIDX509V1IssuerName] as CFArray, nil) as? [String: Any],
          let issuer = values[kSecOIDX509V1IssuerName as String] as? [String: Any],
          let parts = issuer[kSecPropertyKeyValue as String] as? [[String: Any]] else { return nil }
    func part(_ oid: CFString) -> String? {
      let value = parts.first { ($0[kSecPropertyKeyLabel as String] as? String) == oid as String }?[kSecPropertyKeyValue as String] as? String
      return value.flatMap { $0.isEmpty ? nil : $0 }
    }
    return part(kSecOIDOrganizationName) ?? part(kSecOIDCommonName)
  }
}

/// macOS's own certificate view in a sheet over a window (`CertificateSheetPanel`): the chain, each certificate's
/// subject, issuer, dates, names, key, extensions and fingerprints, and macOS's own verdict. What it shows is the
/// system's (design rule G1). Its trust settings are shown but can't be changed here: nobody marks a bad certificate
/// trusted for the whole Mac from a page. (Not macOS's `SFCertificatePanel`: its view exists only once it shows, too late
/// to make it read-only, and reading it at the wrong time crashes.)
@MainActor
enum CertificateSheet {
  /// The trust the sheet's chain comes from: one made from the page's certificates for its host, as an https server's is
  /// checked, without fetching anything from the network. Never the engine's own (WebKit's), which evaluating here
  /// would change, and could fetch with, on the main thread.
  static func trust(certificates: [Data], host: String?) -> SecTrust? {
    let chain = certificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    guard !chain.isEmpty else { return nil }
    var trust: SecTrust?
    let policy = SecPolicyCreateSSL(true, host as CFString?)
    guard SecTrustCreateWithCertificates(chain as CFArray, policy, &trust) == errSecSuccess, let trust else { return nil }
    SecTrustSetNetworkFetchAllowed(trust, false)
    return trust
  }

  /// The chain shown, the server's own first: as macOS builds it from `trust` (with the issuers it knows), else as the
  /// server sent it.
  static func chain(_ readout: PageConnectionReadout) -> [SecCertificate] {
    let sent = readout.certificates.compactMap { SecCertificateCreateWithData(nil, $0 as CFData) }
    guard let trust = trust(certificates: readout.certificates, host: readout.host) else { return sent }
    _ = SecTrustEvaluateWithError(trust, nil)
    let built = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
    return built.isEmpty ? sent : built
  }

  /// Shows `readout`'s certificate over `window` (over the sheet it already has, if any). Nothing when there's none.
  static func show(_ readout: PageConnectionReadout, over window: NSWindow) {
    guard readout.canShowCertificate else { return }
    let chain = chain(readout)
    guard !chain.isEmpty else { return }
    var host = window
    while let sheet = host.attachedSheet {
      if sheet is CertificateSheetPanel { return }  // already showing
      host = sheet
    }
    host.beginSheet(CertificateSheetPanel(chain: chain, host: readout.host))
  }
}

extension AppState {
  /// Command bar's Show certificate: the page's certificate over the window it shows in (a mini-window's own).
  func showCertificate(tabID: UUID) {
    guard let tab = library.tab(withID: tabID), let readout = PageConnectionReadout.read(tab, app: self),
          let window = runtime.browser(for: tab)?.view.window ?? window else { return }
    CertificateSheet.show(readout, over: window)
  }
}
