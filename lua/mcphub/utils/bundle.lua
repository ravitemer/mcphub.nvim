-- Shared with the standalone build hook. A selector contains a single directory
-- name, never an executable path or user-supplied command.
local M = {}
local uv = vim.uv or vim.loop

function M.current(root)
    local selector = root .. "/bundled/current"
    if vim.fn.filereadable(selector) == 1 then
        local ok, lines = pcall(vim.fn.readfile, selector, "", 2)
        if ok and #lines == 1 and lines[1]:match("^mcp%-hub%-%d+%.%d+%.%d+%-%w+$") then
            return root .. "/bundled/" .. lines[1]
        end
        -- Never silently use a legacy install if the selector is corrupt.
        return nil
    end
    return root .. "/bundled/mcp-hub"
end

function M.binary(dir)
    return dir .. "/node_modules/.bin/mcp-hub" .. (vim.fn.has("win32") == 1 and ".cmd" or "")
end

local function verify(dir, version)
    if not dir then
        return false
    end
    local binary = M.binary(dir)
    if vim.fn.filereadable(binary) ~= 1 then
        return false
    end
    local windows = vim.fn.has("win32") == 1
    local result = version.probe({
        cmd = windows and "cmd.exe" or binary,
        cmdArgs = windows and { "/D", "/C", binary } or {},
        install_mode = "bundled",
    })
    return result.ok and result.version == version.REQUIRED_NODE_VERSION.string
end

local function install(dir, pin)
    -- Own the npm project so a parent package.json cannot redirect the install.
    assert(vim.fn.writefile({ '{"name":"mcphub-nvim-bundle","private":true}' }, dir .. "/package.json") == 0)
    local args = vim.fn.has("win32") == 1 and { "cmd.exe", "/D", "/C", "npm.cmd" } or { "npm" }
    vim.list_extend(args, {
        "install",
        "mcp-hub@" .. pin,
        "--no-save",
        "--package-lock=false",
        "--workspaces=false",
        "--ignore-scripts",
        "--no-audit",
        "--no-fund",
    })
    local ok, job = pcall(vim.system, args, { cwd = dir, text = true, timeout = 120000 })
    if not ok then
        error("Cannot start npm. Check Neovim's PATH.", 0)
    end
    local result = job:wait(121000)
    if result.code ~= 0 or (result.signal or 0) ~= 0 then
        -- Registry errors can contain credentials. Only surface the diagnostic code.
        local code = (result.stderr or ""):match("npm %S+ code ([A-Z][A-Z0-9_]+)")
        local reason = result.code == 124 and "timeout" or code or ("exit " .. tostring(result.code))
        error("npm install failed (" .. reason .. "). Check npm access and retry the build.", 0)
    end
end

function M.build(root, version)
    local pin = version.REQUIRED_NODE_VERSION.string
    if verify(M.current(root), version) then
        return "Verified existing mcp-hub " .. pin
    end

    local parent = root .. "/bundled"
    vim.fn.mkdir(parent, "p")
    -- Each concurrent build owns only its new directory. Existing processes
    -- continue to use their original paths, even during and after activation.
    local dir, err = uv.fs_mkdtemp(parent .. "/mcp-hub-" .. pin .. "-XXXXXX")
    if not dir then
        error("Cannot create MCPHub bundle directory: " .. tostring(err), 0)
    end
    local ok, message = pcall(function()
        install(dir, pin)
        if not verify(dir, version) then
            error("Installed mcp-hub failed verification. Expected " .. pin .. " with local authentication v1.", 0)
        end
        local pending = dir .. "/.current"
        assert(vim.fn.writefile({ vim.fn.fnamemodify(dir, ":t") }, pending) == 0)
        -- Rename a small file on the same filesystem. No gap with a missing CLI.
        local published, failure = uv.fs_rename(pending, parent .. "/current")
        if not published then
            error("Cannot activate bundle: " .. tostring(failure), 0)
        end
    end)
    if not ok then
        vim.fn.delete(dir, "rf")
        error("MCPHub bundle was not activated. " .. tostring(message), 0)
    end
    return "Installed and verified mcp-hub " .. pin
end

return M
