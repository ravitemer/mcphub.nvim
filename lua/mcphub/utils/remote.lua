-- Remote hub settings are independent of the local CLI and workspace files.
local M = {}

function M.validate(config)
    local url = config.server_url
    if not url then
        return true
    end
    local authority = type(url) == "string" and url:match("^https://([^/]+)")
    if not authority or url:find("[%s%c\\?#@]") or not authority:match("^[%w%.%-%[%]:]+$") then
        return false, "Use an HTTPS server_url without credentials, query parameters or fragments."
    end
    local file = config.remote_auth_file
    if type(file) ~= "string" or not (file:match("^/") or file:match("^%a:[/\\]")) or file:find("[%c]") then
        return false, "Set remote_auth_file to the absolute path of a private gateway header file."
    end
    local uv = vim.uv or vim.loop
    local real = uv.fs_realpath(file)
    if real and real:lower():gsub("\\", "/"):match("/mcp%-hub/auth/%d+[%w.]*%.header$") then
        return false, "Local hub credentials cannot be used with a remote gateway."
    end
    local stat = uv.fs_lstat(file)
    if
        not stat
        or stat.type ~= "file"
        or stat.size > 4096
        or (uv.getuid and (stat.uid ~= uv.getuid() or bit.band(stat.mode, 63) ~= 0))
    then
        return false, "Use a private, user-owned remote_auth_file (0600 on Unix)."
    end
    local ok, lines = pcall(vim.fn.readfile, file, "", 2)
    if not ok or #lines ~= 1 or not lines[1]:match("^Authorization: Bearer [%w%._~+/%-]+=*$") then
        return false, "The gateway file must contain one Authorization bearer header."
    end
    return true
end

return M
