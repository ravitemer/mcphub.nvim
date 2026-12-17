local buf_utils = require("mcphub.native.neovim.utils.buffer")
local mcphub = require("mcphub")
local uv = vim.uv or vim.loop

local DEFAULT_BUFFER_MAX_LINES = 500
local MAX_QUICKFIX_PREVIEW = 30

local function canonical_path(path)
    if type(path) ~= "string" or path == "" then
        return ""
    end
    local abs = vim.fn.fnamemodify(path, ":p")
    local real = uv.fs_realpath(abs) or abs
    return vim.fs.normalize(real)
end

local function get_attached_lsp_names(bufnr)
    local ok, clients = pcall(vim.lsp.get_clients, { bufnr = bufnr })
    if not ok or type(clients) ~= "table" then
        return {}
    end
    local names = {}
    for _, client in ipairs(clients) do
        if type(client.name) == "string" and client.name ~= "" then
            table.insert(names, client.name)
        end
    end
    return names
end

local function count_buffer_diagnostics(bufnr)
    local diags = vim.diagnostic.get(bufnr)
    local errors, warns = 0, 0
    for _, d in ipairs(diags) do
        if d.severity == vim.diagnostic.severity.ERROR then
            errors = errors + 1
        elseif d.severity == vim.diagnostic.severity.WARN then
            warns = warns + 1
        end
    end
    return errors, warns, #diags
end

local function get_visual_selection(bufnr, line_count)
    local ok_s, start_mark = pcall(vim.api.nvim_buf_get_mark, bufnr, "<")
    local ok_e, end_mark = pcall(vim.api.nvim_buf_get_mark, bufnr, ">")
    if not ok_s or not ok_e or not start_mark or not end_mark then
        return nil
    end
    local s_line, s_col = start_mark[1], start_mark[2]
    local e_line, e_col = end_mark[1], end_mark[2]
    if s_line <= 0 or e_line <= 0 or e_line < s_line or s_line > line_count then
        return nil
    end
    e_line = math.min(e_line, line_count)
    -- Cap preview at 80 lines so stale huge selections don't flood context
    local truncated = false
    local fetch_end = e_line
    if e_line - s_line + 1 > 80 then
        fetch_end = s_line + 79
        truncated = true
    end
    local ok_l, lines = pcall(vim.api.nvim_buf_get_lines, bufnr, s_line - 1, fetch_end, false)
    if not ok_l or type(lines) ~= "table" or #lines == 0 then
        return nil
    end
    return {
        start_line = s_line,
        start_col = s_col + 1,
        end_line = e_line,
        end_col = e_col + 1,
        lines = lines,
        truncated = truncated,
    }
end

local function resolve_target_buffer(req, params)
    local editor_info = req.editor_info or buf_utils.get_editor_info()
    if params.bufnr ~= nil then
        local bufnr = tonumber(params.bufnr)
        if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
            return nil, "Invalid or closed buffer number: " .. tostring(params.bufnr)
        end
        for _, info in ipairs(editor_info.buffers or {}) do
            if info.bufnr == bufnr then
                return info, nil
            end
        end
        return {
            bufnr = bufnr,
            filename = vim.api.nvim_buf_get_name(bufnr),
            filetype = vim.bo[bufnr].filetype,
            line_count = vim.api.nvim_buf_line_count(bufnr),
            is_modified = vim.bo[bufnr].modified,
            is_visible = #vim.fn.win_findbuf(bufnr) > 0,
        },
            nil
    end

    if type(params.path) == "string" and params.path ~= "" then
        local found = buf_utils.find_buffer(params.path)
        if found then
            return found, nil
        end
        local target_real = canonical_path(params.path)
        for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
            if vim.api.nvim_buf_is_valid(bufnr) and vim.api.nvim_buf_is_loaded(bufnr) then
                local name = vim.api.nvim_buf_get_name(bufnr)
                if name ~= "" and canonical_path(name) == target_real then
                    return {
                        bufnr = bufnr,
                        filename = name,
                        filetype = vim.bo[bufnr].filetype,
                        line_count = vim.api.nvim_buf_line_count(bufnr),
                        is_modified = vim.bo[bufnr].modified,
                        is_visible = #vim.fn.win_findbuf(bufnr) > 0,
                    },
                        nil
                end
            end
        end
        return nil,
            string.format(
                "No open Neovim buffer matches '%s'. Open it first or read it from disk.",
                tostring(params.path)
            )
    end

    local active = editor_info and editor_info.last_active
    if not active or not active.bufnr or not vim.api.nvim_buf_is_valid(active.bufnr) then
        return nil, "No active file buffer found in Neovim."
    end
    return active, nil
end

mcphub.add_tool("neovim", {
    name = "get_editor_state",
    title = "Get Neovim Editor State",
    description = "Inspect the live Neovim editor state: current working directory, active file/cursor position, latest visual selection, all open buffers (with unsaved/visible flags, LSP clients, and diagnostic counts), and quickfix list entries. Use this first when the user refers to 'this file', 'my cursor', 'open buffers', or 'the selection'.",
    annotations = {
        readOnlyHint = true,
        destructiveHint = false,
        idempotentHint = true,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            include_selection = {
                type = "boolean",
                description = "Include the latest visual selection from the active buffer if present (default: true)",
            },
            include_quickfix = {
                type = "boolean",
                description = "Include quickfix list entries if non-empty (default: true)",
            },
        },
    },
    handler = function(req, res)
        local params = req.params or {}
        local include_selection = params.include_selection ~= false
        local include_quickfix = params.include_quickfix ~= false
        local editor_info = req.editor_info or buf_utils.get_editor_info()
        local active = editor_info and editor_info.last_active
        local buffers = editor_info and editor_info.buffers or {}

        local sections = {
            "## Neovim Editor State",
            "CWD: " .. vim.fn.getcwd(),
        }

        if active and active.bufnr and vim.api.nvim_buf_is_valid(active.bufnr) then
            local cursor = active.cursor_pos or { 1, 0 }
            local lsp_names = get_attached_lsp_names(active.bufnr)
            local errs, warns = count_buffer_diagnostics(active.bufnr)
            table.insert(sections, "")
            table.insert(sections, "### Active Buffer")
            table.insert(sections, string.format("Path: %s", active.filename))
            table.insert(
                sections,
                string.format(
                    "Bufnr: %d | Filetype: %s | Lines: %d | Modified: %s",
                    active.bufnr,
                    active.filetype ~= "" and active.filetype or "none",
                    active.line_count or 0,
                    active.is_modified and "yes (unsaved)" or "no"
                )
            )
            table.insert(sections, string.format("Cursor: line %d, col %d", cursor[1], (cursor[2] or 0) + 1))
            table.insert(
                sections,
                string.format(
                    "LSP Clients: %s | Diagnostics: %d errors, %d warnings",
                    #lsp_names > 0 and table.concat(lsp_names, ", ") or "none",
                    errs,
                    warns
                )
            )

            if include_selection then
                local sel = get_visual_selection(active.bufnr, active.line_count or 0)
                if sel then
                    table.insert(sections, "")
                    table.insert(
                        sections,
                        string.format(
                            "### Last Visual Selection (lines %d-%d%s)",
                            sel.start_line,
                            sel.end_line,
                            sel.truncated and ", truncated to 80 lines" or ""
                        )
                    )
                    for idx, line in ipairs(sel.lines) do
                        table.insert(sections, string.format("%4d | %s", sel.start_line + idx - 1, line))
                    end
                end
            end
        else
            table.insert(sections, "")
            table.insert(sections, "### Active Buffer\nNone")
        end

        table.insert(sections, "")
        table.insert(sections, string.format("### Open Buffers (%d)", #buffers))
        if #buffers == 0 then
            table.insert(sections, "No listed file buffers open.")
        else
            for _, b in ipairs(buffers) do
                local flags = {}
                if active and b.bufnr == active.bufnr then
                    table.insert(flags, "active")
                end
                if b.is_visible then
                    table.insert(flags, "visible")
                end
                if b.is_modified then
                    table.insert(flags, "modified")
                end
                local errs, warns = count_buffer_diagnostics(b.bufnr)
                if errs > 0 or warns > 0 then
                    table.insert(flags, string.format("%dE/%dW", errs, warns))
                end
                local lsp_names = get_attached_lsp_names(b.bufnr)
                if #lsp_names > 0 then
                    table.insert(flags, "lsp:" .. table.concat(lsp_names, ","))
                end
                local flag_str = #flags > 0 and (" [" .. table.concat(flags, ", ") .. "]") or ""
                table.insert(
                    sections,
                    string.format("- #%d %s (%d lines)%s", b.bufnr, b.filename, b.line_count or 0, flag_str)
                )
            end
        end

        if include_quickfix then
            local qf = vim.fn.getqflist({ title = 1, items = 1 })
            local items = qf and qf.items or {}
            if #items > 0 then
                table.insert(sections, "")
                table.insert(
                    sections,
                    string.format(
                        "### Quickfix List (%d entries%s)",
                        #items,
                        qf.title and qf.title ~= "" and (": " .. qf.title) or ""
                    )
                )
                local shown = math.min(#items, MAX_QUICKFIX_PREVIEW)
                for i = 1, shown do
                    local item = items[i]
                    local fname = item.bufnr and item.bufnr > 0 and vim.api.nvim_buf_get_name(item.bufnr) or ""
                    if fname == "" then
                        fname = item.filename or "<no file>"
                    end
                    table.insert(
                        sections,
                        string.format("- %s:%d:%d: %s", fname, item.lnum or 0, item.col or 0, vim.trim(item.text or ""))
                    )
                end
                if #items > shown then
                    table.insert(sections, string.format("... (%d more quickfix entries)", #items - shown))
                end
            end
        end

        return res:text(table.concat(sections, "\n")):send()
    end,
})

mcphub.add_tool("neovim", {
    name = "get_buffer",
    title = "Read Live Neovim Buffer",
    description = "Read the live in-memory contents of an open Neovim buffer (including unsaved edits not yet written to disk), with line numbers and cursor marker. Defaults to the currently active buffer when neither path nor bufnr is provided.",
    annotations = {
        readOnlyHint = true,
        destructiveHint = false,
        idempotentHint = true,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            path = {
                type = "string",
                description = "Optional file path of an open Neovim buffer (defaults to the active buffer)",
            },
            bufnr = {
                type = "integer",
                description = "Optional Neovim buffer number (takes precedence over path)",
            },
            start_line = {
                type = "integer",
                description = "Optional 1-based start line (default: 1)",
            },
            end_line = {
                type = "integer",
                description = "Optional 1-based inclusive end line (defaults to up to 500 lines from start_line)",
            },
        },
    },
    handler = function(req, res)
        local params = req.params or {}
        local target, err = resolve_target_buffer(req, params)
        if not target then
            return res:error(err)
        end

        local total = vim.api.nvim_buf_line_count(target.bufnr)
        local start_line = math.max(1, tonumber(params.start_line) or 1)
        local requested_end = tonumber(params.end_line)
        local end_line = requested_end and math.min(total, math.max(start_line, requested_end))
            or math.min(total, start_line + DEFAULT_BUFFER_MAX_LINES - 1)

        if total == 0 then
            return res:text(string.format("Buffer #%d (%s) is empty.", target.bufnr, target.filename)):send()
        end
        if start_line > total then
            return res:error(string.format("start_line %d exceeds buffer length (%d lines).", start_line, total))
        end

        local ok_lines, lines = pcall(vim.api.nvim_buf_get_lines, target.bufnr, start_line - 1, end_line, false)
        if not ok_lines or type(lines) ~= "table" then
            return res:error("Failed to read buffer lines from Neovim.")
        end

        local cursor_line = target.cursor_pos and target.cursor_pos[1] or nil
        local out = {
            string.format(
                "Buffer #%d: %s (lines %d-%d of %d, filetype=%s, modified=%s%s)",
                target.bufnr,
                target.filename,
                start_line,
                end_line,
                total,
                target.filetype ~= "" and target.filetype or "none",
                target.is_modified and "yes" or "no",
                cursor_line and string.format(", cursor=line %d", cursor_line) or ""
            ),
            string.rep("-", 60),
        }

        for idx, line in ipairs(lines) do
            local lnum = start_line + idx - 1
            local marker = (cursor_line and lnum == cursor_line) and ">" or " "
            table.insert(out, string.format("%s %4d | %s", marker, lnum, line))
        end

        if end_line < total then
            table.insert(
                out,
                string.format("... (%d more lines; pass start_line=%d to continue)", total - end_line, end_line + 1)
            )
        end

        return res:text(table.concat(out, "\n")):send()
    end,
})

mcphub.add_tool("neovim", {
    name = "open_location",
    title = "Jump to Location in Neovim",
    description = "Open a file at a specific 1-based line and column in the user's Neovim editor window (non-destructive navigation), and optionally populate the quickfix list with related locations.",
    annotations = {
        readOnlyHint = false,
        destructiveHint = false,
        idempotentHint = true,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            path = {
                type = "string",
                description = "Path to the file to open in Neovim",
            },
            line = {
                type = "integer",
                description = "1-based line number to place the cursor on (default: 1)",
            },
            column = {
                type = "integer",
                description = "1-based column number to place the cursor on (default: 1)",
            },
            quickfix = {
                type = "array",
                description = "Optional list of locations to populate Neovim's quickfix list",
                items = {
                    type = "object",
                    properties = {
                        path = { type = "string", description = "File path" },
                        line = { type = "integer", description = "1-based line number" },
                        column = { type = "integer", description = "1-based column number" },
                        text = { type = "string", description = "Description or line text" },
                    },
                    required = { "path", "line" },
                },
            },
            quickfix_title = {
                type = "string",
                description = "Optional title for the quickfix list when quickfix entries are supplied",
            },
        },
        required = { "path" },
    },
    handler = function(req, res)
        local params = req.params or {}
        if type(params.path) ~= "string" or params.path == "" then
            return res:error("path is required.")
        end

        local abs_path = vim.fn.fnamemodify(params.path, ":p")
        if vim.fn.filereadable(abs_path) ~= 1 and not buf_utils.find_buffer(abs_path) then
            return res:error("File not found: " .. params.path)
        end

        local bufnr = buf_utils.open_file_in_editor(abs_path)
        if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
            return res:error("Failed to open file in Neovim: " .. params.path)
        end

        local total = math.max(1, vim.api.nvim_buf_line_count(bufnr))
        local line = math.min(total, math.max(1, tonumber(params.line) or 1))
        local col = math.max(0, (tonumber(params.column) or 1) - 1)
        local win = vim.api.nvim_get_current_win()
        pcall(vim.api.nvim_win_set_cursor, win, { line, col })
        pcall(vim.cmd, "normal! zz")

        local qf_msg = ""
        if type(params.quickfix) == "table" and #params.quickfix > 0 then
            local qf_items = {}
            for _, item in ipairs(params.quickfix) do
                if type(item) == "table" and type(item.path) == "string" and item.path ~= "" then
                    table.insert(qf_items, {
                        filename = vim.fn.fnamemodify(item.path, ":p"),
                        lnum = math.max(1, tonumber(item.line) or 1),
                        col = math.max(1, tonumber(item.column) or 1),
                        text = tostring(item.text or ""),
                    })
                end
            end
            if #qf_items > 0 then
                vim.fn.setqflist({}, "r", {
                    title = params.quickfix_title or "MCPHub Locations",
                    items = qf_items,
                })
                qf_msg = string.format(" and populated quickfix list (%d entries)", #qf_items)
            end
        end

        return res:text(string.format("Opened %s at line %d, col %d in Neovim%s.", abs_path, line, col + 1, qf_msg))
            :send()
    end,
})
