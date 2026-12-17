local Text = require("mcphub.utils.text")
local uv = vim.uv or vim.loop

local function resolve_dir(p)
    local abs = vim.fs.normalize(vim.fn.fnamemodify(vim.fn.expand(p or "."), ":p"))
    if #abs > 1 then
        abs = abs:gsub("/+$", "")
    end
    return abs
end

local function list_dir_entries(root)
    local handle = uv.fs_scandir(root)
    if not handle then
        return {}
    end
    local entries = {}
    while true do
        local name = uv.fs_scandir_next(handle)
        if not name then
            break
        end
        if name:sub(1, 1) ~= "." then
            table.insert(entries, vim.fs.joinpath(root, name))
        end
    end
    table.sort(entries)
    -- Respect .gitignore when inside a git repository
    if #entries > 0 and vim.fn.executable("git") == 1 then
        local check = vim.system(
            { "git", "-C", root, "check-ignore", "--stdin" },
            { text = true, stdin = table.concat(entries, "\n") .. "\n" }
        ):wait()
        if check.code == 0 and check.stdout and check.stdout ~= "" then
            local ignored = {}
            for _, line in ipairs(vim.split(check.stdout, "\n", { plain = true, trimempty = true })) do
                ignored[vim.fs.normalize(line)] = true
            end
            entries = vim.tbl_filter(function(entry)
                return not ignored[vim.fs.normalize(entry)]
            end, entries)
        end
    end
    return entries
end

-- Get file info utility
local function get_file_info(path)
    local fullpath = vim.fn.fnamemodify(path, ":p")
    local stat = vim.loop.fs_stat(fullpath)
    if not stat then
        return nil, "File not found: " .. path
    end

    return {
        name = vim.fn.fnamemodify(fullpath, ":t"),
        path = fullpath,
        size = stat.size,
        type = stat.type,
        modified = stat.mtime.sec,
        permissions = stat.mode,
        is_readonly = not vim.loop.fs_access(fullpath, "W"),
    }
end

---@type MCPTool[]
local search_tools = {
    {
        name = "find_files",
        title = "Find Files",
        description = "Search for files by pattern",
        annotations = {
            readOnlyHint = true,
            destructiveHint = false,
            idempotentHint = true,
            openWorldHint = false,
        },
        inputSchema = {
            type = "object",
            properties = {
                pattern = {
                    type = "string",
                    description = "Search pattern (e.g. *.lua)",
                },
                path = {
                    type = "string",
                    description = "Directory to search in",
                    default = ".",
                },
                recursive = {
                    type = "boolean",
                    description = "Search recursively",
                    default = true,
                },
            },
            required = { "pattern" },
        },
        handler = function(req, res)
            local params = req.params
            if not params.pattern or params.pattern == "" then
                return res:error("Pattern is required for file search")
            end
            local path = resolve_dir(params.path or ".")
            local pattern = params.pattern

            -- Build glob pattern (recursive defaults to true per inputSchema)
            local glob = vim.fn.fnamemodify(path, ":p")
            if params.recursive ~= false then
                glob = glob .. "**/"
            end
            glob = glob .. pattern

            -- Find files
            local files = vim.fn.glob(glob, true, true)
            if #files == 0 then
                return res:text("No files found matching: " .. pattern):send()
            end

            -- Get file info
            local results = {}
            for _, file in ipairs(files) do
                local ok, info = pcall(get_file_info, file)
                if ok and info then
                    table.insert(results, info)
                end
            end

            -- Format results
            local text = string.format("%s Search Results: %s\n%s\n", Text.icons.search, pattern, string.rep("-", 40))

            for _, info in ipairs(results) do
                local icon = info.type == "directory" and Text.icons.folder or Text.icons.file
                text = text .. string.format("%s %s\n", icon, info.path)
            end

            text = text .. string.format("\nFound %d matches", #results)
            return res:text(text):send()
        end,
    },
    {
        name = "list_directory",
        title = "List Directory",
        description = "List files and directories in a path",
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
                    description = "Directory path to list",
                    default = ".",
                },
            },
        },
        handler = function(req, res)
            local params = req.params
            local path = resolve_dir(params.path or ".")
            local results = list_dir_entries(path)

            if #results == 0 then
                return res:text("No files found in: " .. path):send()
            end

            -- Get file info for each result
            local file_results = {}
            for _, file in ipairs(results) do
                local ok, info = pcall(get_file_info, file)
                if ok and info then
                    table.insert(file_results, info)
                end
            end

            -- Format results
            local text = string.format("%s Directory Listing: %s\n%s\n", Text.icons.folder, path, string.rep("-", 40))

            for _, info in ipairs(file_results) do
                local icon = info.type == "directory" and Text.icons.folder or Text.icons.file
                local relative_path = info.path:sub(#path + 2)
                text = text .. string.format("%s %s\n", icon, relative_path)
            end

            text = text .. string.format("\nFound %d items", #file_results)
            return res:text(text):send()
        end,
    },
}

return search_tools
