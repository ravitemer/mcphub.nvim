---@brief [[
--- Logs view for MCPHub UI
--- Shows Hub logs, Plugin logs, and structured Issues with level filtering,
--- live search, expandable metadata, and debounced redraws.
---@brief ]]
local NuiLine = require("mcphub.utils.nuiline")
local State = require("mcphub.state")
local Text = require("mcphub.utils.text")
local View = require("mcphub.ui.views.base")
local log = require("mcphub.utils.log")
local renderer = require("mcphub.utils.renderer")
local uv = vim.uv or vim.loop

local LEVEL_RANK = {
    error = 1,
    warn = 2,
    info = 3,
    debug = 4,
    trace = 5,
}

local LEVEL_FILTERS = {
    { id = "info", label = "Info+", max_rank = 3 },
    { id = "all", label = "All (Debug)", max_rank = 5 },
    { id = "warn", label = "Warn+", max_rank = 2 },
    { id = "error", label = "Errors", max_rank = 1 },
}

local REDRAW_DEBOUNCE_MS = 80

local function resolve_hub_log_path()
    local home = uv.os_homedir() or vim.fn.expand("~")
    local state_home = os.getenv("XDG_STATE_HOME")
    if not state_home or state_home == "" then
        state_home = vim.fs.joinpath(home, ".local", "state")
    end
    local xdg_log = vim.fs.joinpath(state_home, "mcp-hub", "logs", "mcp-hub.log")
    if vim.fn.filereadable(xdg_log) == 1 then
        return xdg_log
    end
    local legacy_log = vim.fs.joinpath(home, ".mcp-hub", "logs", "mcp-hub.log")
    if vim.fn.filereadable(legacy_log) == 1 then
        return legacy_log
    end
    return xdg_log
end

---@class LogsView:View
---@field active_tab "hub"|"plugin"|"issues" Currently active tab
---@field level_index number Index into LEVEL_FILTERS
---@field order "newest"|"oldest" Display order
---@field search string Active search filter
---@field expanded_ids table<string, boolean> Expanded log entry IDs
local LogsView = setmetatable({}, {
    __index = View,
})
LogsView.__index = LogsView

function LogsView:new(ui)
    ---@class View
    local instance = View:new(ui, "logs")
    instance.active_tab = "hub"
    instance.level_index = 1 -- Default: Info+
    instance.order = "newest"
    instance.search = ""
    instance.expanded_ids = {}
    instance._redraw_timer = nil
    instance._search_win = nil
    instance._search_buf = nil
    instance._search_group = nil
    return setmetatable(instance, LogsView)
end

function LogsView:is_searching()
    return self._search_win ~= nil and vim.api.nvim_win_is_valid(self._search_win)
end

function LogsView:stop_redraw_timer()
    if self._redraw_timer then
        pcall(self._redraw_timer.stop, self._redraw_timer)
        pcall(self._redraw_timer.close, self._redraw_timer)
        self._redraw_timer = nil
    end
end

--- Debounced in-place redraw for live log updates (zero work for inactive subtabs)
---@param changes? table<string, boolean>
function LogsView:schedule_redraw(changes)
    if changes then
        local relevant = (changes.logs and self.active_tab == "hub")
            or (changes.plugin_logs and self.active_tab == "plugin")
            or (changes.errors and self.active_tab == "issues")
        if not relevant then
            return
        end
    end

    if self._redraw_timer then
        return
    end

    local timer = uv.new_timer()
    if not timer then
        vim.schedule(function()
            if self:open() and self.ui.current_view == "logs" then
                self:draw()
            end
        end)
        return
    end

    self._redraw_timer = timer
    timer:start(
        REDRAW_DEBOUNCE_MS,
        0,
        vim.schedule_wrap(function()
            self:stop_redraw_timer()
            if self:open() and self.ui.current_view == "logs" then
                self:draw()
            end
        end)
    )
end

function LogsView:close_search_bar()
    if self._search_group then
        pcall(vim.api.nvim_del_augroup_by_id, self._search_group)
        self._search_group = nil
    end
    if self._search_win and vim.api.nvim_win_is_valid(self._search_win) then
        pcall(vim.api.nvim_win_close, self._search_win, true)
    end
    if self._search_buf and vim.api.nvim_buf_is_valid(self._search_buf) then
        pcall(vim.api.nvim_buf_delete, self._search_buf, { force = true })
    end
    self._search_win = nil
    self._search_buf = nil
end

function LogsView:open_search_bar()
    if self.active_tab == "issues" then
        return
    end
    self:close_search_bar()

    local parent_win = self.ui and self.ui.window
    if not parent_win or not vim.api.nvim_win_is_valid(parent_win) then
        return
    end

    local prev_search = self.search or ""
    local bufnr = vim.api.nvim_create_buf(false, true)
    vim.bo[bufnr].buftype = "nofile"
    vim.bo[bufnr].bufhidden = "wipe"
    vim.bo[bufnr].swapfile = false
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { prev_search })

    local win_width = vim.api.nvim_win_get_width(parent_win)
    local width = math.min(60, math.max(24, win_width - 6))
    local col = math.max(0, math.floor((win_width - width) / 2))
    local parent_cfg = vim.api.nvim_win_get_config(parent_win)

    local win_opts = {
        relative = "win",
        win = parent_win,
        row = 1,
        col = col,
        width = width,
        height = 1,
        style = "minimal",
        focusable = true,
        zindex = (parent_cfg.zindex or 50) + 5,
        title = { { " " .. Text.icons.search .. " Filter Logs ", Text.highlights.title } },
        title_pos = "center",
        footer = {
            { " <Cr> ", Text.highlights.title },
            { ": Apply | ", Text.highlights.muted },
            { " <Esc> ", Text.highlights.title },
            { ": Cancel ", Text.highlights.muted },
        },
        footer_pos = "center",
    }
    if vim.fn.exists("+winborder") == 0 or vim.o.winborder == "" or vim.o.winborder == "none" then
        win_opts.border = "rounded"
    end

    local win = vim.api.nvim_open_win(bufnr, true, win_opts)
    vim.wo[win].wrap = false
    vim.wo[win].cursorline = false

    self._search_buf = bufnr
    self._search_win = win

    local closed = false
    local function apply_live_query()
        if closed or not vim.api.nvim_buf_is_valid(bufnr) then
            return
        end
        local line = vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] or ""
        local trimmed = vim.trim(line)
        if self.search == trimmed then
            return
        end
        self.search = trimmed
        self:draw()
        if
            parent_win
            and vim.api.nvim_win_is_valid(parent_win)
            and self.ui.buffer
            and vim.api.nvim_buf_is_valid(self.ui.buffer)
        then
            local first = self.interactive_lines and self.interactive_lines[1]
            local line_count = vim.api.nvim_buf_line_count(self.ui.buffer)
            local target_line = math.min(first and first.line or 1, math.max(1, line_count))
            pcall(vim.api.nvim_win_call, parent_win, function()
                vim.fn.winrestview({ topline = 1, lnum = target_line, col = 0 })
            end)
        end
    end

    local function finish(commit)
        if closed then
            return
        end
        closed = true
        vim.cmd("stopinsert")
        self:close_search_bar()
        if not commit then
            self.search = prev_search
            self:draw()
        end
        if parent_win and vim.api.nvim_win_is_valid(parent_win) then
            vim.api.nvim_set_current_win(parent_win)
        end
    end

    local group = vim.api.nvim_create_augroup("MCPHubLogsSearch" .. bufnr, { clear = true })
    self._search_group = group
    vim.api.nvim_create_autocmd({ "TextChangedI", "TextChanged" }, {
        buffer = bufnr,
        group = group,
        callback = apply_live_query,
    })
    vim.api.nvim_create_autocmd("WinClosed", {
        group = group,
        callback = function(args)
            local closed_win = tonumber(args.match)
            if closed_win == parent_win then
                closed = true
                self:close_search_bar()
            elseif closed_win == win and not closed then
                closed = true
                self._search_win = nil
                self._search_buf = nil
                if self._search_group then
                    pcall(vim.api.nvim_del_augroup_by_id, self._search_group)
                    self._search_group = nil
                end
            end
        end,
    })
    vim.api.nvim_create_autocmd("BufWipeout", {
        buffer = bufnr,
        group = group,
        once = true,
        callback = function()
            if not closed then
                closed = true
                self._search_win = nil
                self._search_buf = nil
            end
        end,
    })

    for _, mode in ipairs({ "i", "n" }) do
        vim.keymap.set(mode, "<CR>", function()
            apply_live_query()
            finish(true)
        end, { buffer = bufnr, nowait = true, silent = true })
        vim.keymap.set(mode, "<Esc>", function()
            finish(false)
        end, { buffer = bufnr, nowait = true, silent = true })
        vim.keymap.set(mode, "<C-c>", function()
            finish(false)
        end, { buffer = bufnr, nowait = true, silent = true })
    end
    vim.keymap.set("n", "q", function()
        finish(false)
    end, { buffer = bufnr, nowait = true, silent = true })

    vim.api.nvim_win_set_cursor(win, { 1, #prev_search })
    vim.cmd("startinsert!")
end

function LogsView:get_tab_defs()
    local issue_count = #(State.errors.items or {})
    local issues_label = issue_count > 0 and string.format("3 Issues (%d)", issue_count) or "3 Issues"
    return {
        { id = "hub", text = "1 Hub Logs" },
        { id = "plugin", text = "2 Plugin Logs" },
        { id = "issues", text = issues_label },
    }
end

function LogsView:render_tabs()
    local tabs = vim.tbl_map(function(tab)
        return {
            text = tab.text,
            selected = self.active_tab == tab.id,
        }
    end, self:get_tab_defs())
    return Text.create_tab_bar(tabs, self:get_width())
end

---@param tab_id "hub"|"plugin"|"issues"
function LogsView:select_tab(tab_id)
    if self.active_tab == tab_id then
        return
    end
    self:close_search_bar()
    self.active_tab = tab_id
    self:update_footer_visibility()
    self:draw()
    if self.ui.window and vim.api.nvim_win_is_valid(self.ui.window) then
        local line_count = vim.api.nvim_buf_line_count(self.ui.buffer)
        local target = math.min(self:get_initial_cursor_position(), math.max(1, line_count))
        pcall(vim.api.nvim_win_call, self.ui.window, function()
            vim.fn.winrestview({ topline = 1, lnum = target, col = 0 })
        end)
    end
end

function LogsView:cycle_tab(delta)
    local order = { "hub", "plugin", "issues" }
    for i, id in ipairs(order) do
        if id == self.active_tab then
            local next_idx = ((i - 1 + delta) % #order) + 1
            self:select_tab(order[next_idx])
            return
        end
    end
end

function LogsView:get_current_level_filter()
    return LEVEL_FILTERS[self.level_index] or LEVEL_FILTERS[1]
end

---@param entries table[]
---@return table[]
function LogsView:filter_entries(entries)
    local level_filter = self:get_current_level_filter()
    local needle = (self.search or ""):lower()
    local has_search = needle ~= ""
    local result = {}

    for _, entry in ipairs(entries or {}) do
        local rank = LEVEL_RANK[entry.type] or 3
        if rank <= level_filter.max_rank then
            local matched = not has_search
            if has_search then
                local msg = tostring(entry.message or ""):lower()
                local code = tostring(entry.code or ""):lower()
                local kind = tostring(entry.type or ""):lower()
                local server = (type(entry.data) == "table" and entry.data.server)
                        and tostring(entry.data.server):lower()
                    or ""
                matched = msg:find(needle, 1, true) ~= nil
                    or code:find(needle, 1, true) ~= nil
                    or kind:find(needle, 1, true) ~= nil
                    or server:find(needle, 1, true) ~= nil
            end
            if matched then
                table.insert(result, entry)
            end
        end
    end

    if self.order == "newest" and #result > 1 then
        local reversed = {}
        for i = #result, 1, -1 do
            table.insert(reversed, result[i])
        end
        return reversed
    end

    return result
end

function LogsView:toggle_entry_details(collapse_only)
    if not (self.ui.window and vim.api.nvim_win_is_valid(self.ui.window)) then
        return
    end
    local cursor = vim.api.nvim_win_get_cursor(self.ui.window)
    local line_type, context = self:get_line_info(cursor[1])
    if line_type ~= "log_entry" or not context or not context.entry or not context.has_data then
        return
    end
    local id = context.entry.id
    if not id then
        return
    end
    if collapse_only then
        if not self.expanded_ids[id] then
            return
        end
        self.expanded_ids[id] = nil
    else
        self.expanded_ids[id] = not self.expanded_ids[id] or nil
    end
    self:draw()
end

function LogsView:yank_current_entry()
    if not (self.ui.window and vim.api.nvim_win_is_valid(self.ui.window)) then
        return
    end
    local cursor = vim.api.nvim_win_get_cursor(self.ui.window)
    local line_type, context = self:get_line_info(cursor[1])
    local text
    if line_type == "log_entry" and context and context.entry then
        local entry = context.entry
        local ts = type(entry.timestamp) == "number" and os.date("%H:%M:%S", entry.timestamp) or "--:--:--"
        local code = entry.code and (" [" .. tostring(entry.code) .. "]") or ""
        text = string.format(
            "[%s] [%s]%s %s",
            ts,
            tostring(entry.type or "info"):upper(),
            code,
            tostring(entry.message or "")
        )
        if type(entry.data) == "table" and next(entry.data) ~= nil then
            local ok, encoded = pcall(vim.json.encode, entry.data)
            if ok and encoded then
                text = text .. "\n" .. encoded
            end
        end
    else
        text = vim.trim(vim.api.nvim_buf_get_lines(self.ui.buffer, cursor[1] - 1, cursor[1], false)[1] or "")
    end

    if text == "" then
        return
    end
    vim.fn.setreg('"', text)
    pcall(vim.fn.setreg, "+", text)
    vim.notify("Log entry copied", vim.log.levels.INFO)
end

function LogsView:open_log_file()
    local target
    if self.active_tab == "hub" then
        if State.hub_instance and State.hub_instance.server_url then
            vim.notify(
                "Hub log file is on the remote server (" .. tostring(State.hub_instance.server_url) .. ")",
                vim.log.levels.INFO
            )
            return
        end
        target = resolve_hub_log_path()
    elseif self.active_tab == "plugin" then
        target = log.get_file_path()
        if not target then
            vim.notify(
                "Plugin file logging is disabled. Set log = { to_file = true, file_path = ... } in setup().",
                vim.log.levels.INFO
            )
            return
        end
    else
        return
    end

    if vim.fn.filereadable(target) ~= 1 then
        vim.notify("Log file not found yet: " .. target, vim.log.levels.WARN)
        return
    end

    self.ui:cleanup()
    vim.cmd("tabedit " .. vim.fn.fnameescape(target))
end

function LogsView:get_initial_cursor_position()
    local lines = self:render_header()
    return #lines + 4
end

function LogsView:before_enter()
    View.before_enter(self)

    self.keymaps = {
        ["<Tab>"] = {
            action = function()
                self:cycle_tab(1)
            end,
            desc = "Next tab",
        },
        ["<S-Tab>"] = {
            action = function()
                self:cycle_tab(-1)
            end,
            desc = "Prev tab",
        },
        ["f"] = {
            action = function()
                if self.active_tab == "issues" then
                    return
                end
                self.level_index = (self.level_index % #LEVEL_FILTERS) + 1
                self:draw()
            end,
            desc = "Level",
        },
        ["/"] = {
            action = function()
                self:open_search_bar()
            end,
            desc = "Search",
        },
        ["o"] = {
            action = function()
                if self.active_tab == "issues" then
                    return
                end
                self.order = self.order == "newest" and "oldest" or "newest"
                self:draw()
            end,
            desc = "Order",
        },
        ["l"] = {
            action = function()
                self:toggle_entry_details(false)
            end,
            desc = "Details",
        },
        ["y"] = {
            action = function()
                self:yank_current_entry()
            end,
            desc = "Copy",
        },
        ["e"] = {
            action = function()
                self:open_log_file()
            end,
            desc = "Log file",
        },
        ["x"] = {
            action = function()
                if self.active_tab == "hub" then
                    State.server_output.entries = {}
                    self.expanded_ids = {}
                elseif self.active_tab == "plugin" then
                    log.clear_history()
                else
                    State:clear_errors()
                end
                self:draw()
            end,
            desc = "Clear",
        },
    }

    self:add_keymap_alias("<Cr>", "l")
    self:add_keymap("h", function()
        self:toggle_entry_details(true)
    end, "Collapse details", true)
    self:add_keymap("<Esc>", function()
        if (self.search or "") ~= "" or self.level_index ~= 1 then
            self.search = ""
            self.level_index = 1
            self:draw()
        end
    end, "Clear filters", true)
    self:add_keymap("1", function()
        self:select_tab("hub")
    end, "Hub Logs", true)
    self:add_keymap("2", function()
        self:select_tab("plugin")
    end, "Plugin Logs", true)
    self:add_keymap("3", function()
        self:select_tab("issues")
    end, "Issues", true)
    self:update_footer_visibility()
end

function LogsView:update_footer_visibility()
    local is_issues = self.active_tab == "issues"
    for _, key in ipairs({ "f", "/", "o", "l", "e" }) do
        if self.keymaps and self.keymaps[key] then
            self.keymaps[key].silent = is_issues
        end
    end
end

function LogsView:before_leave()
    self:close_search_bar()
    self:stop_redraw_timer()
    View.before_leave(self)
end

function LogsView:render_controls(shown_count, total_count)
    local width = self:get_width() - (Text.HORIZONTAL_PADDING * 2)
    local level = self:get_current_level_filter()
    local order_label = self.order == "newest" and "Newest" or "Oldest"

    local left = NuiLine()
        :append("(", Text.highlights.muted)
        :append("f", Text.highlights.keymap)
        :append(") Level: ", Text.highlights.muted)
        :append(level.label, Text.highlights.info)
        :append("  (", Text.highlights.muted)
        :append("o", Text.highlights.keymap)
        :append(") ", Text.highlights.muted)
        :append(order_label, Text.highlights.info)
        :append(string.format("  %d/%d", shown_count, total_count), Text.highlights.muted)

    if (self.search or "") ~= "" or self.level_index ~= 1 then
        left:append(" (", Text.highlights.muted)
            :append("<Esc>", Text.highlights.keymap)
            :append(" reset)", Text.highlights.muted)
    end

    local right = NuiLine():append("/", Text.highlights.keymap):append(" Search: ", Text.highlights.muted):append(
        self.search ~= "" and self.search or "",
        self.search ~= "" and Text.highlights.info or Text.highlights.muted
    )

    local padding = math.max(1, width - (left:width() + right:width()))
    return Text.pad_line(NuiLine():append(left):append(string.rep(" ", padding)):append(right))
end

function LogsView:render()
    local lines = self:render_header(false)
    table.insert(lines, self:render_tabs())

    if self.active_tab == "issues" then
        table.insert(lines, self:divider())
        if #(State.errors.items or {}) == 0 then
            table.insert(lines, Text.pad_line("No issues found - All systems running smoothly", Text.highlights.muted))
        else
            vim.list_extend(lines, renderer.render_hub_errors(nil, true))
        end
        return lines
    end

    local raw_entries = self.active_tab == "hub" and (State.server_output.entries or {}) or log.get_history()
    local visible = self:filter_entries(raw_entries)

    table.insert(lines, self:render_controls(#visible, #raw_entries))
    table.insert(lines, self:divider())

    if #raw_entries == 0 then
        local empty_msg = self.active_tab == "hub" and "No hub logs yet"
            or "No plugin logs yet (INFO/WARN/ERROR are captured automatically; set log.level = DEBUG for debug traces)"
        table.insert(lines, Text.pad_line(empty_msg, Text.highlights.muted))
        return lines
    end

    if #visible == 0 then
        local hint = string.format(
            "No matching entries (%d hidden by %s filter%s — press f to show All or <Esc> to reset)",
            #raw_entries,
            self:get_current_level_filter().label,
            self.search ~= "" and (" / '" .. self.search .. "'") or ""
        )
        table.insert(lines, Text.pad_line(hint, Text.highlights.muted))
        return lines
    end

    local rendered = renderer.render_server_entries(visible, {
        expanded_ids = self.expanded_ids,
        base_line = #lines,
        on_entry_line = function(line_nr, entry, has_data)
            self:track_line(line_nr, "log_entry", {
                entry = entry,
                has_data = has_data,
                hint = has_data and "[<l> Details, <y> Copy]" or "[<y> Copy]",
            })
        end,
    })
    vim.list_extend(lines, rendered)

    return lines
end

return LogsView
