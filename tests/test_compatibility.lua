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
