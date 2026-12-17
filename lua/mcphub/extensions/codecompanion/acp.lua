local bridge = require("mcphub.bridge")
local log = require("mcphub.utils.log")

local M = {}

local active_acp_opts = nil
local warned_gemini_cwds = {}

local function normalize_path(path)
    if type(path) ~= "string" or path == "" then
        return ""
    end
    local normalized = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
    if #normalized > 1 then
        normalized = normalized:gsub("/+$", "")
    end
    if vim.fn.has("mac") == 1 or vim.fn.has("win32") == 1 or vim.fn.has("win64") == 1 then
        normalized = normalized:lower()
    end
    return normalized
end

local function is_same_or_child(path, ancestor)
    if ancestor == "" or path == "" then
        return false
    end
    if path == ancestor then
        return true
    end
    if ancestor == "/" then
        return vim.startswith(path, "/")
    end
    return vim.startswith(path, ancestor .. "/")
end

--- Check whether `cwd` is trusted in Gemini CLI's `~/.gemini/trustedFolders.json`.
--- Returns `true` if trusted, `false` if untrusted, or `nil` if the trust file does not exist / cannot be parsed.
---@param cwd string
---@param trust_file? string
---@return boolean|nil
function M.is_gemini_folder_trusted(cwd, trust_file)
    local path = trust_file or vim.fs.joinpath(vim.fn.expand("~"), ".gemini", "trustedFolders.json")
    if vim.fn.filereadable(path) ~= 1 then
        return nil
    end
    local ok_read, lines = pcall(vim.fn.readfile, path)
    if not ok_read or type(lines) ~= "table" then
        return nil
    end
    local ok_json, rules = pcall(vim.json.decode, table.concat(lines, "\n"))
    if not ok_json or type(rules) ~= "table" then
        return nil
    end

    local target = normalize_path(cwd)
    if target == "" then
        return nil
    end

    local best_len = -1
    local best_trust = nil
    for raw_folder, rule in pairs(rules) do
        if type(raw_folder) == "string" and type(rule) == "string" then
            local folder = normalize_path(raw_folder)
            local effective_root = folder
            local rule_trusted = nil
            if rule == "TRUST_FOLDER" then
                rule_trusted = true
            elseif rule == "TRUST_PARENT" then
                effective_root = normalize_path(vim.fs.dirname(folder))
                rule_trusted = true
            elseif rule == "DO_NOT_TRUST" then
                rule_trusted = false
            end

            if rule_trusted ~= nil and is_same_or_child(target, effective_root) then
                if #effective_root > best_len then
                    best_len = #effective_root
                    best_trust = rule_trusted
                end
            end
        end
    end

    if best_trust ~= nil then
        return best_trust
    end
    return false
end

local function schedule_gemini_trust_check(opts)
    if opts and opts.warn_untrusted == false then
        return
    end
    local cwd = vim.fn.getcwd()
    if warned_gemini_cwds[cwd] then
        return
    end
    local before_conns = bridge.total_connections()
    local delay_ms = (opts and tonumber(opts.trust_check_delay_ms)) or 5000
    vim.defer_fn(function()
        if warned_gemini_cwds[cwd] or not bridge.is_running() then
            return
        end
        if bridge.total_connections() > before_conns then
            return
        end
        if M.is_gemini_folder_trusted(cwd) == false then
            warned_gemini_cwds[cwd] = true
            vim.notify(
                "MCPHub: gemini_cli did not connect to the Neovim MCP bridge. Gemini CLI disables MCP servers in untrusted folders — run `gemini` once in this folder and accept folder trust (or add it to ~/.gemini/trustedFolders.json), then reopen the chat.",
                vim.log.levels.WARN
            )
        end
    end, delay_ms)
end

local function normalize_opts(acp_opt)
    if acp_opt == false then
        return nil
    end
    if acp_opt == nil or acp_opt == true then
        return { enabled = true }
    end
    if type(acp_opt) == "table" then
        if acp_opt.enabled == false then
            return nil
        end
        return vim.tbl_deep_extend("force", { enabled = true }, acp_opt)
    end
    return nil
end

local function adapter_matches(adapter_name, allowlist)
    if type(allowlist) ~= "table" or #allowlist == 0 then
        return true
    end
    return vim.tbl_contains(allowlist, adapter_name)
end

local function has_server_named(list, target_name)
    for _, item in ipairs(list) do
        if type(item) == "table" and item.name == target_name then
            return true
        end
    end
    return false
end

--- Inject the mcphub.nvim Neovim bridge into a resolved CodeCompanion ACP adapter's `defaults.mcpServers`.
---@param adapter table
---@param opts? table
---@return table
function M.inject(adapter, opts)
    opts = opts or active_acp_opts
    if not opts or type(adapter) ~= "table" or adapter.type ~= "acp" then
        return adapter
    end
    if not adapter_matches(adapter.name, opts.adapters) then
        return adapter
    end

    local server_name = opts.name or "mcphub"
    local entry, err = bridge.acp_server(opts)
    if not entry then
        log.warn("Failed to attach mcphub ACP bridge: " .. tostring(err))
        return adapter
    end

    adapter.defaults = adapter.defaults or {}
    local existing = adapter.defaults.mcpServers
    local servers_list = {}

    if existing == "inherit_from_config" then
        local ok_cfg, cc_cfg = pcall(require, "codecompanion.config")
        local ok_mcp, cc_mcp = pcall(require, "codecompanion.mcp")
        if ok_cfg and ok_mcp and cc_cfg.mcp and cc_cfg.mcp.opts and cc_cfg.mcp.opts.acp_enabled then
            local ok_tx, inherited = pcall(cc_mcp.transform_to_acp)
            if ok_tx and type(inherited) == "table" then
                servers_list = vim.deepcopy(inherited)
            end
        end
    elseif type(existing) == "table" then
        servers_list = vim.deepcopy(existing)
    end

    if not has_server_named(servers_list, server_name) then
        table.insert(servers_list, entry)
    end

    adapter.defaults.mcpServers = servers_list

    if adapter.name == "gemini_cli" then
        schedule_gemini_trust_check(opts)
    end

    return adapter
end

--- Wire CodeCompanion's ACP adapter resolver so ACP chats automatically receive the mcphub.nvim bridge
--- without affecting HTTP chats or starting the bridge until an ACP adapter is used.
---@param acp_opt boolean|table|nil
function M.setup(acp_opt)
    active_acp_opts = normalize_opts(acp_opt)
    if not active_acp_opts then
        return
    end

    local ok, acp_adapters = pcall(require, "codecompanion.adapters.acp")
    if not ok or type(acp_adapters) ~= "table" or type(acp_adapters.resolve) ~= "function" then
        return
    end

    if acp_adapters._mcphub_acp_wrapped then
        return
    end

    local original_resolve = acp_adapters.resolve
    acp_adapters.resolve = function(adapter, resolve_opts)
        local resolved = original_resolve(adapter, resolve_opts)
        if active_acp_opts and type(resolved) == "table" then
            M.inject(resolved, active_acp_opts)
        end
        return resolved
    end
    acp_adapters._mcphub_acp_wrapped = true
end

return M
