# Installation

Please read the [getting started](/index) guide before reading this.

## Requirements

- Neovim with LuaJIT and [vim.system and vim.iter](https://neovim.io/doc/user/news-0.10/) (0.10 or newer)
- Node.js >= 22.0.0
- [plenary.nvim](https://github.com/nvim-lua/plenary.nvim)
- [mcp-hub](https://github.com/ravitemer/mcp-hub) (installed separately or by the bundled build)
- [jq](https://github.com/jqlang/jq) (optional, for better servers.json formatting)

## Lazy.nvim

MCPHub.nvim requires [mcp-hub](https://github.com/ravitemer/mcp-hub) to manage MCP Servers. You can make `mcp-hub` binary available in three ways:

1. [Global Installation](#default-installation)
2. [Local Installation](#local-installation)
3. [Dev Installation](#dev-installation)

### Default Installation

If you already share a global `mcp-hub` installation, update it to the backend version listed for your plugin release (`mcp-hub@5.0.0` for `mcphub.nvim` `7.0.0`). Check other clients before updating a shared installation. A plugin lockfile does not pin a globally installed CLI. If you have a build hook using `@latest`, replace that tag with the version from the matching release (`npm install -g mcp-hub@5.0.0`) or manage the install separately.

```lua
{
    "ravitemer/mcphub.nvim",
    dependencies = {
        "nvim-lua/plenary.nvim",
    },
    -- Install the matching global mcp-hub package separately.
    config = function()
        require("mcphub").setup()
    end
}
```

Please see [configuration](/configuration) for default plugin config and on how to configure the plugin.

### Local Installation

Use this option to keep the backend alongside the plugin. The build needs npm for the initial download. It pins the version chosen by this plugin release and verifies the CLI before switching to it. A repeat build can reuse the verified copy offline. A failed build leaves the previous files intact. Restart Neovim after a successful upgrade.

Keep both settings below. If switching from a global build hook, replace it and remove any custom `cmd` or `cmdArgs` overrides you no longer need.

```lua
{
    "ravitemer/mcphub.nvim",
    dependencies = {
        "nvim-lua/plenary.nvim",
    },
    build = "bundled_build.lua",  -- Bundles `mcp-hub` binary along with the neovim plugin
    config = function()
        require("mcphub").setup({
            use_bundled_binary = true,  -- Use local `mcp-hub` binary
        })
    end,
}
```

### Checking an upgrade

Run `:checkhealth mcphub` to see the selected installation, required version and compatibility result. When the hub is active, the report also checks the running service. The CLI must support the required local authentication and meet the minimum version within the same major release.

- **Bundled** — If installation failed, check npm access and rerun the build through your plugin manager. Installing a global copy will not update the bundle.
- **Global** — Check which executable Neovim finds on its PATH. A shell may select a different Node installation.
- **Custom** — Check the configured command and arguments. A working `node` binary alone does not establish that the selected script is compatible.
- **Another instance is running** — Close other clients using the old hub and let it exit. If you manage it as a service, coordinate its restart. Do not stop an unidentified process.

The plugin never runs npm at startup. It refuses incompatible copies even when they are still on disk.

### Dev Installation

Ideal for development. You can provide the command that our plugin should use to start the `mcp-hub` server. You can clone the `mcp-hub` repo locally using `gh clone ravitemer/mcp-hub` and provide the path to the `cli.js` as shown below:

```lua
{
    "ravitemer/mcphub.nvim",
    dependencies = {
        "nvim-lua/plenary.nvim",
    },
    config = function()
        require("mcphub").setup({
            cmd = "node",
            cmdArgs = {"/path/to/mcp-hub/src/utils/cli.js"},
        })
    end,
}
```

See [Contributing](https://github.com/ravitemer/mcphub.nvim/blob/main/CONTRIBUTING.md) guide for detailed development setup.

## NixOS

> [!IMPORTANT]
> `ravitemer/mcphub.nvim` provides **only the Neovim plugin**. You must also install the matching `mcp-hub` CLI binary from `ravitemer/mcp-hub` (or `pkgs.mcp-hub` once available in your nixpkgs channel), either on your `PATH` or by passing `cmd = "${mcp-hub}/bin/mcp-hub"` to `require("mcphub").setup(...)`.

<details>
<summary>Flake install</summary>

Add **both** inputs to your NixOS or Home Manager `flake.nix`:

```nix
inputs = {
  mcp-hub.url = "github:ravitemer/mcp-hub";
  mcphub-nvim.url = "github:ravitemer/mcphub.nvim";
  # ...
};
```

1. Add the `mcp-hub` CLI package to `environment.systemPackages` (NixOS) or `home.packages` (Home Manager) — or pass its store path directly via `cmd`:

```nix
inputs.mcp-hub.packages."${system}".default
```

2. Add the Neovim plugin package to your `programs.neovim.plugins` (or manage `mcphub.nvim` with `lazy.nvim` while still installing `mcp-hub` via Nix):

```nix
inputs.mcphub-nvim.packages."${system}".default
```

3. Call `require("mcphub").setup()` in your Neovim Lua configuration.

### Nixvim example

[Nixvim](https://github.com/nix-community/nixvim) example (no global `PATH` entry required when setting `cmd`):

```nix
{ mcphub-nvim, mcp-hub, ... }:
{
  extraPlugins = [ mcphub-nvim ];
  extraConfigLua = ''
    require("mcphub").setup({
      cmd = "${mcp-hub}/bin/mcp-hub",
    })
  '';
}

# where
{
  # From flakes:
  mcp-hub = inputs.mcp-hub.packages."${system}".default;
  mcphub-nvim = inputs.mcphub-nvim.packages."${system}".default;
}
```

</details>

<details>
<summary>Nixpkgs install</summary>

When `mcp-hub` and `vimPlugins.mcphub-nvim` are available in your nixpkgs channel, install both `pkgs.mcp-hub` (in `systemPackages` / `home.packages` or via `cmd = "${pkgs.mcp-hub}/bin/mcp-hub"`) and `pkgs.vimPlugins.mcphub-nvim`.

</details>
