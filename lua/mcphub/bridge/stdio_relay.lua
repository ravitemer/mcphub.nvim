-- Zero-dependency stdio <-> IPC pipe relay for the mcphub.nvim Neovim MCP bridge.
-- Launched by ACP / MCP clients via:
--   nvim --headless -n --noplugin -i NONE -u NONE -l stdio_relay.lua <pipe_path>
-- Never writes diagnostics to stdout; stdout is reserved strictly for MCP JSON-RPC frames.

local M = {}

---@param pipe_path string|nil
---@return integer exit_code
function M.run(pipe_path)
    local uv = vim.uv or vim.loop

    if type(pipe_path) ~= "string" or pipe_path == "" then
        io.stderr:write("mcphub bridge relay: missing IPC pipe path argument\n")
        return 1
    end

    local stdin = uv.new_pipe(false)
    local stdout = uv.new_pipe(false)
    local sock = uv.new_pipe(false)

    if not stdin or not stdout or not sock then
        io.stderr:write("mcphub bridge relay: failed to initialize libuv pipes\n")
        return 1
    end

    local ok_in, err_in = pcall(stdin.open, stdin, 0)
    local ok_out, err_out = pcall(stdout.open, stdout, 1)
    if not ok_in or not ok_out then
        io.stderr:write("mcphub bridge relay: failed to open stdio: " .. tostring(err_in or err_out) .. "\n")
        return 1
    end

    local done = false
    local exit_code = 0
    local connected = false
    local stdin_eof = false
    local pending_to_sock = {}
    local closing = false

    local function safe_close(handle)
        if handle and not handle:is_closing() then
            pcall(handle.read_stop, handle)
            pcall(handle.close, handle)
        end
    end

    local function finish(code)
        if closing then
            return
        end
        closing = true
        exit_code = code or 0
        safe_close(stdin)
        safe_close(sock)
        if stdout and not stdout:is_closing() then
            pcall(stdout.shutdown, stdout, function()
                safe_close(stdout)
                done = true
            end)
        else
            done = true
        end
    end

    local function half_close_sock()
        if sock and not sock:is_closing() then
            -- Half-close write side only so any in-flight responses from Neovim still drain to stdout
            pcall(sock.shutdown, sock, function() end)
        end
    end

    -- Start reading stdin immediately so early JSON-RPC frames (e.g. initialize)
    -- are buffered while the IPC pipe connection completes.
    stdin:read_start(function(err, chunk)
        if err then
            finish(1)
            return
        end
        if not chunk then
            stdin_eof = true
            if connected then
                half_close_sock()
            end
            return
        end
        if connected then
            if not sock:is_closing() then
                sock:write(chunk, function(werr)
                    if werr then
                        finish(1)
                    end
                end)
            end
        else
            table.insert(pending_to_sock, chunk)
        end
    end)

    sock:connect(pipe_path, function(err)
        if err then
            io.stderr:write("mcphub bridge relay: failed to connect to Neovim bridge (" .. tostring(err) .. ")\n")
            finish(1)
            return
        end
        connected = true

        sock:read_start(function(rerr, data)
            if rerr then
                finish(1)
                return
            end
            if not data then
                finish(0)
                return
            end
            if not stdout:is_closing() then
                stdout:write(data, function(werr)
                    if werr then
                        finish(0)
                    end
                end)
            end
        end)

        if #pending_to_sock > 0 then
            local buffered = table.concat(pending_to_sock)
            pending_to_sock = {}
            sock:write(buffered, function(werr)
                if werr then
                    finish(1)
                    return
                end
                if stdin_eof then
                    half_close_sock()
                end
            end)
        elseif stdin_eof then
            half_close_sock()
        end
    end)

    -- Graceful termination on Unix signals
    if uv.new_signal and vim.fn.has("win32") == 0 then
        for _, sig in ipairs({ "sigint", "sigterm" }) do
            local handle = uv.new_signal()
            if handle then
                pcall(handle.start, handle, sig, function()
                    safe_close(handle)
                    finish(0)
                end)
            end
        end
    end

    -- Drive the libuv event loop without busy-waiting
    while not done do
        vim.wait(60000, function()
            return done
        end, 5)
    end

    return exit_code
end

local modname = ...
if modname == nil and type(_G.arg) == "table" and type(_G.arg[0]) == "string" then
    os.exit(M.run(_G.arg[1]))
end

return M
