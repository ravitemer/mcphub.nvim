local Job = {}
Job.__index = Job

---Line-buffered chunk splitter for `vim.system` stdout/stderr callbacks.
---Never buffers lines in memory unless `record` is explicitly enabled.
---@param job table
---@param handler fun(err: string|nil, line: string, job: table)|nil
---@param record boolean
---@param bucket string[]
---@return fun(err: string|nil, data: string|nil)
local function make_stream_reader(job, handler, record, bucket)
    local partial = ""
    return function(err, data)
        if err then
            if handler then
                handler(err, nil, job)
            end
            return
        end
        if data == nil then
            -- Flush trailing incomplete line at EOF
            if partial ~= "" then
                local line = partial:gsub("\r$", "")
                partial = ""
                if record then
                    table.insert(bucket, line)
                end
                if handler then
                    handler(nil, line, job)
                end
            end
            return
        end
        local chunk = partial .. data
        local start_idx = 1
        while true do
            local nl = chunk:find("\n", start_idx, true)
            if not nl then
                partial = chunk:sub(start_idx)
                break
            end
            local line = chunk:sub(start_idx, nl - 1):gsub("\r$", "")
            if record then
                table.insert(bucket, line)
            end
            if handler then
                handler(nil, line, job)
            end
            start_idx = nl + 1
        end
    end
end

---@class MCPHub.JobOpts
---@field command string
---@field args? string[]
---@field cwd? string
---@field env? table<string, string>
---@field detach? boolean
---@field enable_recording? boolean
---@field on_start? fun(job: table)
---@field on_stdout? fun(err: string|nil, line: string|nil, job: table)
---@field on_stderr? fun(err: string|nil, line: string|nil, job: table)
---@field on_exit? fun(job: table, code: integer, signal: integer)

---@param opts MCPHub.JobOpts
---@return table
function Job:new(opts)
    local instance = setmetatable({
        command = opts.command,
        args = opts.args or {},
        cwd = opts.cwd,
        env = opts.env,
        detach = opts.detach == true,
        enable_recording = opts.enable_recording ~= false,
        on_start = opts.on_start,
        on_stdout = opts.on_stdout,
        on_stderr = opts.on_stderr,
        on_exit = opts.on_exit,
        _stdout = {},
        _stderr = {},
        _proc = nil,
        pid = nil,
        code = nil,
        signal = nil,
    }, Job)
    return instance
end

function Job:start()
    local cmd = { self.command }
    vim.list_extend(cmd, self.args or {})

    local sys_opts = {
        cwd = self.cwd,
        env = self.env,
        detach = self.detach,
        stdout = make_stream_reader(self, self.on_stdout, self.enable_recording, self._stdout),
        stderr = make_stream_reader(self, self.on_stderr, self.enable_recording, self._stderr),
    }

    local ok, proc = pcall(vim.system, cmd, sys_opts, function(res)
        self.code = res.code
        self.signal = res.signal
        if self.on_exit then
            self.on_exit(self, res.code, res.signal)
        end
    end)
    if not ok then
        error(proc)
    end

    self._proc = proc
    self.pid = proc.pid
    if self.on_start then
        self.on_start(self)
    end
    return self
end

---@param code? integer
---@param signal? string|integer
function Job:shutdown(code, signal)
    if self._proc then
        pcall(self._proc.kill, self._proc, signal or "sigterm")
    end
    if code ~= nil and self.code == nil then
        self.code = code
    end
end

function Job:result()
    return self._stdout
end

function Job:stderr_result()
    return self._stderr
end

return Job
