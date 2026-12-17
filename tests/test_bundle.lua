local T = MiniTest.new_set()
local eq = MiniTest.expect.equality
local bundle = require("mcphub.utils.bundle")
local version = require("mcphub.utils.version")
local pin = version.REQUIRED_NODE_VERSION.string

-- Only the npm subprocess and its resulting CLI are synthetic. Use real
-- directories and selector reads and writes, including the final rename.
local function fixture(test)
    local root = vim.fn.tempname() .. " with spaces"
    local parent = root .. "/bundled"
    local old = parent .. "/mcp-hub"
    vim.fn.mkdir(old, "p")
    vim.fn.writefile({ "keep" }, old .. "/previous")
    local settings = { code = 0, report = "local-auth-v1 " .. pin, calls = 0 }
    local original, rename = vim.system, vim.uv.fs_rename
    vim.system = function(args, opts)
        local result
        if vim.tbl_contains(args, "install") then
            settings.calls = settings.calls + 1
            settings.args = args
            settings.dir = opts.cwd
            local binary = bundle.binary(opts.cwd)
            vim.fn.mkdir(vim.fn.fnamemodify(binary, ":h"), "p")
            vim.fn.writefile({ "fake executable" }, binary)
            result = { code = settings.code, stderr = "npm error code EACCES\nprivate" }
        else
            result = { code = 0, stdout = settings.report }
        end
        return {
            wait = function()
                return result
            end,
        }
    end
    local ok, reason = pcall(test, root, settings)
    vim.system, vim.uv.fs_rename = original, rename
    local kept = vim.fn.filereadable(old .. "/previous")
    vim.fn.delete(root, "rf")
    assert(ok, reason)
    eq(kept, 1)
end

T["successful build pins npm, switches to verified copy and reuses it offline"] = function()
    fixture(function(root, settings)
        eq(bundle.current(root), root .. "/bundled/mcp-hub")
        bundle.build(root, version)
        eq(vim.tbl_contains(settings.args, "mcp-hub@" .. pin), true)
        eq(vim.tbl_contains(settings.args, "--ignore-scripts"), true)
        eq(bundle.current(root), settings.dir)
        bundle.build(root, version)
        eq(settings.calls, 1)
    end)
end

T["npm failure reports only the error code, keeps the old copy and allows retry"] = function()
    fixture(function(root, settings)
        settings.code = 1
        local ok, err = pcall(bundle.build, root, version)
        eq(ok, false)
        eq(err:find("EACCES", 1, true) ~= nil, true)
        eq(err:find("private", 1, true), nil)
        eq(vim.fn.isdirectory(settings.dir), 0)
        eq(bundle.current(root), root .. "/bundled/mcp-hub")
        settings.code = 0
        bundle.build(root, version)
        eq(bundle.current(root), settings.dir)
    end)
end

T["a plain version or unexpected newer binary cannot replace the selected bundle"] = function()
    fixture(function(root, settings)
        bundle.build(root, version)
        local current = bundle.current(root)
        for _, report in ipairs({ pin, "local-auth-v1 " .. version.REQUIRED_NODE_VERSION.major .. ".9999.9999" }) do
            settings.report = report
            local ok = pcall(bundle.build, root, version)
            eq(ok, false)
            eq(bundle.current(root), current)
            eq(vim.fn.isdirectory(settings.dir), 0)
        end
    end)
end

T["failed selector replacement leaves the previous selection usable"] = function()
    fixture(function(root, settings)
        local name = "mcp-hub-1.0.0-abcdef"
        vim.fn.writefile({ name }, root .. "/bundled/current")
        vim.uv.fs_rename = function()
            return nil, "simulated failure"
        end
        local ok, err = pcall(bundle.build, root, version)
        eq(ok, false)
        eq(err:find("Cannot activate", 1, true) ~= nil, true)
        eq(bundle.current(root), root .. "/bundled/" .. name)
        eq(vim.fn.isdirectory(settings.dir), 0)
    end)
end

T["ignore incomplete builds and reject malformed selectors"] = function()
    fixture(function(root)
        vim.fn.mkdir(root .. "/bundled/mcp-hub-1.0.0-abcdef")
        eq(bundle.current(root), root .. "/bundled/mcp-hub")
        for _, contents in ipairs({ { "../other" }, { "mcp-hub-1.0.0-abcdef", "extra" }, {} }) do
            vim.fn.writefile(contents, root .. "/bundled/current")
            eq(bundle.current(root), nil)
        end
    end)
end

return T
