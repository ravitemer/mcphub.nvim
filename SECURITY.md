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

1. **Port Security**

   - The plugin communicates with MCP Hub on a local port
   - Default port (37373) can be configured
   - Creates Express server at `http://localhost:[config.port]` or at `config.server_url`
   - Ensure firewall rules don't expose the port externally

2. **Configuration Security**

   - Configuration files may contain sensitive data
   - Store config files with appropriate permissions
   - Don't commit configuration with secrets
   - Use environment variables for sensitive data

3. **Plugin Permissions**
   - Plugin runs with Neovim's permissions
   - Be cautious with file operations
   - Validate all paths before operations
   - Don't execute arbitrary commands
