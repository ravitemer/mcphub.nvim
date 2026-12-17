local buf_utils = require("mcphub.native.neovim.utils.buffer")
local lsp_utils = require("mcphub.native.neovim.utils.lsp")
local mcphub = require("mcphub")

local M = {}

local SEVERITY_LABEL = {
    [vim.diagnostic.severity.ERROR] = "ERROR",
    [vim.diagnostic.severity.WARN] = "WARN",
    [vim.diagnostic.severity.INFO] = "INFO",
    [vim.diagnostic.severity.HINT] = "HINT",
}

local function format_diag_list(diags, limit)
    local out = {}
    local shown = math.min(#diags, limit or 50)
    for i = 1, shown do
        local d = diags[i]
        local fname = d.bufnr and vim.api.nvim_buf_is_valid(d.bufnr) and vim.api.nvim_buf_get_name(d.bufnr)
            or "<buffer>"
        local sev = SEVERITY_LABEL[d.severity] or "UNKNOWN"
        local src = d.source and (" [" .. d.source .. "]") or ""
        local code = d.code and (" (" .. tostring(d.code) .. ")") or ""
        table.insert(
            out,
            string.format(
                "- %s %s:%d:%d%s%s: %s",
                sev,
                fname,
                (d.lnum or 0) + 1,
                (d.col or 0) + 1,
                src,
                code,
                d.message
            )
        )
    end
    if #diags > shown then
        table.insert(out, string.format("... (%d more diagnostics omitted)", #diags - shown))
    end
    return table.concat(out, "\n")
end

mcphub.add_prompt("neovim", {
    name = "fix_diagnostics",
    title = "Fix Neovim Diagnostics",
    description = "Inspect live LSP/linter diagnostics in the active buffer (or workspace) and fix the root causes",
    arguments = {
        {
            name = "scope",
            description = "Diagnostic scope: 'buffer' (default) or 'workspace'",
            default = "buffer",
            required = false,
        },
    },
    handler = function(req, res)
        local scope = (req.params and req.params.scope == "workspace") and "workspace" or "buffer"
        local editor_info = req.editor_info or buf_utils.get_editor_info()
        local active = editor_info and editor_info.last_active

        local diags
        local header
        if scope == "workspace" then
            diags = lsp_utils.get_all_diagnostics()
            header = "Workspace diagnostics across open Neovim buffers:"
        else
            if not active or not active.bufnr or not vim.api.nvim_buf_is_valid(active.bufnr) then
                return res:error("No active buffer found in Neovim.")
            end
            diags = vim.diagnostic.get(active.bufnr)
            for _, d in ipairs(diags) do
                d.bufnr = active.bufnr
            end
            header = string.format("Live diagnostics in %s:", active.filename)
        end

        table.sort(diags, function(a, b)
            local sa, sb = a.severity or 9, b.severity or 9
            if sa ~= sb then
                return sa < sb
            end
            return (a.lnum or 0) < (b.lnum or 0)
        end)

        local body
        if #diags == 0 then
            body = string.format(
                "%s\nNone currently reported.\n\nPlease inspect %s and confirm if there are any subtle bugs or issues.",
                header,
                active and active.filename or "the open buffers"
            )
        else
            body = string.format(
                "%s\n\n%s\n\nPlease explain the root cause of each diagnostic briefly and apply clean fixes (preferring `edit_file` so I can review the changes).",
                header,
                format_diag_list(diags, 50)
            )
        end

        return res:user():text(body):send()
    end,
})

mcphub.add_prompt("neovim", {
    name = "review_unsaved",
    title = "Review Unsaved Buffer Changes",
    description = "Review all unsaved in-memory Neovim buffer changes (diffed against disk) for bugs, edge cases, and regressions before saving",
    handler = function(req, res)
        local editor_info = req.editor_info or buf_utils.get_editor_info()
        local buffers = editor_info and editor_info.buffers or {}
        local diffs = {}

        for _, b in ipairs(buffers) do
            if
                b.is_modified
                and b.bufnr
                and vim.api.nvim_buf_is_valid(b.bufnr)
                and vim.api.nvim_buf_is_loaded(b.bufnr)
            then
                local live_lines = vim.api.nvim_buf_get_lines(b.bufnr, 0, -1, false)
                local live_text = table.concat(live_lines, "\n") .. "\n"
                local disk_text = ""
                if b.filename ~= "" and vim.fn.filereadable(b.filename) == 1 then
                    local ok_disk, disk_lines = pcall(vim.fn.readfile, b.filename)
                    if ok_disk and type(disk_lines) == "table" then
                        disk_text = table.concat(disk_lines, "\n") .. "\n"
                    end
                end
                local ok_diff, unified = pcall(vim.diff, disk_text, live_text, { result_type = "unified" })
                if ok_diff and type(unified) == "string" and unified ~= "" then
                    table.insert(diffs, string.format("### %s\n```diff\n%s```", b.filename, unified))
                end
            end
        end

        if #diffs == 0 then
            return res:user():text("There are currently no unsaved in-memory buffer modifications in Neovim."):send()
        end

        local prompt = "Please review these unsaved changes from my open Neovim buffers before I save them. "
            .. "Focus on correctness, edge cases, potential regressions, and missing error handling:\n\n"
            .. table.concat(diffs, "\n\n")
        return res:user():text(prompt):send()
    end,
})

mcphub.add_prompt("neovim", {
    name = "explain_cursor",
    title = "Explain Code at Cursor",
    description = "Explain the code at the current Neovim cursor position (or active visual selection) with surrounding context",
    handler = function(req, res)
        local editor_info = req.editor_info or buf_utils.get_editor_info()
        local active = editor_info and editor_info.last_active
        if not active or not active.bufnr or not vim.api.nvim_buf_is_valid(active.bufnr) then
            return res:error("No active buffer found in Neovim.")
        end

        local total = vim.api.nvim_buf_line_count(active.bufnr)
        local cursor_line = active.cursor_pos and active.cursor_pos[1] or 1
        local start_line = math.max(1, cursor_line - 25)
        local end_line = math.min(total, cursor_line + 25)
        local focus_label = string.format("line %d", cursor_line)

        -- Prefer valid visual selection if present
        local ok_s, s_mark = pcall(vim.api.nvim_buf_get_mark, active.bufnr, "<")
        local ok_e, e_mark = pcall(vim.api.nvim_buf_get_mark, active.bufnr, ">")
        if ok_s and ok_e and s_mark[1] > 0 and e_mark[1] >= s_mark[1] and e_mark[1] <= total then
            start_line = math.max(1, s_mark[1] - 5)
            end_line = math.min(total, math.min(e_mark[1] + 5, s_mark[1] + 90))
            focus_label = string.format("lines %d-%d", s_mark[1], e_mark[1])
        end

        local lines = vim.api.nvim_buf_get_lines(active.bufnr, start_line - 1, end_line, false)
        local numbered = {}
        for idx, line in ipairs(lines) do
            local lnum = start_line + idx - 1
            local marker = lnum == cursor_line and ">" or " "
            table.insert(numbered, string.format("%s %4d | %s", marker, lnum, line))
        end

        local prompt = string.format(
            "Explain the code around %s in `%s` (filetype: %s) — how it works, its inputs/outputs, and any subtle edge cases:\n\n```%s\n%s\n```",
            focus_label,
            active.filename,
            active.filetype ~= "" and active.filetype or "text",
            active.filetype or "",
            table.concat(numbered, "\n")
        )
        return res:user():text(prompt):send()
    end,
})

return M
