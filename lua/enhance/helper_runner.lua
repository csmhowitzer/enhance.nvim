-- Asynchronous process runner used by SQL Server query execution.
local M = {}

---@class EnhanceHelperRunOptions: EnhanceHelperTimeouts
---@field process_timeout_ms integer? Total process deadline; default connect + command + 5 seconds

---@alias EnhanceHelperCallback fun(response: EnhanceHelperDecodedResponse?, error: string?)

---@class EnhanceHelperRunnerDependencies
---@field resolve fun(): string?, string? Offline verified cache lookup, never install
---@field spawn fun(cmd: string[], opts: table, callback: function): vim.SystemObj
---@field schedule fun(callback: function)
---@field after fun(ms: integer, callback: function): function Run once after ms; returns a stop function
---@field grace_ms fun(): integer How long a cancelled helper gets to stop the query before it's killed
---@field features (fun(path: string): table<string, boolean>)? The helper's optional request fields (--version)

---@class EnhanceHelperOperation
---@field callback EnhanceHelperCallback
---@field process vim.SystemObj?
---@field completed boolean
---@field queued boolean
---@field cancelled boolean
---@field response EnhanceHelperDecodedResponse?
---@field error string?
---@field exited boolean
---@field stopping boolean SIGINT sent
---@field forced boolean Killed after the grace period: the server may not have stopped the query
---@field timed_out boolean

---@class EnhanceHelperRunner
---@field private active EnhanceHelperOperation?
---@field private deps EnhanceHelperRunnerDependencies
local Runner = {}
Runner.__index = Runner

---Ask the helper to stop (SIGINT: its driver cancels the query on the server — SQL Server's attention,
---MySQL's KILL QUERY, PostgreSQL's cancel request), then kill it if it hasn't exited after the grace period.
---Killing alone only drops the connection, and a statement that sends nothing back keeps running.
local function stop(self, operation)
  if operation.exited or operation.stopping or not operation.process then return end
  operation.stopping = true
  pcall(operation.process.kill, operation.process, 'sigint')
  operation.stop_force = self.deps.after(self.deps.grace_ms(), function()
    if operation.exited then return end
    operation.forced = true
    pcall(operation.process.kill, operation.process, 'sigkill')
  end)
end

---@param operation EnhanceHelperOperation
local function deliver(self, operation)
  if operation.queued then return end
  operation.queued = true
  self.deps.schedule(function()
    if self.active ~= operation then return end
    -- Relinquish ownership BEFORE calling user code, which may run another query.
    self.active = nil
    operation.callback(operation.response, operation.error)
  end)
end

---Cancel the owned request: the helper is asked to stop the query, and the callback runs once it has
---(or was killed). Also overrides an exited result that has not yet reached its scheduled callback.
---@return boolean cancelled False if idle or already cancelled
function Runner:cancel()
  local operation = self.active
  if not operation or operation.cancelled then return false end
  operation.cancelled = true
  if operation.completed or not operation.process then
    operation.completed = true
    operation.response, operation.error = nil, (operation.label or 'SQL Server') .. ' helper cancelled'
    deliver(self, operation)
  else
    stop(self, operation)
  end
  return true
end

---Start a new request, superseding this owner's previous request/callback.
---All completion callbacks are scheduled; no shell, synchronous wait, or download.
---@param connection EnhanceHelperConnection
---@param query string Unchanged server SQL
---@param callback EnhanceHelperCallback
---@param opts EnhanceHelperRunOptions?
function Runner:run(connection, query, callback, opts)
  assert(type(callback) == 'function', 'SQL Server helper callback is required')
  local previous = self.active
  self.active = nil -- Invalidate callbacks before stopping the predecessor.
  if previous then stop(self, previous) end
  local operation = { callback = callback, completed = false, queued = false, cancelled = false,
    exited = false, stopping = false, forced = false, timed_out = false }
  self.active = operation
  local function fail(message)
    operation.completed = true
    operation.error = message
    deliver(self, operation)
  end

  local adapter = require('enhance.db.sqlserver_helper')
  local db = type(connection) == 'table' and connection.type or 'sqlserver'
  db = type(db) == 'string' and db:lower():gsub('[%s%-_]', '') or 'sqlserver'
  db = ({ mssql = 'sqlserver', mariadb = 'mysql', postgres = 'postgresql' })[db] or db
  local label = ({ sqlserver = 'SQL Server', mysql = 'MySQL', postgresql = 'PostgreSQL' })[db] or 'Database'
  operation.label = label
  opts = vim.deepcopy(opts or {})
  local body, request_error = adapter.encode_request(connection, query, opts)
  if not body then fail(request_error); return end
  local timeout = opts.process_timeout_ms
  if timeout == nil then
    timeout = require('enhance.db.query_timeout').process_ms(opts)
  end
  if type(timeout) ~= 'number' or timeout ~= math.floor(timeout) or timeout < 1 or timeout > 90000000 then
    fail('Invalid ' .. label .. ' helper process timeout'); return
  end
  local resolved, path = pcall(self.deps.resolve, db)
  if not resolved or type(path) ~= 'string' or path == '' then
    fail(label .. ' helper unavailable; rebuild enhance.nvim in lazy.nvim'); return
  end
  -- a helper without "maxRows" in --version gets no cap in the request (it would reject the field); the
  -- rows are cut after decoding instead
  if opts.max_rows and not (self.deps.features and self.deps.features(path) or {}).maxRows then
    operation.cap, opts.max_rows = opts.max_rows, nil
    body = adapter.encode_request(connection, query, opts)
  end
  -- Enhance's own deadline (not vim.system's, which sends SIGTERM): stopped like a cancel
  local stop_deadline
  local started, process = pcall(self.deps.spawn, { path }, {
    stdin = body, text = false, -- stderr is captured (the default): it only explains a crash (see _why)
  }, function(output)
    operation.exited = true
    if stop_deadline then stop_deadline() end
    if operation.stop_force then operation.stop_force() end
    if self.active ~= operation or operation.completed then return end
    operation.completed = true
    local unconfirmed = operation.forced
      and '; cancel not confirmed: the helper was stopped and the statement may still finish on the server' or ''
    if operation.cancelled then
      operation.error = label .. ' helper cancelled' .. unconfirmed
    elseif operation.timed_out then
      operation.error = label .. ' helper timed out' .. unconfirmed
    elseif output.signal ~= 0 and output.signal ~= nil then
      operation.error = label .. ' helper terminated unexpectedly' .. M._why(output.stderr, connection)
    else
      operation.response, operation.error = adapter.decode_response(output.stdout, output.code, db)
      if operation.error then operation.error = operation.error .. M._why(output.stderr, connection) end
      if operation.cap and operation.response then M._cap(operation.response, operation.cap) end
    end
    deliver(self, operation)
  end)
  if not started or type(process) ~= 'table' or type(process.kill) ~= 'function' then
    fail('Failed to start ' .. label .. ' helper'); return
  end
  operation.process = process
  stop_deadline = self.deps.after(timeout, function()
    if operation.exited or operation.completed then return end
    operation.timed_out = true
    stop(self, operation)
  end)
end

---@param deps EnhanceHelperRunnerDependencies
---@return EnhanceHelperRunner
local function new(deps)
  return setmetatable({ deps = deps }, Runner)
end

---Why a helper failed, from its stderr: the first line (e.g. "Unhandled exception. System.…"), without the
---password, at most 200 characters; "" when there's nothing safe to add
---@param stderr string?
---@param connection table
---@return string
function M._why(stderr, connection)
  local line = type(stderr) == 'string' and vim.trim(stderr):match('^[^\r\n]+') or nil
  if not line or line == '' then return '' end
  local password = type(connection) == 'table' and connection.password
  if type(password) == 'string' and password ~= '' then
    if #password < 6 then
      if line:find(password, 1, true) then return '' end -- a short password can't be told from other text
    else
      line = line:gsub(vim.pesc(password), '[redacted]')
    end
  end
  return ': ' .. line:sub(1, 200)
end

---Keep at most `cap` rows per result set (for helpers that can't do it themselves), noting the total
---@param response EnhanceHelperDecodedResponse
---@param cap integer
function M._cap(response, cap)
  local parsed = response.parsed_result
  for _, set in ipairs(parsed and (parsed.multiple_results and parsed.result_sets or { parsed }) or {}) do
    local rows = set.rows or {}
    if #rows > cap then
      set.total_rows, set.truncated = #rows, true
      for i = #rows, cap + 1, -1 do rows[i] = nil end
    end
  end
end

---What a helper binary supports, from its --version (asked once per binary)
---@type table<string, table<string, boolean>>
local features_of = {}

---@param path string
---@return table<string, boolean>
local function features(path)
  if features_of[path] then return features_of[path] end
  local found = {}
  local ok, result = pcall(function() return vim.system({ path, '--version' }, { text = true }):wait(5000) end)
  if ok and result and result.code == 0 then
    local decoded, value = pcall(vim.json.decode, result.stdout or '')
    for _, name in ipairs(decoded and type(value) == 'table' and type(value.features) == 'table' and value.features or {}) do
      found[name] = true
    end
  end
  features_of[path] = found
  return found
end

---Run `callback` once after `ms` (on libuv's loop); returns a function that stops it
---@param ms integer
---@param callback function
---@return function
local function after(ms, callback)
  local timer = vim.uv.new_timer()
  timer:start(ms, 0, function()
    if not timer:is_closing() then timer:close() end
    callback()
  end)
  return function()
    if not timer:is_closing() then timer:stop(); timer:close() end
  end
end

---`cancel_grace_seconds` in milliseconds (default 5 s)
---@return integer
local function grace_ms()
  local ok, enhance = pcall(require, 'enhance')
  local seconds = ok and type(enhance.get_config) == 'function' and (enhance.get_config() or {}).cancel_grace_seconds
  return math.floor((type(seconds) == 'number' and seconds or 5) * 1000)
end

---Create one owner per future query buffer/generation scope.
---Resolving a cached checksum is offline but synchronous; SQL execution is async.
---@return EnhanceHelperRunner
function M.new()
  return new({
    resolve = function(db) return require('enhance.helper_install').path(db) end,
    spawn = function(cmd, opts, callback) return vim.system(cmd, opts, callback) end,
    schedule = vim.schedule,
    after = after,
    grace_ms = grace_ms,
    features = features,
  })
end

M._new = new
M._after = after
return M
