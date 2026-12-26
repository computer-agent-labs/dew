import Foundation

/// `--settled`: when a page has gone quiet after something was done to it. Chromium has no such
/// signal, so this decides from what can be watched: the page loading, its network requests (DevTools `Network` events),
/// DOM changes and layout shifts (observers in the page), and a frame drawn after all that. Times are seconds since the
/// wait began. Whatever watches the page (`DewCommands.PageSettling`) feeds `Sample`s in; an engine signal (Chrome's
/// `PageStabilityMonitor`) could take its place without changing this or the commands.
public enum DewSettle {
  public struct Rules: Equatable, Sendable {
    /// No request may start or end for this long.
    public var networkQuiet: TimeInterval = 0.5
    /// DOM changes are counted over this window…
    public var domWindow: TimeInterval = 0.5
    /// …and this many are still quiet (a clock ticking, a cursor blinking in a field).
    public var domAllowance = 2
    /// No layout shift for this long.
    public var shiftQuiet: TimeInterval = 0.3
    /// A request running this long is a stream or a long poll: reported, not waited for.
    public var longRequest: TimeInterval = 5
    /// Once everything else is quiet and the page is answering, wait at most this long for a frame draw before
    /// settling without one (e.g. a background tab whose compositor isn't drawing).
    public var frameTimeout: TimeInterval = 1.0
    public init() {}
  }

  public struct Sample: Equatable, Sendable {
    public var at: TimeInterval
    public var loading = false
    /// When each request still running began (a download's own isn't one: `Requests.running(besides:)`).
    public var requests: [TimeInterval] = []
    /// The last time a request began or ended (the wait's start counts as one).
    public var lastNetwork: TimeInterval = 0
    public var recentMutations = 0
    public var lastMutation: TimeInterval?
    public var lastShift: TimeInterval?
    public var lastFrame: TimeInterval?
    /// A hidden page draws no frames, so none is waited for.
    public var hidden = false
    /// The page didn't answer in time (its main thread busy): not settled.
    public var unresponsive = false
    /// When a file began to come down in place of what was asked for: there may be no page then.
    public var downloadAt: TimeInterval?

    public init(at: TimeInterval, loading: Bool = false, requests: [TimeInterval] = [], lastNetwork: TimeInterval = 0,
                recentMutations: Int = 0, lastMutation: TimeInterval? = nil, lastShift: TimeInterval? = nil,
                lastFrame: TimeInterval? = nil, hidden: Bool = false, unresponsive: Bool = false,
                downloadAt: TimeInterval? = nil) {
      self.at = at; self.loading = loading; self.requests = requests; self.lastNetwork = lastNetwork
      self.recentMutations = recentMutations; self.lastMutation = lastMutation; self.lastShift = lastShift
      self.lastFrame = lastFrame; self.hidden = hidden; self.unresponsive = unresponsive
      self.downloadAt = downloadAt
    }
  }

  public enum Pending: Equatable, Sendable {
    case loading
    case requests(Int)
    case network
    case dom(Int)
    case layout
    case frame
    case unresponsive

    public func description(_ rules: Rules) -> String {
      switch self {
      case .loading: "the page still loading"
      case .requests(let n): "\(n) request\(n == 1 ? "" : "s") still running"
      case .network: "requests ended under \(Int(rules.networkQuiet * 1000)) ms ago"
      case .dom(let n): "the page still changing (\(n) DOM changes in the last \(Int(rules.domWindow * 1000)) ms)"
      case .layout: "the layout still shifting"
      case .frame: "no frame drawn since"
      case .unresponsive: "the page not answering (its main thread busy)"
      }
    }
  }

  /// When a wait gives up: a `--timeout` covers the whole command, so it ends `timeout` after the command began, whatever
  /// the command's load, input or `--wait` took; without one, `limit` after the watch began.
  public static func deadline(timeout: TimeInterval?, commandBegan: Date, watchBegan: Date, limit: TimeInterval) -> Date {
    timeout.map { commandBegan.addingTimeInterval($0) } ?? watchBegan.addingTimeInterval(limit)
  }

  /// What's still keeping the page from being settled; nothing when it is.
  public static func pending(_ s: Sample, rules: Rules = Rules()) -> [Pending] {
    var pending: [Pending] = []
    if s.unresponsive { pending.append(.unresponsive) }
    if s.loading { pending.append(.loading) }
    let running = s.requests.filter { s.at - $0 < rules.longRequest }.count
    if running > 0 {
      pending.append(.requests(running))
    } else if s.at - s.lastNetwork < rules.networkQuiet {
      pending.append(.network)
    }
    if s.recentMutations > rules.domAllowance { pending.append(.dom(s.recentMutations)) }
    if let shift = s.lastShift, s.at - shift < rules.shiftQuiet { pending.append(.layout) }
    // A page that is only a file draws nothing.
    if !s.hidden, s.downloadAt == nil {
      let quietSince = max(s.lastNetwork, s.lastMutation ?? 0, s.lastShift ?? 0)
      if (s.lastFrame ?? -1) <= quietSince, !(pending.isEmpty && s.at - quietSince >= rules.frameTimeout) {
        pending.append(.frame)
      }
    }
    return pending
  }

  /// The page's requests from DevTools `Network` events: what's running, and when anything last began or ended.
  /// Streams the page keeps open (EventSource) aren't counted, nor addresses that never reach the network.
  public struct Requests: Equatable, Sendable {
    public private(set) var running: [String: TimeInterval] = [:]
    public private(set) var lastActivity: TimeInterval = 0
    public private(set) var seen = 0
    /// Where each running request goes now (after its redirects), and which of them load a document.
    private var addresses: [String: String] = [:]
    private var documents: Set<String> = []

    public init() {}

    /// When each request still running began, without those `downloads` (when each began, and from where) came of: they're
    /// the download's now, and never end as a page's do. The page's other requests, begun before or since, are its own.
    public func running(besides downloads: [(at: TimeInterval, address: String?)]) -> [TimeInterval] {
      running.filter { id, began in
        !downloads.contains { download in
          let address = download.address?.split(separator: "#", maxSplits: 1).first.map(String.init)
          return began <= download.at && (documents.contains(id) || addresses[id] == address)
        }
      }.map(\.value)
    }

    public mutating func event(_ method: String, _ params: [String: Any], at time: TimeInterval) {
      guard let id = params["requestId"] as? String else { return }
      switch method {
      case "Network.requestWillBeSent":
        let url = (params["request"] as? [String: Any])?["url"] as? String ?? ""
        if url.hasPrefix("data:") || url.hasPrefix("blob:") || params["type"] as? String == "EventSource" { return }
        // A redirect is the same request going on.
        if running[id] == nil { seen += 1 }
        running[id] = running[id] ?? time
        addresses[id] = url
        if params["type"] as? String == "Document" { documents.insert(id) }
        lastActivity = time
      case "Network.loadingFinished", "Network.loadingFailed":
        guard running.removeValue(forKey: id) != nil else { return }
        addresses[id] = nil
        documents.remove(id)
        lastActivity = time
      default:
        return
      }
    }

    /// Something finished that began before the events were watched (a page's resource timing says so).
    public mutating func activity(at time: TimeInterval) { lastActivity = max(lastActivity, time) }

    public func longRunning(at time: TimeInterval, rules: Rules = Rules()) -> Int {
      running.values.filter { time - $0 >= rules.longRequest }.count
    }
  }

  /// The page's DOM changes during a wait, from the page's running total. Counted from the total when the watch began,
  /// before the command's input: a click's handler changes the page as the click lands, before the wait's first look, and
  /// those changes are the click's doing (a cart badge going to 1). Without a total from the start, from the first look.
  /// A new document starts its total again.
  public struct MutationCount: Equatable, Sendable {
    var start: Int?

    public init(atBegin: Int?) { start = atBegin }

    /// The changes so far, given the page's total now.
    public mutating func count(total: Int) -> Int {
      if start == nil { start = total }
      if total < (start ?? 0) { start = 0 }
      return total - (start ?? 0)
    }
  }

  /// How a wait ended.
  public struct Report: Equatable, Sendable {
    public var settled: Bool
    public var waited: TimeInterval
    public var requests: Int
    public var mutations: Int
    public var pending: [Pending]
    public var longRequests: Int
    public var hidden: Bool
    /// Whether a frame was drawn after the page went quiet (false when settled after `frameTimeout` with no frame).
    public var frameDrawn: Bool
    /// The page's engine. A WebKit page has no DevTools `Network` events and no layout-shift entries: its requests are
    /// seen only as they finish (resource timing), and its layout shifts not at all (`unseen`).
    public var engine: PageEngine
    public var rules: Rules
    /// A file came down meanwhile (`Sample.downloadAt`): no frame was waited for.
    public var downloaded: Bool

    public init(settled: Bool, waited: TimeInterval, requests: Int = 0, mutations: Int = 0, pending: [Pending] = [],
                longRequests: Int = 0, hidden: Bool = false, frameDrawn: Bool = true, engine: PageEngine = .chromium, rules: Rules = Rules(),
                downloaded: Bool = false) {
      self.settled = settled; self.waited = waited; self.requests = requests; self.mutations = mutations
      self.pending = pending; self.longRequests = longRequests; self.hidden = hidden; self.frameDrawn = frameDrawn
      self.engine = engine; self.rules = rules; self.downloaded = downloaded
    }

    /// What the wait couldn't watch on this page.
    public var unseen: [String] { engine == .webkit ? ["requests still running", "layout shifts"] : [] }

    static func seconds(_ time: TimeInterval) -> String { String(format: "%.1f s", time) }

    /// "settled after 1.4 s: 2 requests, 14 DOM changes, then quiet, and a frame drawn".
    public var text: String {
      if settled {
        var saw: [String] = []
        if requests > 0 { saw.append("\(requests) request\(requests == 1 ? "" : "s")") }
        if mutations > 0 { saw.append("\(mutations) DOM change\(mutations == 1 ? "" : "s")") }
        // Without the requests, "nothing happened" would claim more than was seen.
        let none = unseen.isEmpty ? "nothing happened" : "no DOM changes"
        var text = "settled after \(Self.seconds(waited)): " + (saw.isEmpty ? none : saw.joined(separator: ", ") + ", then quiet")
        if hidden {
          text += " (the page is hidden: no frame to wait for, and its timers are slowed, so this may be early)"
        } else if !downloaded {
          text += frameDrawn ? ", and a frame drawn" : " (no frame drawn)"
        }
        if longRequests > 0 { text += "; \(longRequests) long request\(longRequests == 1 ? "" : "s") (a stream or long poll) not waited for" }
        return text + unseenNote
      }
      return "the page hadn't settled after \(Self.seconds(waited)): " + pending.map { $0.description(rules) }.joined(separator: ", ") + unseenNote
    }

    private var unseenNote: String {
      unseen.isEmpty ? "" : "; on a \(engine.title) page, " + unseen.joined(separator: " and ") + " aren't seen"
    }

    public var data: [String: Any] {
      var data: [String: Any] = ["settled": settled, "ms": Int((waited * 1000).rounded()), "requests": requests, "mutations": mutations,
                                 "hidden": hidden, "longRequests": longRequests]
      if !pending.isEmpty { data["pending"] = pending.map { $0.description(rules) } }
      if !unseen.isEmpty { data["unseen"] = unseen }
      return data
    }
  }
}
