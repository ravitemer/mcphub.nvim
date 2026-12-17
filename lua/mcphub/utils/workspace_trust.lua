-- Workspace approvals are specific to MCPHub. Never grant editor-wide trust
-- or apply the tool-call auto-approval setting to programs in a checkout.
local M = {}
local uv = vim.uv or vim.loop

local function normalize_path(path)
    local resolved = uv.fs_realpath(path) or vim.fn.fnamemodify(path, ":p")
    return vim.fs.normalize(resolved)
end

local function record_path(path)
    return vim.fs.joinpath(vim.fn.stdpath("state"), "mcphub", "workspace-trust", vim.fn.sha256(normalize_path(path)))
end

local function read_file(path)
    local stat = uv.fs_lstat(path)
    if not stat or stat.type ~= "file" then
        return
    end
    local file = io.open(path, "rb")
    if not file then
        return
    end
    local content = file:read("*a")
    file:close()
    return content
end

local function remember(path, decision)
    -- Replace a single decision atomically, without storing file contents.
    local dest = record_path(path)
    vim.fn.mkdir(vim.fs.dirname(dest), "p", 448)
    local tmp = dest .. "." .. tostring(uv.os_getpid()) .. "." .. tostring(uv.hrtime()) .. ".tmp"
    local fd = assert(uv.fs_open(tmp, "wx", 384))
    local count = uv.fs_write(fd, decision, 0)
    uv.fs_close(fd)
    if count ~= #decision or not uv.fs_rename(tmp, dest) then
        uv.fs_unlink(tmp)
        return false
    end
    return true
end

local function notice_marker_path()
    return vim.fs.joinpath(vim.fn.stdpath("state"), "mcphub", "workspace-optin-notice-dismissed")
end

function M.should_show_optin_notice(config)
    if type(config) ~= "table" or config.server_url then
        return false
    end
    if config.workspace and config.workspace.enabled == true then
        return false
    end
    return not uv.fs_lstat(notice_marker_path())
end

function M.dismiss_optin_notice()
    local marker = notice_marker_path()
    vim.fn.mkdir(vim.fs.dirname(marker), "p", 448)
    local fd = uv.fs_open(marker, "w", 384)
    if not fd then
        return false
    end
    uv.fs_write(fd, "1\n", 0)
    uv.fs_close(fd)
    return true
end

function M.global_hub_cwd()
    local dir = vim.fs.joinpath(vim.fn.stdpath("state"), "mcphub", "global")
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

function M.forget(path)
    local record = record_path(path)
    return not uv.fs_lstat(record) or uv.fs_unlink(record)
end

---@param path string Absolute path discovered by MCPHub
---@param done fun(digest?:string)
function M.review(path, done)
    local cwd = vim.fn.getcwd()
    local content = read_file(path)
    if not content or content:find("\0", 1, true) or path:find("[%c]") then
        return done(nil)
    end
    local log = require("mcphub.utils.log")
    local digest = vim.fn.sha256(content)
    local previous = read_file(record_path(path))
    if previous == "allow " .. digest then
        log.debug("Workspace config allowed (remembered): " .. path)
        return done(digest)
    elseif previous == "deny " .. digest then
        log.debug("Workspace config denied (remembered): " .. path)
        return done(nil)
    end

    local Text = require("mcphub.utils.text")
    local hl = Text.highlights
    local lines = {
        { { path, hl.info } },
        { { "This file can start programs with your permissions.", hl.warn } },
        { { "Allow or deny this version. Skip uses global servers for now.", hl.text } },
        { { "j/k scroll   Tab select   Enter confirm   Esc skip", hl.muted } },
        { { previous and "── File changed ──" or "── File contents ──", hl.header } },
    }
    local options = {
        title = " MCPHub · Review workspace ",
        default = "cancel",
        labels = { yes = "Y Allow", no = "N Deny", cancel = "C Skip" },
        max_width = 96,
        preview = vim.split(content, "\n", { plain = true }),
    }
    local function finish(confirmed, cancelled)
        if cancelled or vim.fn.getcwd() ~= cwd then
            log.info("Workspace config skipped (using global servers): " .. path)
            return done(nil)
        end
        if read_file(path) ~= content then
            log.warn("Workspace file changed during review; using global servers: " .. path)
            vim.notify("Workspace file changed during review. Using global servers.", vim.log.levels.WARN)
            return done(nil)
        end
        local ok, saved = pcall(remember, path, (confirmed and "allow " or "deny ") .. digest)
        if not ok or not saved then
            log.warn("Could not save workspace decision; using global servers: " .. path)
            vim.notify("Could not save the workspace decision. Using global servers.", vim.log.levels.WARN)
            return done(nil)
        end
        log.info(string.format("Workspace config %s: %s", confirmed and "approved" or "denied", path))
        done(confirmed and digest or nil)
    end
    require("mcphub.utils.ui").confirm(lines, options, finish)
end

return M
