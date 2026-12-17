local M = {}

local uv = (vim.loop or vim.uv)
local utils = require("mcphub.utils")

---Search upward from current directory for any of the look_for files
---@param look_for_patterns string[] Array of file patterns to look for
---@param start_dir? string Starting directory (defaults to current working directory)
---@return table|nil { root_dir = "/path", config_file = "/path/.vscode/mcp.json" } or nil
function M.find_workspace_config(look_for_patterns, start_dir)
    start_dir = start_dir or vim.fn.getcwd()
    local current_dir = vim.fs.normalize(start_dir)

    -- Search upward until we hit the filesystem root
    while current_dir and current_dir ~= "" do
        -- Check each pattern in order
        for _, pattern in ipairs(look_for_patterns) do
            local config_file = vim.fs.joinpath(current_dir, pattern)
            local stat = uv.fs_stat(config_file)
            if stat and stat.type == "file" then
                return {
                    root_dir = current_dir,
                    config_file = config_file,
                }
            end
        end

        -- Move up one directory
        local parent_dir = vim.fs.dirname(current_dir)
        if not parent_dir or parent_dir == current_dir then
            break
        end
        current_dir = parent_dir
    end

    return nil
end

---Hash workspace path to generate a consistent port
---@param workspace_path string Absolute path to workspace root
---@param port_range table {min: number, max: number}
---@return number Generated port number
function M.generate_workspace_port(workspace_path, port_range)
    -- Simple hash function using string bytes
    local hash = 0
    for i = 1, #workspace_path do
        hash = (hash * 31 + string.byte(workspace_path, i)) % 2147483647
    end

    -- Map hash to port range
    local range_size = port_range.max - port_range.min + 1
    return port_range.min + (hash % range_size)
end

---Check if a port is available
---@param port number Port number to check
---@return boolean True if port is available
function M.is_port_available(port)
    local handle = uv.new_tcp()
    if not handle then
        return false
    end

    local bound = handle:bind("127.0.0.1", port)
    local listening = bound == 0 and handle:listen(1, function() end) or nil
    handle:close()

    return listening == 0
end

---Find next available port starting from generated port
---@param workspace_path string Workspace root path
---@param port_range table {min: number, max: number}
---@param max_attempts? number Maximum attempts to find a port (default: 100)
---@return number|nil Available port number or nil if none found
function M.find_available_port(workspace_path, port_range, max_attempts)
    max_attempts = max_attempts or 100

    local base_port = M.generate_workspace_port(workspace_path, port_range)

    for i = 0, max_attempts - 1 do
        local port = base_port + i

        -- Wrap around if we exceed max port
        if port > port_range.max then
            port = port_range.min + (port - port_range.max - 1)
        end

        if M.is_port_available(port) then
            return port
        end
    end

    return nil
end

---Get the path to the global workspace cache file
---@return string Absolute path to workspace cache file
function M.get_workspace_cache_path()
    -- Get home directory using Neovim's cross-platform approach
    local home = vim.fn.expand("~")

    if not home or home == "~" then
        -- Fallback to environment variables if expand fails
        home = os.getenv("HOME")
            or os.getenv("USERPROFILE")
            or (os.getenv("HOMEDRIVE") and os.getenv("HOMEPATH") and (os.getenv("HOMEDRIVE") .. os.getenv("HOMEPATH")))
    end

    if not home then
        error("Unable to determine user home directory")
    end

    -- Check for legacy path first (same logic as backend)
    local legacy_path = vim.fs.joinpath(home, ".mcp-hub", "workspaces.json")

    -- Use legacy path if it exists (matching backend behavior)
    if vim.fn.filereadable(legacy_path) == 1 then
        return legacy_path
    end

    -- Otherwise use XDG-compliant path
    local xdg_state = os.getenv("XDG_STATE_HOME")
    local state_home = (xdg_state and xdg_state ~= "") and xdg_state or vim.fs.joinpath(home, ".local", "state")
    local cache_dir = vim.fs.joinpath(state_home, "mcp-hub")
    return vim.fs.joinpath(cache_dir, "workspaces.json")
end

---Read the global workspace cache from mcp-hub's state directory
---@return table Table of workspace_path -> {pid, port, startTime}
function M.read_workspace_cache()
    local cache_path = M.get_workspace_cache_path()
    if not uv.fs_stat(cache_path) then
        return {}
    end

    local fd = io.open(cache_path, "r")
    if not fd then
        return {}
    end
    local content = fd:read("*a")
    fd:close()
    if not content or content == "" then
        return {}
    end

    local success, cache = utils.json_decode(content)
    if not success then
        vim.notify("Failed to parse workspace cache: " .. cache_path, vim.log.levels.WARN)
        return {}
    end

    return cache or {}
end

---Check if a process is still running
---@param pid number Process ID to check
---@return boolean True if process is running
function M.is_process_running(pid)
    if not pid or type(pid) ~= "number" or pid <= 0 then
        return false
    end

    -- uv.kill returns 0 when alive or (nil, err_code) when dead/inaccessible.
    local ok, ret, err = pcall(uv.kill, pid, 0)
    return ok and (ret == 0 or err == "EPERM")
end

---Get active hub info for a workspace
---@param port string current port of the hub
---@return table|nil {port, pid, startTime, config_files} or nil if no active hub
function M.get_workspace_hub_info(port)
    port = tostring(port) -- Ensure port is a string
    local cache = M.read_workspace_cache()
    local entry = cache[port]

    if not entry then
        return nil
    end

    -- Check if the process is still running
    if not M.is_process_running(entry.pid) then
        return nil
    end

    return entry
end

local function normalize_path_list(paths)
    local out = {}
    for i, p in ipairs(paths or {}) do
        out[i] = type(p) == "string" and vim.fs.normalize(p) or p
    end
    return out
end

-- Enhanced function to find matching hub by workspace + config
function M.find_matching_workspace_hub(workspace_path, config_files)
    local cache = M.read_workspace_cache()
    local target_workspace = vim.fs.normalize(workspace_path)
    local target_configs = normalize_path_list(config_files)

    -- Search through ALL cache entries (keyed by port now)
    for _, entry in pairs(cache) do
        -- Check if workspace matches (normalized across Windows/POSIX separators)
        if type(entry.cwd) == "string" and vim.fs.normalize(entry.cwd) == target_workspace then
            -- Check if config files match
            if vim.deep_equal(normalize_path_list(entry.config_files), target_configs) then
                -- Check if process is still running
                if M.is_process_running(entry.pid) then
                    return {
                        port = entry.port,
                        pid = entry.pid,
                        startTime = entry.startTime,
                        config_files = entry.config_files,
                        workspace_path = entry.cwd,
                    }
                end
            end
        end
    end

    return nil
end

---Check if workspace mode is enabled
---@return boolean True if workspace mode is enabled
function M.is_workspace_enabled()
    local State = require("mcphub.state")
    return State.config and State.config.workspace and State.config.workspace.enabled == true
end

return M
