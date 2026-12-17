# Security policy

## Report a vulnerability privately

[Open a private security report for mcphub.nvim](https://github.com/ravitemer/mcphub.nvim/security/advisories/new).
You can also open the repository’s Security tab and choose **Report a vulnerability**.
For a problem involving both projects, submit one report and mention both components.

Keep sensitive details out of public issues, pull requests and discussions. Include the following information when available.

- Affected release or commit, operating system, Node and Neovim versions
- Expected behaviour, observed behaviour and potential impact
- Minimal reproduction steps using synthetic data, with relevant settings and logs
- Any proposed mitigation or disclosure deadline

Remove credentials, authorization URLs, personal paths and private server data before sharing.
Use the private report for follow-up and coordination.

## Versions and disclosure

Please identify the exact version you tested, including whether you run a release or the main branch.
The maintainer will assess affected versions, coordinate a fix privately and publish guidance when a fix or mitigation is available.

## Security Considerations

### MCP Hub Integration

1. **Loopback & Paired Authentication**

   - `mcp-hub 5.x` binds strictly to loopback (`127.0.0.1`) on the configured port (default `37373`) and requires per-session bearer credentials generated at startup
   - Management endpoints (`/api/*`) and MCP client endpoints (`/mcp`, legacy `/messages`) enforce separate credential roles stored in `0600` header files
   - Remote hubs (`server_url`) require `https://` behind an authenticated reverse proxy — never bind `mcp-hub` directly to `0.0.0.0`

2. **Per-Neovim Private IPC Bridge (ACP / Native)**

   - The optional per-Neovim MCP bridge creates a dedicated `0600` Unix socket in a `0700` per-user directory (`/tmp/mcphub-<uid>/b-<pid>-<nonce>.sock`; named pipe on Windows)
   - It **never exposes** `vim.v.servername` (Neovim's RPC/Lua socket) to external agents
   - The default `bridge.preset = "acp"` hides `neovim__execute_lua`, `neovim__execute_command`, and redundant file tools unless explicitly enabled (`bridge.preset = "full"` or `bridge.include_tools`)

3. **Workspace & Configuration Security**

   - Project-level `.mcphub/servers.json` discovery is opt-in (`workspace.enabled = true`) and reviewed/pinned by path + SHA-256 before loading
   - Store config files, token files, and `oauth-storage.json` with `0600` permissions; never commit secrets
   - Use environment variables (`${VAR}` / `${env:VAR}`) for sensitive values

4. **Plugin Permissions**
   - Native Lua servers run inside Neovim with your editor's permissions
   - Review tool calls before approving destructive or shell actions (`auto_approve = false` by default)
   - Validate all paths before file operations
