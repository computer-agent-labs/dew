# Outside agents and website access
keywords: restrict terminal cli mcp server allow revoke restrict permissions sites full access cookies

In Settings › AI › Outside agents, check [[setting:command-line]]. Open Agent access to choose which websites each agent can use. Pause stops outside agents from controlling Dew and keeps their setup. Resume restores access.

Full access lets outside agents do sensitive things, including changing settings and reading cookies. Leave that off if you just want to allow a particular site. With it off, an agent that wants to change a setting asks you first: Dew shows the setting and its new value, and only Change changes it. Review each request in Dew. To direct an agent to a specific item, use [[command:sendToAgent]] and point at it on the page.
