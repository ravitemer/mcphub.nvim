-- Also loaded directly by bundled_build.lua before the plugin is on runtimepath.
local M = {
    PLUGIN_VERSION = "7.2.3",
    REQUIRED_NODE_VERSION = { major = 5, minor = 1, patch = 0 },
}

local required = M.REQUIRED_NODE_VERSION
required.string = string.format("%d.%d.%d", required.major, required.minor, required.patch)
M.requirement = string.format(">= %s, < %d.0.0 with local authentication v1", required.string, required.major + 1)

local function stable(value)
    if type(value) ~= "string" then
        return
    end
    local major, minor, patch = value:match("^(%d+)%.(%d+)%.(%d+)$")
    if not major then
        return
    end
    local numbers = { tonumber(major), tonumber(minor), tonumber(patch) }
    if table.concat(numbers, ".") == value then
        return numbers
    end
end

function M.compatible(value)
    local parts = stable(value)
    if not parts then
        return false
    end
    return parts[1] == required.major
        and (parts[2] > required.minor or (parts[2] == required.minor and parts[3] >= required.patch))
end

local remedies = {
    bundled = "Rebuild mcphub.nvim with bundled_build.lua, then restart Neovim.",
    custom = "Check cmd and cmdArgs and update the selected backend.",
    global = "Update mcp-hub with your package manager and check Neovim's PATH.",
}

local function failure(reason, mode, missing)
    return {
        ok = false,
        missing = missing,
        message = reason .. " Required mcp-hub " .. M.requirement .. ". " .. (remedies[mode] or remedies.global),
    }
end

function M.check_cli(result, mode)
    if not result then
        return failure("Could not launch mcp-hub.", mode, true)
    end
    if result.code ~= 0 or (result.signal or 0) ~= 0 then
        return failure("mcp-hub version check failed or timed out.", mode, true)
    end
    local output = vim.trim(result.stdout or "")
    local value = output:match("^local%-auth%-v1 (.+)$")
    if not value then
        local found = stable(output) and (" " .. output) or ""
        return failure("mcp-hub" .. found .. " did not confirm local authentication support.", mode)
    end
    if not M.compatible(value) then
        return failure(stable(value) and ("Incompatible mcp-hub " .. value .. ".") or "Invalid mcp-hub version.", mode)
    end
    return { ok = true, version = value }
end

local function safe_probe_cwd()
    -- Keep standalone: bundled_build.lua loads this file via dofile() without mcphub on runtimepath.
    local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "mcphub", "global")
    local uv = vim.uv or vim.loop
    for _ = 1, 2 do
        local stat = uv.fs_lstat(dir)
        if stat and stat.type == "directory" then
            pcall(uv.fs_chmod, dir, 448)
            return dir
        end
        pcall(vim.fn.mkdir, dir, "p", 448)
    end
    local stat = uv.fs_lstat(dir)
    if stat and stat.type == "directory" then
        pcall(uv.fs_chmod, dir, 448)
        return dir
    end
    return vim.fn.stdpath("data")
end

-- Startup is asynchronous. Health and the installer wait for the same bounded probe.
function M.probe(config, callback)
    if type(config.cmd) ~= "string" or config.cmd == "" or type(config.cmdArgs or {}) ~= "table" then
        local invalid = failure("Invalid executable or argument list.", config.install_mode, true)
        if callback then
            callback(invalid)
            return
        end
        return invalid
    end
    local args = { config.cmd }
    vim.list_extend(args, config.cmdArgs or {})
    vim.list_extend(args, { "--check-local-access", "--version" })
    local function check(result)
        return M.check_cli(result, config.install_mode)
    end
    local done = callback and vim.schedule_wrap(function(result)
        callback(check(result))
    end)
    local ok, job = pcall(vim.system, args, { cwd = safe_probe_cwd(), text = true, timeout = 5000 }, done)
    if callback then
        if not ok then
            callback(check(nil))
        end
        return
    end
    return check(ok and job:wait(5500) or nil)
end

function M.check_hub(response, digest)
    if type(response) ~= "table" or response.server_id ~= "mcp-hub" or response.status ~= "ok" then
        return { ok = false, message = "Could not verify the running MCPHub service." }
    end
    local authenticated = response.local_auth == 1
    if not authenticated or not M.compatible(response.version) then
        local parts = stable(response.version)
        local found = parts and (" " .. response.version) or ""
        local older_same_major = parts ~= nil
            and parts[1] == required.major
            and (parts[2] < required.minor or (parts[2] == required.minor and parts[3] < required.patch))
        local no_sse_clients = response.activeClients == 0
        -- Only replace a listener when both client counts explicitly report zero.
        local endpoint = response.mcpEndpoint
        local no_mcp_clients = type(endpoint) == "table" and endpoint.activeClients == 0
        local upgrade_idle = authenticated and older_same_major and no_sse_clients and no_mcp_clients
        return {
            ok = false,
            ours = authenticated,
            upgrade_idle = upgrade_idle,
            message = "Incompatible running mcp-hub"
                .. found
                .. ". Required "
                .. M.requirement
                .. ". Close other clients and wait for the old hub to exit (or press R in :MCPHub once idle).",
        }
    end
    if (response.workspace_digest or vim.NIL) ~= (digest or vim.NIL) then
        return {
            ok = false,
            ours = true,
            digest_mismatch = true,
            message = "The running hub uses a different workspace revision. Review it before restarting.",
        }
    end
    return { ok = true, ours = true, version = response.version }
end

return M
