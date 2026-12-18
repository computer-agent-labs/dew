import AppKit
import DewCore

/// An extension's In Chromium key that is also one of Dew's shortcuts: Dew keeps the key (its shortcut runs over a page;
/// the extension's command runs only while the person types in a page, where Dew's shortcuts wait for the page, unless
/// Dew always takes the key, `dewAlwaysTakes`), and says so, in both places the keys are set:
/// - Settings › Shortcuts names the extension's command on Dew's row ("Same keys as Page Tools: Toggle"),
///   counts it with the other clashes and shows it under Show conflicts;
/// - dew://extensions/shortcuts names Dew's command under the extension's (`keyClashPageScript`).
/// And the person is told once, by a toast, when the clash comes from the extension's side (a key set at
/// dew://extensions/shortcuts, an extension installing with a default key Dew has, or one already there) and that page
/// isn't in front, where the line says it already. A clash the person makes in Settings isn't told: the row says it
/// there and then. The words say the keys are shared, "won't run" only when Dew always takes the key. Global keys never
/// clash: macOS gives them to the extension before Dew sees them (`ExtensionShortcutClashes.find`,
/// `CommandEnvironment.commandTakingKeyOverPage`).
extension ExtensionsSystem {
  /// Something either side is made of changed: the clashes are worked out again once, at the end of this turn of the run
  /// loop. `announce`: the extension's side (its keys, an install), so a new clash is told.
  func keyClashesMayChange(announce: Bool) {
    let pending = keyClashCheck
    keyClashCheck = (pending ?? false) || announce
    guard pending == nil else { return }
    DispatchQueue.main.async { [weak self] in
      MainActor.assumeIsolated {
        guard let self, let announce = self.keyClashCheck else { return }
        self.keyClashCheck = nil
        self.checkKeyClashes(announce: announce)
      }
    }
  }

  /// Dew's side: its keys (the shortcut style, the person's own), "When shortcuts clash", Focus mode, and where the
  /// extensions are on. A change there is never told: Settings › Shortcuts shows it.
  func watchDewKeysForClashes() {
    let env = commands.env
    dewKeysObservation = StateObservation(value: { [weak self, env] in
      let settings = env.settings.settings
      let scopes = self.map { "\($0.model.settings.globalActiveIDs)\($0.model.settings.workspaceActiveIDs.sorted { $0.key < $1.key })" } ?? ""
      return "\(env.shortcuts.revision)|\(settings.shortcutPreference.rawValue)|\(settings.enableSingleKeyShortcuts)|"
        + "\(settings.overrideModifier)|\(env.context.chrome.focusMode)|\(scopes)"
    }, changed: { [weak self] _ in self?.keyClashesMayChange(announce: false) })
  }

  /// Works the clashes out from the extensions' keys in every loaded profile and Dew's keys now; new ones are told when
  /// `announce`, and remembered as told either way (`ExtensionsModel.takeKeyClashesToAnnounce`).
  func checkKeyClashes(announce: Bool) {
    // Before Chrome's first list every extension looks gone, and a told clash would be forgotten, then told again.
    guard model.isInstalledListCurrent else { return }
    let env = commands.env
    let bindings = controller.keyBindings()
    var names: [String: String] = [:]
    for info in model.installed where model.isActiveSomewhere(info.id) { names[info.id] = info.name }
    let clashes = ExtensionShortcutClashes.find(bindings: bindings, extensions: names, titles: { [controller] in controller.commandTitles($0) },
                                                dewTakes: { env.commandTakingKeyOverPage($0) })
    if clashes != keyClashes { keyClashes = clashes }
    let told = model.takeKeyClashesToAnnounce(clashes, loadedProfiles: controller.keyBindingProfiles())
    sendKeyClashLines()
    // On dew://extensions/shortcuts in front, the page's own line says it.
    if announce, !told.isEmpty, !(frontPageURL?().map(Self.isShortcutsPage) ?? false) { announceKeyClashes(told) }
  }

  /// One toast for the clashes found together: the one, by name, or how many.
  private func announceKeyClashes(_ clashes: [ExtensionShortcutClash]) {
    guard let first = clashes.first else { return }
    let env = commands.env
    let toast: Toast
    let show = Toast.Action(title: "Show") { [weak env] in
      guard let env else { return }
      env.shortcutsShowConflicts = true
      env.modals.present(.accountPreferences(.shortcuts), keyboardShortcut: false)
    }
    if clashes.count == 1 {
      toast = Toast(id: "extension.keyClash", title: "\(env.shortcuts.glyphs(for: first.dewShortcut)) is a Dew shortcut",
                    text: Self.keyClashText(first), icon: "puzzlepiece.extension.fill", action: show)
    } else {
      let what = clashes.allSatisfy(\.dewAlwaysTakes) ? "won't run" : "share Dew's keys"
      toast = Toast(id: "extension.keyClash", title: "\(clashes.count) extension shortcuts are Dew's",
                    text: "Their extensions' commands \(what). Change them in dew://extensions/shortcuts or Settings.",
                    icon: "puzzlepiece.extension.fill", action: show)
    }
    postToast?(toast)
  }

  /// "Page Tools's Toggle shares these keys. Change it in dew://extensions/shortcuts or Settings."
  static func keyClashText(_ clash: ExtensionShortcutClash) -> String {
    let what = clash.dewAlwaysTakes ? "won't run" : "shares these keys"
    return "\(clash.extensionName)'s \(clash.commandTitle) \(what). Change it in dew://extensions/shortcuts or Settings."
  }

  // MARK: The line on dew://extensions/shortcuts

  /// Chromium's extensions page (any of its views: it changes view without a load), as the engine or Dew names it.
  nonisolated static func isExtensionsPage(_ url: URL) -> Bool {
    ["chrome", BrowserTab.internalScheme].contains(url.scheme?.lowercased() ?? "") && url.host()?.lowercased() == "extensions"
  }

  nonisolated static func isShortcutsPage(_ url: URL) -> Bool {
    isExtensionsPage(url) && url.path.hasPrefix("/shortcuts")
  }

  /// The line under the extension's command: "Same keys as Dew: Close all side subpages".
  static func keyClashLine(_ clash: ExtensionShortcutClash, dewTitle: String) -> String {
    clash.dewAlwaysTakes ? "Same keys as Dew: \(dewTitle). Dew runs its shortcut instead." : "Same keys as Dew: \(dewTitle)"
  }

  /// Where the pages are: the runtime and the tabs (set by the app).
  func installKeyClashPageLines(runtime: TabRuntime, tabs: @escaping @MainActor () -> [BrowserTab]) {
    pageRuntime = runtime
    pageTabs = tabs
  }

  /// A page's document loaded (the app's `TabRuntime.onDocumentLoaded`): Chromium's extensions page gets the lines.
  func documentLoaded(_ id: UUID) {
    guard let browser = pageRuntime?.browser(forTabID: id),
          let url = pageTabs?().first(where: { $0.id == id })?.url, Self.isExtensionsPage(url) else { return }
    sendKeyClashLines(to: browser)
  }

  /// Every page showing Chromium's extensions page gets the lines as they are now (none when nothing clashes).
  func sendKeyClashLines() {
    guard let runtime = pageRuntime, let tabs = pageTabs else { return }
    for tab in tabs() {
      guard let url = tab.url, Self.isExtensionsPage(url), let browser = runtime.browser(for: tab) else { continue }
      sendKeyClashLines(to: browser)
    }
  }

  /// The page's lines: the clashes of the keys in the page's own profile (what its list shows).
  private func sendKeyClashLines(to browser: any BrowserHandle) {
    let env = commands.env
    let shown = Set(controller.keyBindings(for: browser).filter { !$0.isGlobal }.map { "\($0.extensionID)|\($0.commandName)|\($0.shortcut.modifiers.rawValue)|\($0.shortcut.key.character)" })
    let lines = keyClashes.filter { shown.contains("\($0.extensionID)|\($0.commandName)|\($0.shortcut.modifiers.rawValue)|\($0.shortcut.key.character)") }
      .map { clash -> [String: String] in
        ["extension": clash.extensionID, "command": clash.commandName,
         "text": Self.keyClashLine(clash, dewTitle: env.commandTitle(for: clash.dewCommand) ?? clash.dewCommand.rawValue)]
      }
    browser.runScript(Self.keyClashPageScript(lines), inFramesWhere: { Self.isExtensionsPage($0) })
  }

  /// Puts `lines` under their commands on Chromium's extensions page, and keeps them there: the page draws its lists
  /// again (a key set, a view change), so the lines are put back after each of its changes. Each line is a red warning
  /// triangle and its words in the page's own secondary text, as the clash row in Settings › Shortcuts marks it, and the
  /// clashing command's key box takes a light red tint. The words go in as text only (the page takes no markup from a
  /// script). Run again, it takes the new lines.
  static func keyClashPageScript(_ lines: [[String: String]]) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: lines)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    // The error role, light and dark: its mark for the triangle (Settings' clash triangle, `failureMark`), its color at
    // the faint tint step for the key box (design rule C18).
    let error = Role.error
    let colors: [String: Any] = [
      "mark": ["light": "#" + error.mark.light.hex, "dark": "#" + error.mark.dark.hex],
      "fill": ["light": "#" + error.fill.light.hex, "dark": "#" + error.fill.dark.hex],
      "tint": Int((TintStep.faint.rawValue * 100).rounded()),
    ]
    let colorData = (try? JSONSerialization.data(withJSONObject: colors)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    return """
      (() => {
        window.__dewKeyClashLines = \(data);
        window.__dewKeyClashColors = \(colorData);
        if (window.__dewKeyClashRender) { window.__dewKeyClashRender(); return; }
        const watched = new WeakSet();
        let queued = false;
        const dark = matchMedia('(prefers-color-scheme: dark)');
        dark.addEventListener('change', () => window.__dewKeyClashRender());
        const triangle = (color) => {
          const ns = 'http://www.w3.org/2000/svg';
          const svg = document.createElementNS(ns, 'svg');
          svg.setAttribute('viewBox', '0 0 24 24');
          svg.setAttribute('width', '15');
          svg.setAttribute('height', '15');
          svg.setAttribute('aria-hidden', 'true');
          svg.style.cssText = 'flex: none; margin-inline-end: 6px';
          const path = document.createElementNS(ns, 'path');
          path.setAttribute('d', 'M1 21h22L12 2 1 21zm12-3h-2v-2h2v2zm0-4h-2v-4h2v4z');
          path.setAttribute('fill', color);
          svg.appendChild(path);
          return svg;
        };
        // The key box's fill is the page theme's text field fill: the clashing command's own box takes it with the
        // error's color mixed in at the tint step (its container holds the page's fill to mix from, since a value can't
        // read itself).
        const tint = (entry, fill) => {
          const input = entry.querySelector('cr-shortcut-input');
          const holder = input && input.parentElement;
          if (!holder) return;
          if (fill) {
            holder.style.setProperty('--dew-key-clash-box', 'var(--color-textfield-filled-background, var(--cr-fallback-color-surface-variant))');
            const step = window.__dewKeyClashColors.tint;
            input.style.setProperty('--color-textfield-filled-background', 'color-mix(in srgb, ' + fill + ' ' + step + '%, var(--dew-key-clash-box))');
          } else if (input.style.getPropertyValue('--color-textfield-filled-background')) {
            holder.style.removeProperty('--dew-key-clash-box');
            input.style.removeProperty('--color-textfield-filled-background');
          }
        };
        const roots = (root, out) => {
          out.push(root);
          for (const e of root.querySelectorAll('*')) if (e.shadowRoot) roots(e.shadowRoot, out);
          return out;
        };
        const render = () => {
          queued = false;
          const want = new Map(window.__dewKeyClashLines.map((l) => [l.extension + '|' + l.command, l.text]));
          const look = dark.matches ? 'dark' : 'light';
          const mark = window.__dewKeyClashColors.mark[look];
          const fill = window.__dewKeyClashColors.fill[look];
          for (const root of roots(document, [])) {
            if (!watched.has(root)) {
              watched.add(root);
              new MutationObserver(window.__dewKeyClashRender).observe(root, {childList: true, subtree: true});
            }
            // A line whose command's row went (it's always right after its row): gone with it.
            for (const line of root.querySelectorAll('.dew-key-clash')) {
              const row = line.previousElementSibling;
              if (!row || !row.classList.contains('command-entry')) line.remove();
            }
            // Each command's row: its scope menu names the extension and the command.
            for (const scope of root.querySelectorAll('.command-entry select[data-extension-id]')) {
              const id = scope.dataset.extensionId;
              const name = scope.dataset.commandName;
              const entry = scope.closest('.command-entry');
              if (!entry) continue;
              let line = entry.nextElementSibling;
              const has = !!line && line.classList.contains('dew-key-clash');
              const text = want.get(id + '|' + name);
              tint(entry, text ? fill : null);
              if (!text) { if (has) line.remove(); continue; }
              if (!has) {
                line = document.createElement('div');
                line.className = 'dew-key-clash';
                line.style.color = 'var(--cr-secondary-text-color)';
                line.style.display = 'flex';
                line.style.alignItems = 'center';
                line.style.paddingInlineStart = getComputedStyle(entry).paddingInlineStart;
                line.style.paddingBottom = '8px';
                entry.after(line);
              }
              if (line.dataset.mark !== mark || line.textContent !== text) {
                line.dataset.mark = mark;
                const words = document.createElement('span');
                words.textContent = text;
                line.replaceChildren(triangle(mark), words);
              }
            }
          }
        };
        window.__dewKeyClashRender = () => { if (!queued) { queued = true; requestAnimationFrame(render); } };
        window.__dewKeyClashRender();
      })();
      """
  }
}
