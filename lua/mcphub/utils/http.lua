local M = {}

local STATUS_MARKER = "\n__MCPHUB_HTTP_STATUS__:"

---Parse curl's stdout with trailing status marker into `{ status, body, exit, stderr }`.
---@param obj vim.SystemCompleted
---@return { status: integer, body: string, exit: integer, stderr: string }
local function to_response(obj)
    local stdout = obj.stdout or ""
    local body, status_str = stdout:match("^(.*)\n__MCPHUB_HTTP_STATUS__:(%d+)$")
    if not body then
        -- Handle empty response body (stdout is just "\n__MCPHUB_HTTP_STATUS__:200")
        status_str = stdout:match("^__MCPHUB_HTTP_STATUS__:(%d+)$")
        if status_str then
            body = ""
        else
            body = stdout
            status_str = "0"
        end
    end
    return {
        status = tonumber(status_str) or 0,
        body = body,
        exit = obj.code or 0,
        stderr = obj.stderr or "",
    }
end

---@class MCPHub.HttpRequestOpts
---@field url string
---@field method? string
---@field headers? table<string, string>
---@field body? string
---@field raw? string[] Extra raw curl flags (e.g. `--header @authfile`, `--connect-timeout`)
---@field callback? fun(response: { status: integer, body: string, exit: integer, stderr: string })
---@field on_error? fun(err: { exit: integer, stderr: string, message: string })

---Execute an HTTP request via `curl` using `vim.system` (no plenary.curl).
---Passes request bodies via stdin (`--data-binary @-`) to avoid argv size limits and `ps` exposure.
---@param opts MCPHub.HttpRequestOpts
---@return { status: integer, body: string, exit: integer, stderr: string }|nil
function M.request(opts)
    local cmd = {
        "curl",
        "-sS",
        "-w",
        STATUS_MARKER .. "%{http_code}",
    }

    if opts.method and opts.method ~= "" then
        vim.list_extend(cmd, { "-X", opts.method })
    end

    for key, value in pairs(opts.headers or {}) do
        vim.list_extend(cmd, { "-H", string.format("%s: %s", key, value) })
    end

    if opts.raw then
        vim.list_extend(cmd, opts.raw)
    end

    local sys_opts = { text = false }
    if opts.body ~= nil then
        vim.list_extend(cmd, { "--data-binary", "@-" })
        sys_opts.stdin = opts.body
    end

    table.insert(cmd, opts.url)

    if opts.callback then
        vim.system(cmd, sys_opts, function(obj)
            if obj.code ~= 0 and opts.on_error then
                local stderr = obj.stderr or ""
                opts.on_error({
                    exit = obj.code,
                    stderr = stderr,
                    message = stderr ~= "" and stderr or string.format("curl failed with exit code %d", obj.code),
                })
                return
            end
            opts.callback(to_response(obj))
        end)
        return nil
    end

    local obj = vim.system(cmd, sys_opts):wait()
    return to_response(obj)
end

return M
