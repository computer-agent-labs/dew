import AppKit
import DewCore

extension TwinAgentCursorOverlay: PageOverlay { var overlayTab: BrowserTab { tab } }
extension TwinAgentPointOverlay: PageOverlay { var overlayTab: BrowserTab { tab } }
extension TwinAgentPageOverlay: PageOverlay { var overlayTab: BrowserTab { tab } }
