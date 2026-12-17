# Troubleshooting

> Join our [Discord](https://discord.gg/NTqfxXsNuN) channel or open a [GitHub Discussion](https://github.com/ravitemer/mcphub.nvim/discussions) for help.

## Quick Checks

1. Press `R` inside `:MCPHub` to restart the hub cleanly — this resolves most transient connection issues.
2. Run `:checkhealth mcphub` to inspect the active install mode (`bundled`, `global`, or `custom`), resolved `mcp-hub` path, paired version check, and local auth status.
3. Press `L` in `:MCPHub` to inspect live **Logs** and **Issues**.

## Environment Requirements

- Verify required runtimes are available in your shell `PATH`:

```bash
node --version    # Required: >= 22.0.0
npx --version     # Needed for npm-based MCP servers
uvx --version     # Needed for Python/uv-based MCP servers
```

- Neovim `>= 0.10.0` built with LuaJIT is required.

## Version Mismatch & Upgrade Issues

- `mcphub.nvim` `7.2.0` requires `mcp-hub` `>= 5.1.0, < 6.0.0` with paired local authentication support (`local-auth-v1`). Always upgrade both together.
- **Automatic idle upgrade:** When you upgrade `mcphub.nvim` and `mcp-hub` within the same major version (`5.0.0` → `5.1.0`) while an older local daemon is still idling in its 5-minute shutdown window (`activeClients == 0`, `0` external MCP clients, `local_auth == 1`), `mcphub.nvim` automatically restarts it cleanly onto the upgraded binary. If another Neovim window is still actively connected to the older hub, close that window and press `R` in `:MCPHub`.
- Run `:checkhealth mcphub` to confirm which `mcp-hub` binary Neovim executes.
- **Bundled installs**: rerun your plugin manager's build step (`bundled_build.lua`) and restart Neovim. A global `npm install -g` does not update a bundled copy.
- **Global installs**: update the CLI to the matching release (`npm install -g mcp-hub@5.1.0`) and verify `which mcp-hub`.
- **Stuck on `6.x` / `4.x` mismatch**: never downgrade to `4.x` to match an older plugin pin — upgrade both `mcphub.nvim` (`7.2.0`) and `mcp-hub` (`5.1.0`).

## Workspaces & Read-Only Project Configs

- Project `.mcphub/servers.json` discovery is **opt-in** (`workspace.enabled = true`). Without it, only your global config is loaded.
- After you approve a project config, it is pinned by path and SHA-256 hash (`MCP_HUB_WORKSPACE_SHA256`) and treated as **read-only** from UI writes:
  - Pressing `t` toggles a project server for the **current session** without modifying `.mcphub/servers.json` (and stays preserved even if you toggle global servers).
  - To save changes permanently across restarts, switch to the Config tab (`C`), press `e` to edit `.mcphub/servers.json`, save, and press `R` to review and approve the updated file.
- Run `:MCPHubForgetWorkspace` to clear a remembered Allow or Deny decision for the current project.

## Configuration & MCP Server Issues

- Ensure your `config` path is absolute and contains valid JSON with a top-level `mcpServers` object.
- Enable debug file logging (`0600` permissions, secrets automatically redacted) when reporting issues:

```lua
log = {
    level = vim.log.levels.DEBUG,
    to_file = true,
    file_path = vim.fn.expand("~/mcphub.log"),
}
```

- Test individual tools, resources, and prompts directly from the `:MCPHub` Hub view (`l` / `<CR>`) to separate server issues from chat-plugin issues.
- Validate server definitions externally with [MCP Inspector](https://github.com/modelcontextprotocol/inspector) via `:MCPHubClientConfig`.

## OAuth Sign-In Issues

- When a remote MCP server requires OAuth, `:MCPHub` opens your browser or offers a manual callback URL paste popup.
- **`Dynamic client registration failed: HTTP 403` / `does not support dynamic client registration`** (e.g. Figma, Slack): configure pre-registered OAuth credentials via `"oauth": { "clientId": "...", "clientSecret": "...", "scopes": [...], "redirectUri": "http://127.0.0.1:3118/callback" }` in `servers.json`. See [servers.json OAuth Configuration](/mcp/servers_json#static-oauth-configuration-oauth).
- **`Server returned an HTML page instead of JSON/MCP data`**: check the server URL path, required custom headers, or enterprise SSO/VPN login wall.
- If a sign-in flow stalls or expires, press `R` or retry authorization from the server view to generate a fresh PKCE state (`mcp-hub 5.1.0+` also automatically invalidates revoked/expired grants via `invalidateCredentials()`).
- OAuth tokens are stored with `0600` permissions in `oauth-storage.json` under your MCPHub data directory (static `oauth.clientSecret` is never written to `oauth-storage.json`).

## External Clients, ACP Agents & Remote Hubs

- Run `:MCPHubClientConfig` to copy ready-to-use client configs (`<Tab>` / `1` / `2` / `3` to switch tabs):
  - Use **Tab 1 (Stdio Bridge)** for local clients so `mcp-hub --stdio` automatically picks up rotated credentials on restart.
  - Use **Tab 2 (Direct HTTP)** when connecting from another machine (e.g. Codex CLI, VS Code, or Cursor connecting to a hub on a remote VM over HTTPS via Streamable HTTP on `/mcp`; legacy SSE clients can also set `"type": "sse"`).
  - Use **Tab 3 (Neovim Bridge — ACP / Native)** to connect ACP agents (`codex`, `claude_code`, `gemini_cli`, `opencode`) or terminal CLIs directly to **this live Neovim session** (exposes live LSP, unsaved buffers, interactive `edit_file`, and active hub servers over a private `0600` pipe without exposing `vim.v.servername`).
- **`gemini_cli` shows `clients = 0` / cannot see `mcphub` tools**: Gemini CLI silently skips all MCP servers over ACP whenever the current working directory is not trusted in `~/.gemini/trustedFolders.json`. Run `gemini` once interactively in your project directory (or parent directory) and accept **"Trust folder"**, then reopen the chat. Run `:lua print(vim.inspect(require("mcphub").get_bridge_status()))` or `:checkhealth mcphub` to verify `clients >= 1`.
- **Want `execute_lua` / `execute_command` / disk tools over ACP?** By default, `bridge.preset = "acp"` hides tools that duplicate an ACP agent's own disk/shell tools. Set `bridge = { preset = "full" }` in `require("mcphub").setup()` to expose all built-in `neovim` tools.
- **`401 Unauthorized`**: verify you are using the matching credential role (editor token for `/api/*`, MCP client token for `/mcp` and legacy `/messages`) and that the token matches the current hub session.
- **`403 Forbidden`**: check that your reverse proxy forwards clean `Host` / `Origin` headers and does not allow untrusted browser origins.

## Port Conflicts (`EADDRINUSE`)

- Inspect which process owns the configured port before changing or stopping anything:

```bash
lsof -i :37373
```

- Close other Neovim sessions running an older hub, stop only a service you recognize, or set a different `port` in `setup()`.

## LLM Tool-Call Issues

- Use a model with reliable native tool-calling / JSON schema support for the best results with CodeCompanion, Avante, and CopilotChat.
- If a tool call fails, inspect the server's input schema in `:MCPHub` (`l` on the server) and check the **Logs** view (`L`) for exact validation errors.

## Need Help?

- Docs: [ravitemer.github.io/mcphub.nvim](https://ravitemer.github.io/mcphub.nvim/)
- Community: [Discord](https://discord.gg/NTqfxXsNuN) · [Discussions](https://github.com/ravitemer/mcphub.nvim/discussions)
- Bugs: [GitHub Issues](https://github.com/ravitemer/mcphub.nvim/issues)
- Security vulnerabilities: [SECURITY.md](https://github.com/ravitemer/mcphub.nvim/blob/main/SECURITY.md)
