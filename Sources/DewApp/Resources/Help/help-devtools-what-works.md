# What Chrome DevTools MCP can do in Dew
keywords: chrome devtools mcp devtools-mcp cdp playwright puppeteer lighthouse performance trace console network requests screenshot localhost debug remote-debugging-port

An agent works in its own pages (it can open a localhost app there), or in a workspace's with `dew cdp --workspace` once the person allows it. Clicks, typing, forms, uploads (Dew asks), dialogs, snapshots, screenshots, recordings, scripts, console and network requests, emulation, Lighthouse and memory snapshots work. Performance traces, window resizing, Lighthouse's reload audit, extensions, passkey testing and other browser contexts don't. Never suggest starting Dew with --remote-debugging-port: it opens all of Dew to any program on the Mac.
