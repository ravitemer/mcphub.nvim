local buf_utils = require("mcphub.native.neovim.utils.buffer")
local lsp_utils = require("mcphub.native.neovim.utils.lsp")
local mcphub = require("mcphub")
local uv = vim.uv or vim.loop

local LSP_REQUEST_TIMEOUT_MS = 5000
local DEFAULT_DIAGNOSTICS_LIMIT = 100
local DEFAULT_LSP_LIMIT = 50

local function canonical_path(path)
    if type(path) ~= "string" or path == "" then
        return ""
    end
    local abs = vim.fn.fnamemodify(path, ":p")
    local real = uv.fs_realpath(abs) or abs
    return vim.fs.normalize(real)
end

local SEVERITY_LABEL = {
    [vim.diagnostic.severity.ERROR] = "ERROR",
    [vim.diagnostic.severity.WARN] = "WARN",
    [vim.diagnostic.severity.INFO] = "INFO",
    [vim.diagnostic.severity.HINT] = "HINT",
}

local LSP_METHOD_BY_ACTION = {
    definition = "textDocument/definition",
    references = "textDocument/references",
    type_definition = "textDocument/typeDefinition",
    implementation = "textDocument/implementation",
    hover = "textDocument/hover",
    document_symbols = "textDocument/documentSymbol",
    workspace_symbols = "workspace/symbol",
}

local function format_diagnostic_line(bufnr, lnum)
    if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) or not vim.api.nvim_buf_is_loaded(bufnr) then
        return nil
    end
    local ok, lines = pcall(vim.api.nvim_buf_get_lines, bufnr, lnum, lnum + 1, false)
    if ok and type(lines) == "table" and type(lines[1]) == "string" then
        return vim.trim(lines[1])
    end
    return nil
end

local function read_line_preview(filepath, lnum1)
    if not filepath or filepath == "" or not lnum1 or lnum1 < 1 then
        return nil
    end
    local existing = vim.fn.bufnr(filepath)
    if existing ~= -1 and vim.api.nvim_buf_is_loaded(existing) then
        local ok, lines = pcall(vim.api.nvim_buf_get_lines, existing, lnum1 - 1, lnum1, false)
        if ok and lines and lines[1] then
            return vim.trim(lines[1])
        end
    end
    if vim.fn.filereadable(filepath) == 1 then
        local ok, lines = pcall(vim.fn.readfile, filepath, "", lnum1)
        if ok and type(lines) == "table" and lines[lnum1] then
            return vim.trim(lines[lnum1])
        end
    end
    return nil
end

local function byte_to_lsp_col(line_str, byte_col, offset_encoding)
    line_str = line_str or ""
    byte_col = math.max(0, math.min(byte_col or 0, #line_str))
    local encoding = offset_encoding or "utf-16"
    if encoding == "utf-8" then
        return byte_col
    end
    if vim.fn.has("nvim-0.11") == 1 then
        local ok, idx = pcall(vim.str_utfindex, line_str, encoding, byte_col)
        if ok and type(idx) == "number" then
            return idx
        end
    else
        local ok, utf32, utf16 = pcall(vim.str_utfindex, line_str, byte_col)
        if ok then
            return encoding == "utf-32" and utf32 or utf16
        end
    end
    return byte_col
end

local function client_supports_method(client, method, bufnr)
    if not client then
        return false
    end
    if vim.fn.has("nvim-0.11") == 1 then
        local ok, supported = pcall(client.supports_method, client, method, bufnr)
        return ok and supported == true
    end
    local ok, supported = pcall(client.supports_method, method)
    return ok and supported == true
end

local function send_lsp_request(client, method, params, bufnr, callback)
    if vim.fn.has("nvim-0.11") == 1 then
        return pcall(client.request, client, method, params, callback, bufnr)
    end
    return pcall(client.request, method, params, callback, bufnr)
end

local function request_all_clients(clients, method, make_params, bufnr, callback)
    if #clients == 0 then
        return callback({})
    end

    local results = {}
    local pending = #clients
    local settled = false

    local function finish()
        if settled then
            return
        end
        settled = true
        callback(results)
    end

    vim.defer_fn(finish, LSP_REQUEST_TIMEOUT_MS)

    for _, client in ipairs(clients) do
        local params = make_params(client)
        local ok = send_lsp_request(client, method, params, bufnr, function(err, result)
            if not settled then
                table.insert(results, { client = client, err = err, result = result })
                pending = pending - 1
                if pending <= 0 then
                    vim.schedule(finish)
                end
            end
        end)
        if not ok then
            pending = pending - 1
            if pending <= 0 then
                vim.schedule(finish)
            end
        end
    end
end

local function resolve_lsp_buffer(req, path)
    if type(path) == "string" and path ~= "" then
        local found = buf_utils.find_buffer(path)
        if found and found.bufnr and vim.api.nvim_buf_is_valid(found.bufnr) then
            return found.bufnr, found.filename, found.cursor_pos
        end
        local target_real = canonical_path(path)
        for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
            if vim.api.nvim_buf_is_valid(bufnr) then
                local name = vim.api.nvim_buf_get_name(bufnr)
                if name ~= "" and canonical_path(name) == target_real then
                    if not vim.api.nvim_buf_is_loaded(bufnr) then
                        pcall(vim.fn.bufload, bufnr)
                    end
                    return bufnr, name, nil
                end
            end
        end
        return nil, target_real, nil
    end

    local editor_info = req.editor_info or buf_utils.get_editor_info()
    local active = editor_info and editor_info.last_active
    if active and active.bufnr and vim.api.nvim_buf_is_valid(active.bufnr) then
        return active.bufnr, active.filename, active.cursor_pos
    end
    return nil, nil, nil
end

--- Resolve 0-based (line, byte_col) from optional 1-based line/column and optional symbol hint.
local function resolve_position(bufnr, params, cursor_pos)
    local total = vim.api.nvim_buf_line_count(bufnr)
    if total == 0 then
        return nil, nil, "Target buffer is empty."
    end

    local symbol = type(params.symbol) == "string" and params.symbol ~= "" and params.symbol or nil
    local line1 = tonumber(params.line)

    -- If symbol is given without a line, scan the buffer for its first occurrence
    if not line1 and symbol then
        local all_lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
        for idx, text in ipairs(all_lines) do
            local pos = text:find(symbol, 1, true)
            if pos then
                return idx - 1, pos - 1, nil
            end
        end
        return nil, nil, string.format("Symbol '%s' not found in buffer.", symbol)
    end

    line1 = line1 or (cursor_pos and cursor_pos[1]) or 1
    if line1 < 1 or line1 > total then
        return nil, nil, string.format("Line %d is out of range (1-%d).", line1, total)
    end

    local line_text = (vim.api.nvim_buf_get_lines(bufnr, line1 - 1, line1, false))[1] or ""
    local col0
    if symbol then
        local pos = line_text:find(symbol, 1, true)
        if pos then
            col0 = pos - 1
        end
    end
    if col0 == nil then
        if params.column ~= nil then
            col0 = math.max(0, (tonumber(params.column) or 1) - 1)
        elseif cursor_pos and cursor_pos[1] == line1 then
            col0 = cursor_pos[2] or 0
        else
            local first_non_ws = line_text:find("%S")
            col0 = first_non_ws and (first_non_ws - 1) or 0
        end
    end

    return line1 - 1, math.min(col0, #line_text), nil
end

local function normalize_locations(raw)
    if type(raw) ~= "table" then
        return {}
    end
    local items = (vim.islist(raw) or (vim.isarray and vim.isarray(raw))) and raw or { raw }
    local out = {}
    for _, item in ipairs(items) do
        if type(item) == "table" then
            local uri = item.uri or item.targetUri
            local range = item.range or item.targetSelectionRange or item.targetRange
            if type(uri) == "string" and type(range) == "table" and type(range.start) == "table" then
                table.insert(out, {
                    filepath = vim.uri_to_fname(uri),
                    line = (range.start.line or 0) + 1,
                    col = (range.start.character or 0) + 1,
                })
            end
        end
    end
    return out
end

local function format_locations(title, responses, limit)
    local seen = {}
    local unique = {}
    for _, entry in ipairs(responses) do
        if entry.result then
            for _, loc in ipairs(normalize_locations(entry.result)) do
                local key = string.format("%s:%d:%d", loc.filepath, loc.line, loc.col)
                if not seen[key] then
                    seen[key] = true
                    table.insert(unique, loc)
                end
            end
        end
    end

    if #unique == 0 then
        return title .. ": no results found."
    end

    local shown = math.min(#unique, limit)
    local lines = { string.format("%s (%d result%s):", title, #unique, #unique == 1 and "" or "s") }
    for i = 1, shown do
        local loc = unique[i]
        local snippet = read_line_preview(loc.filepath, loc.line)
        local suffix = snippet and snippet ~= "" and ("  | " .. snippet) or ""
        table.insert(lines, string.format("- %s:%d:%d%s", loc.filepath, loc.line, loc.col, suffix))
    end
    if #unique > shown then
        table.insert(lines, string.format("... (%d more results; pass limit to expand)", #unique - shown))
    end
    return table.concat(lines, "\n")
end

local function format_hover(responses)
    local chunks = {}
    for _, entry in ipairs(responses) do
        if type(entry.result) == "table" and entry.result.contents ~= nil then
            local md = vim.lsp.util.convert_input_to_markdown_lines(entry.result.contents)
            local text = vim.trim(table.concat(md or {}, "\n"))
            if text ~= "" then
                table.insert(chunks, string.format("### %s\n%s", entry.client.name or "LSP", text))
            end
        end
    end
    if #chunks == 0 then
        return "Hover: no documentation available at this position."
    end
    return table.concat(chunks, "\n\n")
end

local function symbol_kind_name(kind)
    return (vim.lsp.protocol.SymbolKind and vim.lsp.protocol.SymbolKind[kind]) or "Symbol"
end

local function append_doc_symbols(out, symbols, depth, limit)
    for _, sym in ipairs(symbols) do
        if #out >= limit then
            return
        end
        if type(sym) == "table" and type(sym.name) == "string" then
            local indent = string.rep("  ", depth)
            local kind = symbol_kind_name(sym.kind)
            local range = sym.selectionRange or sym.range or (sym.location and sym.location.range)
            local loc_str = ""
            if type(range) == "table" and type(range.start) == "table" then
                local s_line = (range.start.line or 0) + 1
                local e_line = (range["end"] and range["end"].line or range.start.line or 0) + 1
                loc_str = e_line > s_line and string.format(" (lines %d-%d)", s_line, e_line)
                    or string.format(" (line %d)", s_line)
            end
            local detail = type(sym.detail) == "string" and sym.detail ~= "" and (" — " .. sym.detail) or ""
            table.insert(out, string.format("%s- [%s] %s%s%s", indent, kind, sym.name, detail, loc_str))
            if type(sym.children) == "table" and #sym.children > 0 then
                append_doc_symbols(out, sym.children, depth + 1, limit)
            end
        end
    end
end

local function format_document_symbols(filepath, responses, limit)
    local out = {}
    for _, entry in ipairs(responses) do
        if type(entry.result) == "table" and #entry.result > 0 then
            append_doc_symbols(out, entry.result, 0, limit)
            if #out > 0 then
                break
            end
        end
    end
    if #out == 0 then
        return string.format("Document symbols for %s: none found.", filepath)
    end
    return string.format("Document symbols for %s (%d shown):\n%s", filepath, #out, table.concat(out, "\n"))
end

local function format_workspace_symbols(query, responses, limit)
    local seen = {}
    local out = {}
    for _, entry in ipairs(responses) do
        if type(entry.result) == "table" then
            for _, sym in ipairs(entry.result) do
                if type(sym) == "table" and type(sym.name) == "string" and type(sym.location) == "table" then
                    local uri = sym.location.uri
                    local range = sym.location.range
                    if type(uri) == "string" and type(range) == "table" and type(range.start) == "table" then
                        local fp = vim.uri_to_fname(uri)
                        local line = (range.start.line or 0) + 1
                        local key = string.format("%s:%s:%d", sym.name, fp, line)
                        if not seen[key] then
                            seen[key] = true
                            local container = type(sym.containerName) == "string"
                                    and sym.containerName ~= ""
                                    and (" in " .. sym.containerName)
                                or ""
                            table.insert(
                                out,
                                string.format(
                                    "- [%s] %s%s — %s:%d",
                                    symbol_kind_name(sym.kind),
                                    sym.name,
                                    container,
                                    fp,
                                    line
                                )
                            )
                        end
                    end
                end
            end
        end
    end

    if #out == 0 then
        return string.format("Workspace symbols for '%s': no matches found.", query)
    end
    local shown = math.min(#out, limit)
    local header = string.format("Workspace symbols for '%s' (%d match%s):", query, #out, #out == 1 and "" or "es")
    local lines = { header }
    for i = 1, shown do
        table.insert(lines, out[i])
    end
    if #out > shown then
        table.insert(lines, string.format("... (%d more matches; narrow query or raise limit)", #out - shown))
    end
    return table.concat(lines, "\n")
end

-- ============================================================================
-- Live Neovim LSP & Diagnostics Tools
-- ============================================================================

mcphub.add_tool("neovim", {
    name = "get_diagnostics",
    title = "Get Live Neovim Diagnostics",
    description = "Get live LSP, compiler, typechecker, and linter diagnostics directly from Neovim (including unsaved buffers). Much faster and more accurate than shelling out to linters or build tools.",
    annotations = {
        readOnlyHint = true,
        destructiveHint = false,
        idempotentHint = true,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            scope = {
                type = "string",
                enum = { "buffer", "workspace" },
                description = "Query diagnostics for the active buffer ('buffer', default) or all open buffers ('workspace'). Ignored when path is provided.",
            },
            path = {
                type = "string",
                description = "Optional specific file path to filter diagnostics for",
            },
            min_severity = {
                type = "string",
                enum = { "ERROR", "WARN", "INFO", "HINT" },
                description = "Minimum severity to include (e.g. 'WARN' includes ERROR and WARN; default: all severities)",
            },
            limit = {
                type = "integer",
                description = "Maximum number of diagnostic entries to return (default: 100)",
            },
        },
    },
    handler = function(req, res)
        local params = req.params or {}
        local limit = math.max(1, tonumber(params.limit) or DEFAULT_DIAGNOSTICS_LIMIT)
        local max_sev = nil
        if type(params.min_severity) == "string" and params.min_severity ~= "" then
            max_sev = vim.diagnostic.severity[params.min_severity:upper()]
            if not max_sev then
                return res:error("Invalid min_severity: " .. params.min_severity)
            end
        end

        local raw_diags = {}
        local scope_label

        if type(params.path) == "string" and params.path ~= "" then
            local target_real = canonical_path(params.path)
            scope_label = target_real
            for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
                if vim.api.nvim_buf_is_valid(bufnr) then
                    local name = vim.api.nvim_buf_get_name(bufnr)
                    if name ~= "" and canonical_path(name) == target_real then
                        for _, d in ipairs(vim.diagnostic.get(bufnr)) do
                            table.insert(raw_diags, vim.tbl_extend("force", d, { bufnr = bufnr, filename = name }))
                        end
                    end
                end
            end
        elseif params.scope == "workspace" then
            scope_label = "workspace"
            for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
                if vim.api.nvim_buf_is_valid(bufnr) then
                    local name = vim.api.nvim_buf_get_name(bufnr)
                    for _, d in ipairs(vim.diagnostic.get(bufnr)) do
                        table.insert(raw_diags, vim.tbl_extend("force", d, { bufnr = bufnr, filename = name }))
                    end
                end
            end
        else
            local editor_info = req.editor_info or buf_utils.get_editor_info()
            local active = editor_info and editor_info.last_active
            if not active or not active.bufnr or not vim.api.nvim_buf_is_valid(active.bufnr) then
                return res:error("No active buffer found. Pass scope='workspace' or a specific path.")
            end
            scope_label = active.filename
            for _, d in ipairs(vim.diagnostic.get(active.bufnr)) do
                table.insert(
                    raw_diags,
                    vim.tbl_extend("force", d, { bufnr = active.bufnr, filename = active.filename })
                )
            end
        end

        local filtered = {}
        for _, d in ipairs(raw_diags) do
            if not max_sev or (d.severity and d.severity <= max_sev) then
                table.insert(filtered, d)
            end
        end

        if #filtered == 0 then
            return res:text("No diagnostics found for " .. scope_label .. "."):send()
        end

        table.sort(filtered, function(a, b)
            local sa, sb = a.severity or 9, b.severity or 9
            if sa ~= sb then
                return sa < sb
            end
            if (a.filename or "") ~= (b.filename or "") then
                return (a.filename or "") < (b.filename or "")
            end
            if (a.lnum or 0) ~= (b.lnum or 0) then
                return (a.lnum or 0) < (b.lnum or 0)
            end
            return (a.col or 0) < (b.col or 0)
        end)

        local shown = math.min(#filtered, limit)
        local out = {
            string.format(
                "Diagnostics for %s (%d total%s):",
                scope_label,
                #filtered,
                #filtered > shown and string.format(", showing %d", shown) or ""
            ),
        }

        for i = 1, shown do
            local d = filtered[i]
            local sev = SEVERITY_LABEL[d.severity] or "UNKNOWN"
            local src = d.source and (" [" .. d.source .. "]") or ""
            local code = d.code and (" (" .. tostring(d.code) .. ")") or ""
            local loc = string.format("%s:%d:%d", d.filename or "<buffer>", (d.lnum or 0) + 1, (d.col or 0) + 1)
            table.insert(out, string.format("- %s %s%s%s: %s", sev, loc, src, code, d.message or ""))
            local snippet = format_diagnostic_line(d.bufnr, d.lnum or 0)
            if snippet and snippet ~= "" then
                table.insert(out, "    > " .. snippet)
            end
        end

        return res:text(table.concat(out, "\n")):send()
    end,
})

mcphub.add_tool("neovim", {
    name = "lsp_query",
    title = "Query Live Neovim LSP",
    description = "Run live Language Server Protocol (LSP) queries inside Neovim: definition, references, type_definition, implementation, hover documentation, document_symbols, or workspace_symbols. For positional actions, pass 'symbol' alongside 'path' and 'line' (or omit 'line' to find the symbol in the file) so exact character columns are resolved automatically.",
    annotations = {
        readOnlyHint = true,
        destructiveHint = false,
        idempotentHint = true,
        openWorldHint = false,
    },
    inputSchema = {
        type = "object",
        properties = {
            action = {
                type = "string",
                enum = {
                    "definition",
                    "references",
                    "type_definition",
                    "implementation",
                    "hover",
                    "document_symbols",
                    "workspace_symbols",
                },
                description = "The LSP operation to execute",
            },
            path = {
                type = "string",
                description = "Optional file path (defaults to the active Neovim buffer; optional for workspace_symbols)",
            },
            line = {
                type = "integer",
                description = "Optional 1-based line number (defaults to cursor line or first match of 'symbol')",
            },
            column = {
                type = "integer",
                description = "Optional 1-based column number (automatically resolved when 'symbol' is provided)",
            },
            symbol = {
                type = "string",
                description = "Symbol name to locate on the line/buffer for positional actions, or search query for workspace_symbols",
            },
            include_declaration = {
                type = "boolean",
                description = "Include declaration when action='references' (default: true)",
            },
            limit = {
                type = "integer",
                description = "Maximum number of results to return (default: 50)",
            },
        },
        required = { "action" },
    },
    handler = function(req, res)
        local params = req.params or {}
        local action = params.action
        local method = LSP_METHOD_BY_ACTION[action]
        if not method then
            return res:error("Unsupported LSP action: " .. tostring(action))
        end
        local limit = math.max(1, tonumber(params.limit) or DEFAULT_LSP_LIMIT)

        -- Workspace-wide symbol search across all active LSP clients
        if action == "workspace_symbols" then
            local query = type(params.symbol) == "string" and params.symbol or ""
            local all_clients = vim.lsp.get_clients()
            local matching = {}
            for _, c in ipairs(all_clients) do
                if client_supports_method(c, method) then
                    table.insert(matching, c)
                end
            end
            if #matching == 0 then
                return res:text("No active Neovim LSP client supports workspace_symbols."):send()
            end
            request_all_clients(
                matching,
                method,
                function()
                    return { query = query }
                end,
                nil,
                function(responses)
                    res:text(format_workspace_symbols(query, responses, limit)):send()
                end
            )
            return
        end

        local bufnr, filepath, cursor_pos = resolve_lsp_buffer(req, params.path)
        if not bufnr then
            return res:error(
                filepath
                        and string.format(
                            "Buffer is not open in Neovim: %s. Open it in Neovim so LSP attaches.",
                            filepath
                        )
                    or "No active Neovim buffer found."
            )
        end

        local buf_clients = vim.lsp.get_clients({ bufnr = bufnr })
        local matching = {}
        for _, c in ipairs(buf_clients) do
            if client_supports_method(c, method, bufnr) then
                table.insert(matching, c)
            end
        end
        if #matching == 0 then
            return res:text(
                string.format(
                    "No LSP client attached to %s supports '%s' (%s).",
                    filepath or ("#" .. tostring(bufnr)),
                    action,
                    method
                )
            ):send()
        end

        if action == "document_symbols" then
            request_all_clients(
                matching,
                method,
                function()
                    return { textDocument = vim.lsp.util.make_text_document_params(bufnr) }
                end,
                bufnr,
                function(responses)
                    res:text(format_document_symbols(filepath or ("#" .. tostring(bufnr)), responses, limit)):send()
                end
            )
            return
        end

        -- Positional LSP actions: definition, references, type_definition, implementation, hover
        local line0, byte_col0, pos_err = resolve_position(bufnr, params, cursor_pos)
        if pos_err then
            return res:error(pos_err)
        end
        local line_text = (vim.api.nvim_buf_get_lines(bufnr, line0, line0 + 1, false))[1] or ""

        request_all_clients(
            matching,
            method,
            function(client)
                local utf_col = byte_to_lsp_col(line_text, byte_col0, client.offset_encoding)
                local req_params = {
                    textDocument = vim.lsp.util.make_text_document_params(bufnr),
                    position = { line = line0, character = utf_col },
                }
                if action == "references" then
                    req_params.context = {
                        includeDeclaration = params.include_declaration ~= false,
                    }
                end
                return req_params
            end,
            bufnr,
            function(responses)
                if action == "hover" then
                    res:text(format_hover(responses)):send()
                else
                    local label = string.format(
                        "LSP %s for %s:%d:%d",
                        action,
                        filepath or ("#" .. tostring(bufnr)),
                        line0 + 1,
                        byte_col0 + 1
                    )
                    res:text(format_locations(label, responses, limit)):send()
                end
            end
        )
    end,
})

-- ============================================================================
-- Existing Neovim Diagnostic Resources (Preserved for Backwards Compatibility)
-- ============================================================================

mcphub.add_resource("neovim", {
    name = "Diagnostics: Buffer",
    description = "Get diagnostics for the current file",
    uri = "neovim://diagnostics/buffer",
    mimeType = "text/plain",
    handler = function(req, res)
        local buf_info = req.editor_info.last_active
        if not buf_info then
            return res:error("No active buffer found")
        end
        local bufnr = buf_info.bufnr
        local filepath = buf_info.filename
        local diagnostics = vim.diagnostic.get(bufnr)
        if #diagnostics == 0 then
            return res:text(string.format("No diagnostics found for: %s", filepath)):send()
        end
        local text = string.format("Diagnostics for: %s\n%s\n", filepath, string.rep("-", 40))
        for _, diag in ipairs(diagnostics) do
            local severity = SEVERITY_LABEL[diag.severity] or "UNKNOWN"
            local line_str = string.format("Line %d, Col %d", diag.lnum + 1, diag.col + 1)
            local source = diag.source and string.format("[%s]", diag.source) or ""
            local code = diag.code and string.format(" (%s)", diag.code) or ""

            local range_info = ""
            if diag.end_lnum and diag.end_col then
                range_info = string.format(" to Line %d, Col %d", diag.end_lnum + 1, diag.end_col + 1)
            end

            text = text
                .. string.format(
                    "\n%s: %s\n  Location: %s%s\n  Message: %s%s\n",
                    severity,
                    source,
                    line_str,
                    range_info,
                    diag.message,
                    code
                )

            text = text .. string.rep("-", 40) .. "\n"
        end
        return res:text(text ~= "" and text or "No diagnostics found"):send()
    end,
})

mcphub.add_resource("neovim", {
    name = "Diagnostics: Workspace",
    description = "Get diagnostics for all open buffers",
    uri = "neovim://diagnostics/workspace",
    mimeType = "text/plain",
    handler = function(_, res)
        local diagnostics = lsp_utils.get_all_diagnostics()
        if #diagnostics == 0 then
            return res:text("No diagnostics found in workspace"):send()
        end
        local text = "Workspace Diagnostics\n" .. string.rep("=", 40) .. "\n\n"

        local by_buffer = {}
        for _, diag in ipairs(diagnostics) do
            by_buffer[diag.bufnr] = by_buffer[diag.bufnr] or {}
            table.insert(by_buffer[diag.bufnr], diag)
        end

        for bufnr, diags in pairs(by_buffer) do
            local filename = vim.api.nvim_buf_get_name(bufnr)
            text = text .. string.format("File: %s\n%s\n", filename, string.rep("-", 40))

            for _, diag in ipairs(diags) do
                local severity = SEVERITY_LABEL[diag.severity] or "UNKNOWN"
                local line_str = string.format("Line %d, Col %d", diag.lnum + 1, diag.col + 1)
                local source = diag.source and string.format("[%s]", diag.source) or ""
                local code = diag.code and string.format(" (%s)", diag.code) or ""

                local range_info = ""
                if diag.end_lnum and diag.end_col then
                    range_info = string.format(" to Line %d, Col %d", diag.end_lnum + 1, diag.end_col + 1)
                end

                text = text
                    .. string.format(
                        "\n%s: %s\n  Location: %s%s\n  Message: %s%s\n",
                        severity,
                        source,
                        line_str,
                        range_info,
                        diag.message,
                        code
                    )
            end
            text = text .. string.rep("-", 40) .. "\n\n"
        end

        return res:text(text ~= "" and text or "No diagnostics found"):send()
    end,
})
