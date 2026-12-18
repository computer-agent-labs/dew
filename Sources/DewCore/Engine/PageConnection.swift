import Foundation

/// How a page's main document reached Dew, read from its engine when asked (`BrowserHandle.connection()`): whether it
/// came over an encrypted connection, whether that connection's certificate had an error the person continued past,
/// whether parts of the page load without encryption, and the server's certificates (DER, the server's own first, then
/// the ones that issued it).
public struct PageConnection {
  public var encrypted: Bool
  public var certificateError: Bool
  public var mixedContent: Bool
  public var certificates: [Data]

  public init(encrypted: Bool, certificateError: Bool = false, mixedContent: Bool = false, certificates: [Data] = []) {
    self.encrypted = encrypted
    self.certificateError = certificateError
    self.mixedContent = mixedContent
    self.certificates = certificates
  }
}

/// What a page says about its connection: the "Not secure" tag in its title pill and the Connection line in its
/// site's settings. Only pages that aren't secure carry a tag; every http or https page has a line.
public enum ConnectionStatus: Equatable, Sendable {
  /// https, its certificate valid, everything on it loaded securely. `issuer`: who verified it, when known.
  case secure(issuer: String?)
  /// https with parts of the page loaded over http.
  case mixed
  /// https whose certificate isn't valid and the person continued past its warning.
  case passedCertificateError
  /// The certificate warning is showing: `code` is its error (Chromium's net error code).
  case certificateWarning(code: Int)
  /// The warning for a site with no secure connection is showing (`LoadError.httpsFirst`): its address was turned away.
  case insecureSiteWarning(host: String)
  /// Plain http to a host on the internet.
  case notSecure(host: String)
  /// Plain http to this Mac (localhost, 127.0.0.1, ::1, *.localhost): a secure context, as Chrome treats it.
  case local

  /// The tag in the title pill, for a page that isn't secure.
  public enum Tag: Equatable, Sendable {
    /// Plain http: neutral ink.
    case notSecure
    /// Continued past a certificate warning: the failure color.
    case certificateError

    /// The tag's words (design rule W5: a word or two).
    public static let words = "Not secure"
  }

  /// The status of a page at `url`. `connection`: the engine's, when it has one. `warningCode`: the certificate error the
  /// page's warning shows, when it shows one. `insecureSiteWarning`: the page shows the warning for a site with no secure
  /// connection. Nil for an address with no connection to speak of (Dew's own pages, file:, extension pages, about:).
  public static func of(url: URL?, connection: PageConnection?, warningCode: Int? = nil, insecureSiteWarning: Bool = false,
                        issuer: String? = nil) -> ConnectionStatus? {
    guard let url, let scheme = url.scheme?.lowercased(), let host = url.host(), !host.isEmpty else { return nil }
    if let warningCode { return .certificateWarning(code: warningCode) }
    if insecureSiteWarning, ["http", "https"].contains(scheme) { return .insecureSiteWarning(host: host) }
    switch scheme {
    case "https", "wss":
      // Nothing known yet, or no encrypted connection at an https address (an engine's own error page there): nothing
      // to say about the site, rather than calling it secure, or saying it has no secure connection.
      guard let connection, connection.encrypted else { return nil }
      if connection.certificateError { return .passedCertificateError }
      return connection.mixedContent ? .mixed : .secure(issuer: issuer)
    case "http", "ws":
      return isLocal(host) ? .local : .notSecure(host: host)
    default:
      return nil
    }
  }

  /// The pill's tag for a page at `url`, from what its state says (no engine call). `passedCertificateError`: its
  /// connection's certificate had an error the person continued past. `showsWarning`: a warning page shows (the
  /// certificate's, or the http one), which says it already: no tag beside it.
  public static func tag(url: URL?, passedCertificateError: Bool, showsWarning: Bool) -> Tag? {
    guard !showsWarning, let url, let scheme = url.scheme?.lowercased(), let host = url.host(), !host.isEmpty else { return nil }
    switch scheme {
    case "https", "wss": return passedCertificateError ? .certificateError : nil
    case "http", "ws": return isLocal(host) ? nil : .notSecure
    default: return nil
    }
  }

  /// A host on this Mac: Chrome treats http to it as a secure context and marks nothing.
  public static func isLocal(_ host: String) -> Bool {
    let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
    return h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || h.hasPrefix("127.")
      && h.split(separator: ".").count == 4 && h.split(separator: ".").allSatisfy { UInt8($0) != nil }
  }

  /// The line's title (13 pt).
  public var title: String {
    switch self {
    case .secure: return "Secure connection"
    case .mixed: return "Not fully secure"
    case .passedCertificateError, .certificateWarning, .insecureSiteWarning: return "Not secure"
    case .notSecure: return "This site isn't secure"
    case .local: return "Local connection"
    }
  }

  /// The line under it (12 pt, secondary): what it means for the person, in one sentence (design rule W6). The http
  /// ones are the http warning's own words, so the two say the same.
  public var detail: String {
    switch self {
    case let .secure(issuer): return issuer.map { "Verified by \($0)." } ?? "Its certificate is valid."
    case .mixed: return "Parts of this page load without encryption."
    case .passedCertificateError: return "Its certificate isn't valid. You chose to continue."
    case let .certificateWarning(code): return "Its certificate \(Self.certificateProblem(code))."
    case let .notSecure(host), let .insecureSiteWarning(host): return ErrorPageContent.insecureSiteDescription(host: host)
    case .local: return "This page is on your Mac."
    }
  }

  /// The line's title in the failure color: a certificate that isn't valid.
  public var isAlert: Bool {
    switch self {
    case .passedCertificateError, .certificateWarning: return true
    default: return false
    }
  }

  /// Whether there's a certificate to show (an https page, or the one its warning turned down).
  public var hasCertificate: Bool {
    switch self {
    case .notSecure, .insecureSiteWarning, .local: return false
    default: return true
    }
  }

  /// What's wrong with a certificate, after "Its certificate" (Chromium's net error codes; WebKit's map to them).
  static func certificateProblem(_ code: Int) -> String {
    switch code {
    case -200, -210: return "is for another site"  // ERR_CERT_COMMON_NAME_INVALID, ERR_CERT_NON_UNIQUE_NAME
    case -201: return "has expired or isn't valid yet"  // ERR_CERT_DATE_INVALID
    case -202: return "isn't from an issuer Dew trusts"  // ERR_CERT_AUTHORITY_INVALID
    case -206: return "was revoked"  // ERR_CERT_REVOKED
    case -208, -211: return "uses weak security"  // ERR_CERT_WEAK_SIGNATURE_ALGORITHM, ERR_CERT_WEAK_KEY
    default: return "isn't valid"
    }
  }
}
