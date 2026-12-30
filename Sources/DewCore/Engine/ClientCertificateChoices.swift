import Foundation

/// Which certificate (or none) the person sends each server that asks for one: in memory, until Dew quits, by server and
/// port, in one profile. Both engines' questions are answered from here (`TabRuntime`), so an engine asking the same
/// server again (Chromium forgets its own answer when a server turns the connection down) shows no second card.
///
/// Nothing here goes to disk or syncs. A private page's answers go with its session (`sessionEnded`).
@MainActor
public final class ClientCertificateChoices {
  /// A server that asks, or a proxy, as one profile sees it.
  public struct Server: Hashable, Sendable {
    public let profile: ProfileKind
    public let host: String
    public let port: Int
    public let isProxy: Bool

    public init(profile: ProfileKind, host: String, port: Int, isProxy: Bool = false) {
      self.profile = profile
      // An address's host has an IPv6 address in brackets; the engines give it without.
      self.host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
      self.port = port
      self.isProxy = isProxy
    }

    /// The server a page's address is on; nil for one that never asks (http, Dew's own pages).
    public init?(profile: ProfileKind, url: URL?) {
      guard let url, ["https", "wss"].contains(url.scheme?.lowercased()), let host = url.host(), !host.isEmpty else { return nil }
      self.init(profile: profile, host: host, port: url.port ?? 443)
    }
  }

  public enum Answer: Hashable, Sendable {
    /// Its DER.
    case certificate(Data)
    /// Cancel: the server is told there's none.
    case withoutOne
  }

  /// What the site menu and the error page say of a server that asked.
  public struct Status: Equatable, Sendable {
    public let answer: Answer
    /// Something in the keychain matched when it last asked: choosing again shows the card.
    public let canChoose: Bool
    /// A page of it opened with this answer: a connection it drops later isn't about the certificate.
    public let hasOpened: Bool

    public init(answer: Answer, canChoose: Bool, hasOpened: Bool = false) {
      self.answer = answer
      self.canChoose = canChoose
      self.hasOpened = hasOpened
    }
  }

  private var answers: [Server: Answer] = [:]
  /// Every server that asked, and whether anything matched then.
  private var asked: [Server: Bool] = [:]
  /// Those a page opened from since their answer was last chosen.
  private var opened: Set<Server> = []
  /// Servers an engine was told "none" for without the person choosing it (a page nobody sees, a card that went with its
  /// page). The engine keeps that answer, so it's taken back before a page goes there again.
  private var unchosen: Set<Server> = []
  /// Servers nothing matched for: asked again only once the keychain may have changed (`keychainMayHaveChanged`), or every
  /// visit would start their connections afresh.
  private var unmatched: Set<Server> = []
  /// Cards not answered yet, oldest first.
  private var open: [ClientCertificateQuestion] = []

  public init() {}

  public func status(of server: Server) -> Status? {
    guard let matched = asked[server] else { return nil }
    return Status(answer: answers[server] ?? .withoutOne, canChoose: matched, hasOpened: opened.contains(server))
  }

  /// A server asks. Answered at once when the person chose for it already, or nothing matches; otherwise the question to
  /// show, or nil when `browser` has one open for this server (its answer is this request's too).
  public func ask(_ request: any ClientCertificateRequest, profile: ProfileKind, browser: ObjectIdentifier) -> ClientCertificateQuestion? {
    let server = Server(profile: profile, host: request.host, port: request.port, isProxy: request.isProxy)
    asked[server] = !request.certificates.isEmpty
    switch answers[server] {
    case .withoutOne?:
      request.respond(selectedIndex: nil)
      return nil
    case .certificate(let chosen)?:
      if let index = request.certificates.firstIndex(of: chosen) {
        request.respond(selectedIndex: index)
        return nil
      }
      // It left the keychain, or the server takes others now: asked again.
      answers[server] = nil
    case nil: break
    }
    guard !request.certificates.isEmpty else {
      unmatched.insert(server)
      request.respond(selectedIndex: nil)
      return nil
    }
    if let question = open.first(where: { $0.server == server && ($0.browser == browser || $0.borrower == browser) }) {
      question.requests.append(request)
      return nil
    }
    let question = ClientCertificateQuestion(server: server, browser: browser, request: request, choices: self)
    open.append(question)
    return question
  }

  /// The person's answer: the server's other open cards (another page's) are answered with it.
  /// A card whose question was answered or let go meanwhile changes nothing: its engine already has an answer.
  fileprivate func choose(_ answer: Answer, on question: ClientCertificateQuestion) {
    guard isOpen(question) else { return }
    let server = question.server
    answers[server] = answer
    opened.remove(server)
    unchosen.remove(server)
    unmatched.remove(server)
    let settled = open.filter { $0.server == server }
    open.removeAll { $0.server == server }
    settled.forEach { $0.settle(answer) }
  }

  /// `page` shows a card for `server` already, its own or one it borrowed.
  func isAsking(_ page: ObjectIdentifier, for server: Server) -> Bool {
    open.contains { $0.server == server && ($0.browser == page || $0.borrower == page) }
  }

  fileprivate func isOpen(_ question: ClientCertificateQuestion) -> Bool { open.contains { $0 === question } }

  fileprivate func dismissUnseen(_ question: ClientCertificateQuestion) {
    guard isOpen(question) else { return }
    open.removeAll { $0 === question }
    unchosen.insert(question.server)
    question.settle(.withoutOne)
  }

  /// `browser` closed, or goes to another page: its cards go, and nothing is remembered. `next`: where it goes, whose
  /// question stays: WebKit connects to a server, which asks, before it says the page goes there. A card it showed for a
  /// page loaded ahead waits with that page again; one another page shows for it is that page's own now.
  public func pageGone(_ browser: ObjectIdentifier, for next: Server? = nil) {
    for question in open where question.server != next {
      if question.borrower == browser {
        question.giveBack()
      } else if question.browser == browser, let borrower = question.borrower {
        (question.browser, question.borrower) = (borrower, nil)
      } else if question.browser == browser {
        dismissUnseen(question)
      }
    }
  }

  /// A page is about to load `url`: whether its engine must forget its answers in `profile` first, or it would never ask
  /// a server it was told "none" for without the person.
  public func mustForget(before url: URL, profile: ProfileKind) -> Bool {
    let server = Server(profile: profile, url: url)
    guard unchosen.contains(where: { $0.profile == profile && ($0.isProxy || $0 == server) }) else { return false }
    unchosen = unchosen.filter { $0.profile != profile }
    return true
  }

  /// The person may have added a certificate (Dew comes to the front again): a server nothing matched for is asked again
  /// at its next visit. Chromium listens for a change to the list of keychains only, not for a certificate added to one.
  public func keychainMayHaveChanged() {
    unchosen.formUnion(unmatched)
    unmatched = []
  }

  /// A page of `server` opened.
  public func pageOpened(from server: Server) {
    if asked[server] != nil { opened.insert(server) }
  }

  /// The next question for `server` shows its card.
  public func forget(_ server: Server) {
    answers[server] = nil
    opened.remove(server)
  }

  /// A private session ended: everything it was asked and answered goes.
  public func sessionEnded(_ profile: ProfileKind) {
    answers = answers.filter { $0.key.profile != profile }
    asked = asked.filter { $0.key.profile != profile }
    opened = opened.filter { $0.profile != profile }
    unchosen = unchosen.filter { $0.profile != profile }
    unmatched = unmatched.filter { $0.profile != profile }
  }
}

/// One card's question: every request of one page for one server.
@MainActor
public final class ClientCertificateQuestion {
  public let server: ClientCertificateChoices.Server
  public let certificates: [Data]
  /// Called once, answered or not: what shows it goes.
  public var onClose: (() -> Void)?
  fileprivate(set) var browser: ObjectIdentifier
  /// The page showing its card while its own is loaded ahead, unseen.
  fileprivate(set) var borrower: ObjectIdentifier?
  fileprivate var requests: [any ClientCertificateRequest]
  private weak var choices: ClientCertificateChoices?

  fileprivate init(server: ClientCertificateChoices.Server, browser: ObjectIdentifier, request: any ClientCertificateRequest,
                   choices: ClientCertificateChoices) {
    self.server = server
    self.browser = browser
    self.certificates = request.certificates
    self.requests = [request]
    self.choices = choices
  }

  /// The person's answer; nil is Cancel. Kept for the server until Dew quits.
  public func choose(_ index: Int?) {
    choices?.choose(index.map { .certificate(certificates[$0]) } ?? .withoutOne, on: self)
  }

  /// Still waiting for an answer: another page's card may have answered it (`ClientCertificateChoices.choose`).
  public var isOpen: Bool { choices?.isOpen(self) == true }

  /// Nobody answered it (a page nobody sees, a page that went): loads without one, and nothing is remembered. A card
  /// another page shows for it only goes: it waits on.
  public func dismissUnseen() { if borrower == nil { choices?.dismissUnseen(self) } else { giveBack() } }

  /// `page` goes to its server too: the card shows there.
  func lend(to page: ObjectIdentifier) { borrower = page }

  /// The card goes, unanswered. A request the page that showed it added waits on too: told "none", WebKit would keep that
  /// connection and the next page there would get no card.
  func giveBack() {
    borrower = nil
    let close = onClose
    onClose = nil
    close?()
  }

  fileprivate func settle(_ answer: ClientCertificateChoices.Answer) {
    let waiting = requests
    requests = []
    for request in waiting {
      if case .certificate(let der) = answer {
        request.respond(selectedIndex: request.certificates.firstIndex(of: der))
      } else {
        request.respond(selectedIndex: nil)
      }
    }
    let close = onClose
    onClose = nil
    close?()
  }
}

/// What the person loses when they choose a certificate again: the profile's WebKit connections start afresh, and a
/// WebKit page loads again.
public struct ClientCertificateInterruption: Equatable, Sendable {
  /// The downloads that stop, by the name each is saved under.
  public var downloads: [String]
  /// The addresses of the profile's other open pages, whose connections go.
  public var pages: [URL]
  /// The person clicked or typed in the page itself (a WebKit one), or a form opened it: it loads again.
  public var thisPage: Bool
  /// Nil when there's nothing to lose.
  public init?(downloads: [String] = [], pages: [URL] = [], thisPage: Bool = false) {
    guard !downloads.isEmpty || !pages.isEmpty || thisPage else { return nil }
    self.downloads = downloads; self.pages = pages; self.thisPage = thisPage
  }
}
