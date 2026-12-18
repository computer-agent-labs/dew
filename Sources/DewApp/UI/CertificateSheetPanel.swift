import AppKit
import SecurityInterface

/// A sheet with macOS's own certificate view (`SFCertificateView`, what macOS's certificate panel shows): the chain in a
/// pop-up at its top (the server's own first), the chosen certificate's subject, issuer, dates, names, key, extensions
/// and fingerprints, and macOS's verdict, with OK. Its trust settings are shown and never editable: the view is made
/// read-only before it is ever shown, which macOS's own panel can't promise (its view isn't there until it shows).
@MainActor
final class CertificateSheetPanel: NSPanel {
  let certificateView = SFCertificateView()
  let chainPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
  let okButton = NSButton(title: "OK", target: nil, action: nil)
  private let chain: [SecCertificate]
  private let policy: SecPolicy
  private let scroll = NSScrollView()

  static let size = NSSize(width: 560, height: 600)
  private static let padding: CGFloat = 20

  /// `chain` the server's own first; `host` the page's, for the SSL policy the verdict is for.
  init(chain: [SecCertificate], host: String?) {
    self.chain = chain
    policy = SecPolicyCreateSSL(true, host as CFString?)
    super.init(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .docModalWindow], backing: .buffered,
               defer: true)
    isReleasedWhenClosed = false
    title = "Certificate"
    let content = NSView(frame: NSRect(origin: .zero, size: Self.size))
    contentView = content

    let p = Self.padding
    var top = Self.size.height - p
    for (index, certificate) in chain.enumerated() {
      let name = (SecCertificateCopySubjectSummary(certificate) as String?) ?? "Certificate \(index + 1)"
      chainPopUp.addItem(withTitle: name)
      chainPopUp.lastItem?.tag = index
    }
    chainPopUp.target = self
    chainPopUp.action = #selector(chooseCertificate)
    chainPopUp.setAccessibilityLabel("Certificate in the chain")
    if chain.count > 1 {
      chainPopUp.sizeToFit()
      let height = chainPopUp.frame.height
      chainPopUp.frame = NSRect(x: p, y: top - height, width: min(Self.size.width - 2 * p, max(chainPopUp.frame.width, 240)),
                                height: height)
      chainPopUp.autoresizingMask = [.minYMargin]
      content.addSubview(chainPopUp)
      top -= height + 12
    }

    okButton.bezelStyle = .push
    okButton.keyEquivalent = "\r"
    okButton.target = self
    okButton.action = #selector(done)
    okButton.sizeToFit()
    let okWidth = max(okButton.frame.width, 80)
    okButton.frame = NSRect(x: Self.size.width - p - okWidth, y: p, width: okWidth, height: okButton.frame.height)
    okButton.autoresizingMask = [.minXMargin, .maxYMargin]
    content.addSubview(okButton)

    let bottom = okButton.frame.maxY + 12
    scroll.frame = NSRect(x: p, y: bottom, width: Self.size.width - 2 * p, height: top - bottom)
    scroll.autoresizingMask = [.width, .height]
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.borderType = .noBorder
    content.addSubview(scroll)

    certificateView.setDisplayTrust(true)
    certificateView.setDisplayDetails(true)
    certificateView.setDetailsDisclosed(true)
    show(0)
    // The view as wide as the scroll and as tall as its open sections (Trust, Details), from the top: its own constraints
    // size it as they open and close.
    let document = CertificateDocumentView()
    document.translatesAutoresizingMaskIntoConstraints = false
    certificateView.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(certificateView)
    scroll.documentView = document
    let clip = scroll.contentView
    NSLayoutConstraint.activate([
      certificateView.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      certificateView.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      certificateView.topAnchor.constraint(equalTo: document.topAnchor),
      certificateView.bottomAnchor.constraint(equalTo: document.bottomAnchor),
      document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
      document.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
      document.topAnchor.constraint(equalTo: clip.topAnchor),
    ])
  }

  /// Read-only trust for `chain[index]`, set before the view draws it.
  private func show(_ index: Int) {
    guard chain.indices.contains(index) else { return }
    certificateView.setEditableTrust(false)
    certificateView.setPolicies(policy)
    certificateView.setCertificate(chain[index])
    certificateView.setEditableTrust(false)
  }

  @objc private func chooseCertificate() {
    show(chainPopUp.selectedTag())
    scroll.contentView.scroll(to: .zero)
    scroll.reflectScrolledClipView(scroll.contentView)
  }

  @objc func done() {
    if let parent = sheetParent { parent.endSheet(self) } else { close() }
  }

  /// Esc: as OK.
  override func cancelOperation(_ sender: Any?) { done() }
}

/// A document view laid out from its top.
private final class CertificateDocumentView: NSView {
  override var isFlipped: Bool { true }
}
