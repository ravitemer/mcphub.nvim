local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local validation = require("mcphub.utils.validation")
local version = require("mcphub.utils.version")
local required = version.REQUIRED_NODE_VERSION
local minimum = required.string

T["only stable versions within the supported major and above the full floor pass"] = function()
    eq(validation.validate_version(minimum).ok, true)
    local base = required.major .. "." .. required.minor .. "."
    if required.patch > 0 then
        eq(validation.validate_version(base .. (required.patch - 1)).ok, false)
    end
    if required.major > 0 then
        eq(validation.validate_version((required.major - 1) .. ".2.1").ok, false)
    end
    eq(validation.validate_version(base .. (required.patch + 1)).ok, true)
    eq(validation.validate_version(required.major .. "." .. (required.minor + 1) .. ".0").ok, true)
    for _, value in ipairs({
        (required.major + 1) .. ".0.0",
        minimum .. "-rc.1",
        "log " .. minimum,
        "0" .. minimum,
        false,
    }) do
        eq(validation.validate_version(value).ok, false)
    end
end

T["CLI, health and running hub require both version and capability"] = function()
    local marker = "local-auth-v1 "
    local function check(output, code)
        return version.check_cli({ code = code or 0, stdout = output }, "custom")
    end
    eq(check(marker .. minimum .. "\r\n").ok, true)
    eq(check(minimum).ok, false)
    eq(check(marker .. minimum, 1).ok, false)
    eq(check(marker .. minimum .. "\nprivate").ok, false)
    eq(check("private").message:find("private", 1, true), nil)
    local live = { status = "ok", server_id = "mcp-hub", version = minimum }
    eq(version.check_hub(live).ok, false)
    live.local_auth = 1
    eq(version.check_hub(live).ok, true)
    live.version = required.major .. "." .. required.minor .. "." .. (required.patch + 1)
    eq(version.check_hub(live).ok, true)
    live.workspace_digest = "new"
    local mismatch = version.check_hub(live, "old")
    eq(mismatch.ok, false)
    eq(mismatch.ours, true)
    eq(mismatch.digest_mismatch, true)
    eq(version.check_hub(live, "new").ok, true)
    live.server_id = "other"
    eq(version.check_hub(live, "new").ok, false)
end

T["probe passes separate arguments and hides command output on error"] = function()
    local original, called, called_opts = vim.system, nil, nil
    vim.system = function(args, opts)
        called = args
        called_opts = opts
        return {
            wait = function()
                return { code = 1, stderr = "private" }
            end,
        }
    end
    local ok, result =
        pcall(version.probe, { cmd = "node", cmdArgs = { "a space/cli.js", "private" }, install_mode = "custom" })
    vim.system = original
    assert(ok, result)
    eq(called, { "node", "a space/cli.js", "private", "--check-local-access", "--version" })
    eq(called_opts.cwd, require("mcphub.utils.workspace_trust").global_hub_cwd())
    eq(result.ok, false)
    eq(result.message:find("private", 1, true), nil)
    eq(result.message:find("cmdArgs", 1, true) ~= nil, true)
end

T["live checks preserve identity and distinguish newer patches from incompatible hubs"] = function()
    local hub = setmetatable({}, require("mcphub.hub"))
    local live = { status = "ok", server_id = "mcp-hub", local_auth = 1, version = (required.major + 1) .. ".0.0" }
    hub.get_health = function(_, opts)
        opts.callback(live)
    end
    local function status()
        local result
        hub:check_server(function(running, ours, compatible)
            result = { running, ours, compatible }
        end)
        return result
    end
    eq(status(), { true, true, false })
    eq(type(hub.compatibility_error), "string")
    live.version = required.major .. "." .. required.minor .. "." .. (required.patch + 1)
    live.workspace_digest = (require("mcphub.state").current_hub or {}).workspace_digest
    eq(status(), { true, true, true })
    eq(hub.compatibility_error, nil)
    live.local_auth = nil
    eq(status(), { true, false, false })
end

T["check_hub flags idle older same-major local hubs for safe automatic upgrade"] = function()
    if required.minor == 0 and required.patch == 0 then
        return
    end
    local older = required.minor > 0 and (required.major .. "." .. (required.minor - 1) .. ".0")
        or (required.major .. ".0." .. (required.patch - 1))

    -- Authenticated + older same-major + 0 activeClients + 0 MCP clients -> safe to auto-upgrade
    local idle = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        local_auth = 1,
        version = older,
        activeClients = 0,
        mcpEndpoint = { activeClients = 0 },
    })
    eq(idle.ok, false)
    eq(idle.ours, true)
    eq(idle.upgrade_idle, true)

    -- Active SSE client -> must NOT auto-restart another editor's hub
    local busy_sse = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        local_auth = 1,
        version = older,
        activeClients = 1,
        mcpEndpoint = { activeClients = 0 },
    })
    eq(busy_sse.upgrade_idle, false)

    -- Active external MCP client -> must NOT auto-restart
    local busy_mcp = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        local_auth = 1,
        version = older,
        activeClients = 0,
        mcpEndpoint = { activeClients = 1 },
    })
    eq(busy_mcp.upgrade_idle, false)

    -- Missing or malformed MCP statistics cannot establish that the hub is idle.
    for _, endpoint in ipairs({ false, {}, { totalClients = 0 }, { activeClients = "0" }, vim.NIL }) do
        local unknown = version.check_hub({
            status = "ok",
            server_id = "mcp-hub",
            local_auth = 1,
            version = older,
            activeClients = 0,
            mcpEndpoint = endpoint,
        })
        eq(unknown.upgrade_idle, false)
    end

    local missing = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        local_auth = 1,
        version = older,
        activeClients = 0,
    })
    eq(missing.upgrade_idle, false)

    -- Newer major version -> never downgrade even if idle
    local newer_major = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        local_auth = 1,
        version = (required.major + 1) .. ".0.0",
        activeClients = 0,
        mcpEndpoint = { activeClients = 0 },
    })
    eq(newer_major.upgrade_idle, false)

    -- Unauthenticated -> never restart
    local unauth = version.check_hub({
        status = "ok",
        server_id = "mcp-hub",
        version = older,
        activeClients = 0,
        mcpEndpoint = { activeClients = 0 },
    })
    eq(unauth.upgrade_idle, false)
end

T["_start_context auto-upgrades an idle older local hub but never interrupts busy or remote hubs"] = function()
    if required.minor == 0 and required.patch == 0 then
        return
    end
    local MCPHub = require("mcphub.hub")
    local State = require("mcphub.state")
    local config_manager = require("mcphub.utils.config_manager")
    local native = require("mcphub.native")

    local older = required.minor > 0 and (required.major .. "." .. (required.minor - 1) .. ".0")
        or (required.major .. ".0." .. (required.patch - 1))

    local orig_refresh = config_manager.refresh_config
    local orig_native_setup = native.setup
    local orig_current = State.current_hub
    local orig_cfg = State.config

    local function run_case(health_payload, opts)
        opts = opts or {}
        local restarted, stopped_reason = false, nil
        local hub = MCPHub:new({
            port = 37373,
            server_url = opts.server_url,
            config = "/tmp/servers.json",
            cmd = "mcp-hub",
            cmdArgs = {},
        })
        hub.fire_servers_updated = function() end
        hub.get_health = function(_, req_opts)
            req_opts.callback(health_payload, nil)
        end
        hub.handle_same_port_different_config = function()
            restarted = true
        end
        hub.handle_hub_stopped = function(_, msg)
            stopped_reason = msg
        end
        hub:_start_context({
            port = 37373,
            cwd = "/tmp",
            config_files = { "/tmp/servers.json" },
            is_workspace_mode = false,
        })
        return restarted, stopped_reason
    end

    local ok, err = pcall(function()
        config_manager.refresh_config = function()
            return true
        end
        native.setup = function() end
        State.config = { native_servers = {} }

        -- Case 1: Local idle 5.0.0 hub (0 SSE clients, 0 MCP clients) -> automatically restarts & upgrades!
        local restarted1, stopped1 = run_case({
            status = "ok",
            server_id = "mcp-hub",
            local_auth = 1,
            version = older,
            activeClients = 0,
            mcpEndpoint = { activeClients = 0 },
        })
        eq(restarted1, true)
        eq(stopped1, nil)

        -- Case 2: Local busy 5.0.0 hub (1 active Neovim client) -> refuses to kill it, shows clear error
        local restarted2, stopped2 = run_case({
            status = "ok",
            server_id = "mcp-hub",
            local_auth = 1,
            version = older,
            activeClients = 1,
            mcpEndpoint = { activeClients = 0 },
        })
        eq(restarted2, false)
        assert(type(stopped2) == "string" and stopped2:find("Incompatible running mcp-hub", 1, true) ~= nil)

        -- An external client alone must also prevent a local restart.
        local restarted, stopped = run_case({
            status = "ok",
            server_id = "mcp-hub",
            local_auth = 1,
            version = older,
            activeClients = 0,
            mcpEndpoint = { activeClients = 1 },
        })
        eq(restarted, false)
        assert(type(stopped) == "string" and stopped:find("Incompatible running mcp-hub", 1, true) ~= nil)

        -- Case 3: Remote hub on older version (even with 0 clients) -> never calls local hard-restart
        local restarted3, stopped3 = run_case({
            status = "ok",
            server_id = "mcp-hub",
            local_auth = 1,
            version = older,
            activeClients = 0,
            mcpEndpoint = { activeClients = 0 },
        }, { server_url = "https://hub.example" })
        eq(restarted3, false)
        assert(type(stopped3) == "string" and stopped3:find("Incompatible running mcp-hub", 1, true) ~= nil)
    end)

    config_manager.refresh_config = orig_refresh
    native.setup = orig_native_setup
    State.current_hub = orig_current
    State.config = orig_cfg
    assert(ok, err)
end

T["diagnostics follow the selected installation and do not suggest a global install for custom commands"] = function()
    local utils = require("mcphub.utils")
    eq(utils.get_default_cmds({}).install_mode, "global")
    eq(utils.get_default_cmds({ use_bundled_binary = true }).install_mode, "bundled")
    local custom = utils.get_default_cmds({ use_bundled_binary = true, cmd = "node", cmdArgs = { "path to CLI" } })
    eq(custom.install_mode, "custom")
    eq(custom.cmd, "node")
    eq(custom.cmdArgs, { "path to CLI" })
    eq(version.check_cli(nil, "bundled").message:find("bundled_build.lua", 1, true) ~= nil, true)
    eq(version.check_cli(nil, "global").message:find("PATH", 1, true) ~= nil, true)
end

return T
