import AppKit
import Network
import Observation

/// Shared favicon/image cache: one observable entry per URL, decoded off the main
/// thread at ≤ 96 px (`IconDecoding`), bounded in memory (500 entries) and kept on disk
/// (`FaviconStore`, the profile's `Favicons` folder) so icons show at launch, before their pages load and without the
/// network. Rows prefer the engine-provided `liveState.faviconImage`, which `store` keeps too.
///
/// An entry loads from, in order: a `data:` URL's own bytes, a `file:` URL, the disk cache, the network. A network
/// failure that may pass is tried again (`FaviconFetch.Retry`), at last whenever the network changes; `failed` is set
/// meanwhile so views can show a fallback (`TabFaviconView`: Google's favicon service for the site).
///
/// Nothing of a private workspace's pages reaches the disk: their rows ask with `persist: false` and the app doesn't
/// `store` their engine icons.
@MainActor
@Observable
public final class FaviconLoader {
  @MainActor
  @Observable
  public final class Entry {
    public internal(set) var image: NSImage?
    /// No image: the last try failed. A failure that may pass is still being retried; a later success clears it.
    public internal(set) var failed = false
    /// What loads from the network may be written to the disk cache (`entry(for:persist:)`).
    @ObservationIgnored var persist = false
    /// The image is in the disk cache (read from it, or written).
    @ObservationIgnored var onDisk = false
    @ObservationIgnored var loading = false
    @ObservationIgnored var attempts = 0
    /// Failed in a way that may pass: tried again when the network changes.
    @ObservationIgnored var awaitingNetwork = false
    @ObservationIgnored var retry: Task<Void, Never>?
    /// Bumped by `store`: a load that started before is stale.
    @ObservationIgnored var generation = 0
    init() {}
  }

  /// One try at an icon.
  enum Outcome: Sendable {
    case image(NSImage, fromDisk: Bool)
    case failed(FaviconFetch.Retry)
  }

  @ObservationIgnored private var entries: [URL: Entry] = [:]
  @ObservationIgnored private var order: [URL] = []
  @ObservationIgnored private let limit = 500
  @ObservationIgnored private let session: URLSession
  @ObservationIgnored public private(set) var diskCache: FaviconStore?
  @ObservationIgnored var retryDelays = FaviconFetch.retryDelays
  @ObservationIgnored private var pathMonitor: NWPathMonitor?
  @ObservationIgnored private var lastNetworkPath: (online: Bool, interfaces: [String])?
  @ObservationIgnored private var networkRetry: Task<Void, Never>?

  public nonisolated static func makeSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForRequest = 10
    config.urlCache = nil   // the decoded icons are the cache (memory + `FaviconStore`); raw responses (some several MB) aren't kept
    return URLSession(configuration: config)
  }

  public nonisolated init(session: URLSession = FaviconLoader.makeSession()) {
    self.session = session
  }

  /// The instance the environment hands out by default.
  public nonisolated static let shared = FaviconLoader()

  /// Keeps icons in `directory` (the profile's `Favicons` folder) and prunes it in the background.
  public func useDiskCache(at directory: URL) {
    let store = FaviconStore(directory: directory)
    diskCache = store
    Task.detached(priority: .background) { store.prune() }
  }

  /// Diagnostics (counts and sizes only): cached entries, entries with an image, and the pixels of those images'
  /// largest representations.
  public var memorySummary: (entries: Int, images: Int, pixels: Int) {
    let images = entries.values.compactMap(\.image)
    let pixels = images.reduce(0) { sum, image in
      sum + (image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0)
    }
    return (entries.count, images.count, pixels)
  }

  /// The observable entry for `url`, starting its load the first time. `persist`: what loads from the network may be
  /// written to the disk cache. Callers that can't tell whether the icon belongs to a private workspace leave it false;
  /// any caller asking with true allows it.
  public func entry(for url: URL, persist: Bool = false) -> Entry {
    if let e = entries[url] {
      if persist && !e.persist {
        e.persist = true
        if let image = e.image, !e.onDisk { save(image, for: url, entry: e) }
      }
      return e
    }
    let e = insert(url)
    e.persist = persist
    load(url, into: e)
    return e
  }

  /// The engine's favicon for a page that isn't private, the image of `url` as Chromium fetched it (with the page's
  /// cookies): replaces the entry's image and the disk cache's, so the next launch shows it before the page loads.
  /// `data:` URLs are left out: they carry their image, and Slack's changes with every unread count.
  public func store(_ image: NSImage, for url: URL) {
    guard FaviconStore.isStorable(url) else { return }
    let e = entries[url] ?? insert(url)
    e.generation += 1
    e.retry?.cancel()
    e.retry = nil
    e.loading = false
    e.awaitingNetwork = false
    e.attempts = 0
    e.image = image
    e.failed = false
    e.persist = true
    save(image, for: url, entry: e)
  }

  /// An icon for another cache (`CommandImageCache`, which keeps its own copy): this cache's image if it has one, else
  /// one try of its own that stays out of this cache and off the disk: a `data:` URL, a file, the disk cache, then the
  /// network through `URLSession.shared` (whose HTTP cache the command bar's icons always used), or, for a private page's
  /// icon (`ephemeral`), through this cache's session, which keeps nothing on disk.
  public func image(for url: URL, ephemeral: Bool = false) async -> NSImage? {
    if let image = entries[url]?.image { return image }
    let store = diskCache, session = ephemeral ? self.session : .shared
    return await Task.detached(priority: .userInitiated) {
      guard case .image(let image, _) = await Self.fetch(url, store: store, session: session) else { return nil }
      return image
    }.value
  }

  /// `image(for:)` without the network (Lazy Search in private browsing): this cache's image, a `data:` URL's, a file's
  /// or the disk cache's; nil when the icon isn't on this Mac.
  public func cachedImage(for url: URL) async -> NSImage? {
    if let image = entries[url]?.image { return image }
    let store = diskCache
    return await Task.detached(priority: .userInitiated) { () -> NSImage? in
      switch url.scheme?.lowercased() {
      case "data": return FaviconFetch.payload(ofDataURL: url).flatMap { IconDecoding.image(from: $0) }
      case "file": return (try? Data(contentsOf: url)).flatMap { IconDecoding.image(from: $0) }
      case "http", "https": return store?.load(url)?.image
      default: return nil
      }
    }.value
  }

  /// Google's S2 favicon service URL for a site.
  public nonisolated static func faviconURL(forSite site: URL, size: Int = 64) -> URL? {
    guard let host = site.host() else { return nil }
    return URL(string: "https://www.google.com/s2/favicons?sz=\(size)&domain=\(host)")
  }

  // MARK: Loading

  private func insert(_ url: URL) -> Entry {
    let e = Entry()
    entries[url] = e
    order.append(url)
    if order.count > limit {
      let old = order.removeFirst()
      entries[old]?.retry?.cancel()
      entries[old] = nil
    }
    return e
  }

  func load(_ url: URL, into e: Entry) {
    guard !e.loading else { return }
    e.loading = true
    e.attempts += 1
    e.retry?.cancel()
    e.retry = nil
    let store = diskCache, session = self.session, generation = e.generation
    Task.detached(priority: .userInitiated) { [weak self] in
      let outcome = await Self.fetch(url, store: store, session: session)
      await self?.finish(outcome, url: url, entry: e, generation: generation)
    }
  }

  private func finish(_ outcome: Outcome, url: URL, entry e: Entry, generation: Int) {
    guard e.generation == generation else { return }   // the engine's image arrived meanwhile (memory and disk)
    e.loading = false
    switch outcome {
    case .image(let image, let fromDisk):
      e.image = image
      e.failed = false
      e.onDisk = fromDisk
      e.attempts = 0
      e.awaitingNetwork = false
      if !fromDisk && e.persist { save(image, for: url, entry: e) }
    case .failed(let retry):
      if e.image == nil { e.failed = true }
      guard retry != .never else {
        e.awaitingNetwork = false
        return
      }
      e.awaitingNetwork = true
      watchNetwork()
      let tries = retry == .brief ? min(FaviconFetch.briefRetries, retryDelays.count) : retryDelays.count
      guard e.attempts <= tries else { return }   // next: when the network changes
      let delay = retryDelays[e.attempts - 1]
      e.retry = Task { [weak self, weak e] in
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled, let self, let e, self.entries[url] === e else { return }
        self.load(url, into: e)
      }
    }
  }

  /// Written from the main actor, after the generation check: a slower load can't replace the engine's icon on disk.
  private func save(_ image: NSImage, for url: URL, entry e: Entry) {
    guard let store = diskCache, FaviconStore.isStorable(url) else { return }
    e.onDisk = true
    Task.detached(priority: .utility) { store.save(image, for: url) }
  }

  /// One try at `url`: a `data:` URL's bytes, a file, the disk cache (`store`), then the network. Writes nothing.
  nonisolated static func fetch(_ url: URL, store: FaviconStore?, session: URLSession) async -> Outcome {
    switch url.scheme?.lowercased() {
    case "data":
      let image = FaviconFetch.payload(ofDataURL: url).flatMap { IconDecoding.image(from: $0) }
      return image.map { .image($0, fromDisk: false) } ?? .failed(.never)
    case "file":
      let image = (try? Data(contentsOf: url)).flatMap { IconDecoding.image(from: $0) }
      return image.map { .image($0, fromDisk: false) } ?? .failed(.never)
    case "http", "https":
      break
    default:
      return .failed(.never)
    }
    if let (image, _) = store?.load(url) { return .image(image, fromDisk: true) }
    do {
      let (data, response) = try await session.data(from: url)
      // Decoded once here, off the main thread, at ≤ 96 px (IconDecoding): sites serve icons up to thousands of pixels.
      // Any image counts, whatever the status (Google's service answers an unknown site with 404 and a globe).
      guard let image = IconDecoding.image(from: data) else {
        return .failed(FaviconFetch.retry(afterStatus: (response as? HTTPURLResponse)?.statusCode ?? 200))
      }
      return .image(image, fromDisk: false)
    } catch {
      return .failed(FaviconFetch.retry(after: error))
    }
  }

  // MARK: Network changes

  /// Started at the first failure that may pass: when the Mac comes online, or its interfaces change while online
  /// (another network, a VPN), those icons are tried again. The monitor's first update, the network as it is, and
  /// updates of other details (cost, constraints) are no change.
  private func watchNetwork() {
    guard pathMonitor == nil else { return }
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      let online = path.status == .satisfied, interfaces = path.availableInterfaces.map(\.name).sorted()
      Task { @MainActor in self?.networkPathUpdated(online: online, interfaces: interfaces) }
    }
    monitor.start(queue: DispatchQueue(label: "com.dewbrowser.macos.favicons.network", qos: .utility))
    pathMonitor = monitor
  }

  private func networkPathUpdated(online: Bool, interfaces: [String]) {
    let previous = lastNetworkPath
    lastNetworkPath = (online, interfaces)
    guard online, let previous, !previous.online || previous.interfaces != interfaces else { return }
    // A reconnect comes as a burst of updates: one retry, a second after the last.
    networkRetry?.cancel()
    networkRetry = Task { [weak self] in
      try? await Task.sleep(for: .seconds(1))
      guard !Task.isCancelled else { return }
      self?.networkDidChange()
    }
  }

  func networkDidChange() {
    for (url, e) in entries where e.awaitingNetwork && !e.loading {
      e.attempts = 0
      load(url, into: e)
    }
  }
}
