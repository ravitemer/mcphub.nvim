local M = {}

--- @class LogConfig
--- @field level number Default log level
--- @field to_file boolean Whether to log to file
--- @field file_path? string Path to log file
--- @field prefix string Prefix for log messages
local config = {
    level = vim.log.levels.ERROR,
    to_file = false,
    file_path = nil,
    prefix = "MCPHub",
}

--- Setup logger configuration
--- @param opts LogConfig
function M.setup(opts)
    config = vim.tbl_deep_extend("force", config, opts or {})

    -- Create log directory if logging to file
    if config.to_file and config.file_path then
        local path = vim.fn.fnamemodify(config.file_path, ":h")
        pcall(vim.fn.mkdir, path, "p", 448)
    end
end

local uv = vim.uv or vim.loop
local MAX_HISTORY = 200
local history = {}
local next_entry_id = 0
local on_entry_callback = nil

local function redact(str)
    if type(str) ~= "string" then
        return str
    end
    str = str:gsub("([Bb]earer%s+)[%w%.%-%_~%+/]+=*", "%1[REDACTED]")
    str = str:gsub("([Aa]uthorization%s*:%s*)[^\r\n\"'}]+", "%1[REDACTED]")
    for _, key in ipairs({ "code", "state", "access_token", "refresh_token", "id_token", "client_secret", "token" }) do
        str = str:gsub("([?&]" .. key .. "=)[^&%s\"'<>]+", "%1[REDACTED]")
    end
    return str
end

--- Format structured message
--- @param msg string|table Message or structured data
--- @param level_str string Level string for log prefix
--- @return string formatted_message
local function format_message(msg, level_str)
    local str = ""
    if type(msg) == "table" then
        -- Handle structured logs (from server)
        if msg.code and msg.message then
            local base = string.format("[%s] %s", msg.code, msg.message)
            if msg.data then
                str = string.format("%s\nData: %s", base, vim.inspect(msg.data))
            else
                str = base
            end
        else
            -- Regular table data
            str = vim.inspect(msg)
        end
    else
        str = tostring(msg)
    end
    return redact(str)
end

--- Write to log file
--- @param formatted string Formatted message
--- @param level_str string Level string
--- @param level number Log level
--- @return boolean success Whether the write was successful
local function write_to_file(formatted, level_str, level)
    -- Only write if:
    -- 1. File logging is enabled and path is set
    -- 2. Level meets minimum configured level
    if not (config.to_file and config.file_path) or level < config.level then
        return false
    end

    local timestamp = os.date("%H:%M:%S")
    local log_line = string.format("(%s) %s [%s] %s\n", uv.os_getpid(), timestamp, level_str, formatted)

    local fd = uv.fs_open(config.file_path, "a", 384)
    if fd then
        uv.fs_write(fd, log_line, -1)
        uv.fs_close(fd)
        return true
    end
    return false
end

--- Internal logging function
--- @param msg string|table Message or structured data
--- @param level number Log level
local function log_internal(msg, level)
    -- Buffer INFO/WARN/ERROR always; buffer DEBUG only when configured; skip TRACE heartbeats
    local should_buffer = level >= vim.log.levels.INFO
        or (level == vim.log.levels.DEBUG and config.level <= vim.log.levels.DEBUG)
    local should_emit = level >= config.level or level >= vim.log.levels.ERROR

    if not should_buffer and not should_emit then
        return
    end

    local level_str = ({
        [vim.log.levels.DEBUG] = "debug",
        [vim.log.levels.INFO] = "info",
        [vim.log.levels.WARN] = "warn",
        [vim.log.levels.ERROR] = "error",
        [vim.log.levels.TRACE] = "trace",
    })[level] or "unknown"

    local formatted = format_message(msg, level_str:upper())

    if should_buffer then
        next_entry_id = next_entry_id + 1
        local entry = {
            id = "plugin:" .. tostring(next_entry_id),
            type = level_str,
            message = formatted,
            timestamp = os.time(),
        }
        table.insert(history, entry)
        if #history > MAX_HISTORY then
            table.remove(history, 1)
        end
        if on_entry_callback then
            pcall(on_entry_callback, entry)
        end
    end

    if not should_emit then
        return
    end

    local wrote_to_file = write_to_file(formatted, level_str:upper(), level)

    -- Only notify if:
    -- 1. It's an error (always show errors) OR
    -- 2. Level meets minimum AND we didn't write to file
    if level >= vim.log.levels.ERROR or (level >= config.level and not wrote_to_file) then
        vim.schedule(function()
            vim.notify(formatted, level)
        end)
    end
end

--- Return a shallow copy of buffered plugin log entries
--- @return table[]
function M.get_history()
    return vim.list_slice(history)
end

--- Clear buffered plugin log entries
function M.clear_history()
    history = {}
end

--- Return configured plugin log file path when file logging is enabled
--- @return string|nil
function M.get_file_path()
    if config.to_file and config.file_path and config.file_path ~= "" then
        return config.file_path
    end
    return nil
end

--- Register an optional callback invoked when a new entry is buffered
--- @param cb? fun(entry: table)
function M.set_on_entry(cb)
    on_entry_callback = cb
end

--- Log a debug message
--- @param msg string|table
function M.debug(msg)
    log_internal(msg, vim.log.levels.DEBUG)
end

--- Log an info message
--- @param msg string|table
function M.info(msg)
    log_internal(msg, vim.log.levels.INFO)
end

--- Log a warning message
--- @param msg string|table
function M.warn(msg)
    log_internal(msg, vim.log.levels.WARN)
end

--- Log an error message
--- @param msg string|table
function M.error(msg)
    log_internal(msg, vim.log.levels.ERROR)
end

function M.trace(msg)
    log_internal(msg, vim.log.levels.TRACE)
end

--- Log with call stack information
--- @param msg string|table Message to log
--- @param level? number Log level (default: DEBUG)
function M.stack(msg, level)
    level = level or vim.log.levels.DEBUG

    -- Get call stack starting from level 3 to skip this function and log_internal
    local stack = {}
    local stack_level = 3

    while true do
        local info = debug.getinfo(stack_level, "Snl")
        if not info then
            break
        end

        local location = info.short_src .. ":" .. (info.currentline or "?")
        local func_name = info.name or "<anonymous>"

        table.insert(stack, string.format("  %s in %s", location, func_name))
        stack_level = stack_level + 1

        -- Limit stack depth to prevent spam
        if #stack >= 10 then
            table.insert(stack, "  ...")
            break
        end
    end

    local formatted_msg = msg
    if #stack > 0 then
        formatted_msg = msg .. "\nCall stack:\n" .. table.concat(stack, "\n")
    end

    log_internal(formatted_msg, level)
end

return M
