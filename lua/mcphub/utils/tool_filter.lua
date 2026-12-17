local M = {}

local function escape_lua_pattern(str)
    return (str:gsub("([%^%$%(%)%%%.%[%]%+%-])", "%%%1"))
end

--- Convert a glob pattern (`*` and `?`) to an anchored Lua pattern.
---@param pattern string
---@return string
local function glob_to_lua_pattern(pattern)
    local collapsed = pattern:gsub("%*+", "*")
    local parts = {}
    local i = 1
    local len = #collapsed
    while i <= len do
        local ch = collapsed:sub(i, i)
        if ch == "*" then
            table.insert(parts, ".*")
        elseif ch == "?" then
            table.insert(parts, ".")
        else
            table.insert(parts, escape_lua_pattern(ch))
        end
        i = i + 1
    end
    return "^" .. table.concat(parts) .. "$"
end

--- Match a tool name against an exact name or `*`/`?` glob pattern.
---@param name string
---@param pattern string
---@return boolean
function M.matches_pattern(name, pattern)
    if type(name) ~= "string" or type(pattern) ~= "string" or pattern == "" then
        return false
    end
    if not pattern:find("*", 1, true) and not pattern:find("?", 1, true) then
        return name == pattern
    end
    return name:match(glob_to_lua_pattern(pattern)) ~= nil
end

--- Check whether a tool name matches any pattern in a list.
---@param name string
---@param patterns? string[]
---@return boolean
function M.matches_any(name, patterns)
    if type(patterns) ~= "table" then
        return false
    end
    for _, pattern in ipairs(patterns) do
        if M.matches_pattern(name, pattern) then
            return true
        end
    end
    return false
end

--- Determine if a tool is allowed under a server config's `enabled_tools` (allowlist)
--- and `disabled_tools` (denylist). Denylist always overrides allowlist.
---@param tool_name string
---@param server_config? table
---@return boolean
function M.is_tool_allowed(tool_name, server_config)
    if type(tool_name) ~= "string" or tool_name == "" then
        return false
    end
    if type(server_config) ~= "table" then
        return true
    end
    if type(server_config.enabled_tools) == "table" and vim.islist(server_config.enabled_tools) then
        if not M.matches_any(tool_name, server_config.enabled_tools) then
            return false
        end
    end
    if type(server_config.disabled_tools) == "table" and vim.islist(server_config.disabled_tools) then
        if M.matches_any(tool_name, server_config.disabled_tools) then
            return false
        end
    end
    return true
end

return M
