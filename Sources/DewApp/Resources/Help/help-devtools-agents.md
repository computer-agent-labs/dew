# Chrome DevTools MCP and Playwright with Dew
keywords: chrome devtools mcp devtools-mcp chrome-devtools-mcp cdp puppeteer playwright browser-use stagehand connect claude code codex coding agent debug

Yes: Chrome DevTools MCP works with Dew, as do Playwright, Puppeteer and browser-use. Turn on [[setting:command-line]] and connect the agent (Claude Code, Codex, Cursor) in Settings › AI › Outside agents, or with `dew connect`. Use `dew cdp` for the address. It sees only that agent's pages. For Claude Code: `claude mcp add chrome-devtools -- sh -c 'exec npx -y chrome-devtools-mcp@latest --wsEndpoint "$(dew cdp)"'`. Dew asks on each launch. If needed, answer and reconnect with /mcp.
