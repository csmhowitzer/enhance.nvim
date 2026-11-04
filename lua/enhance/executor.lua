-- enhance.nvim - Query executor
-- Executes database queries using CLI tools (sqlite3, psql, etc.)

local M = {}

local sqlite_adapter    = require("enhance.db.sqlite")
local sqlserver_adapter = require("enhance.db.sqlserver")
local mysql_adapter     = require("enhance.db.mysql")
local postgres_adapter  = require("enhance.db.postgres")

---Test database connection
---@param connection table Database connection
---@return boolean success True if connection successful
---@return string? error_msg Error message if connection failed
function M.test_connection(connection)
  local db_type = connection.type:lower():gsub("[%s%-_]", "")

  if db_type == "sqlite" then
    return sqlite_adapter.test_connection(connection)

  elseif db_type == "sqlserver" or db_type == "mssql" then
    return sqlserver_adapter.test_connection(connection)

  elseif db_type == "mysql" or db_type == "mariadb" then
    return mysql_adapter.test_connection(connection)

  elseif db_type == "postgres" or db_type == "postgresql" then
    return postgres_adapter.test_connection(connection)
  end

  return false, "Unsupported database type: " .. connection.type
end

---Probe a connection without blocking interactive workspace navigation. SQL Server, MySQL and PostgreSQL
---go through the helper (SELECT 1 with the same driver, login and certificate rules as queries; the password
---over stdin; no sqlcmd/mysql/psql needed); SQLite through sqlite3.
---@param connection table
---@param callback fun(success: boolean, error_msg: string?)
---@return { kill: fun(self) }? process Stops the probe
function M.test_connection_async(connection, callback)
  local db_type = connection.type:lower():gsub('[%s%-_]', '')
  if db_type == 'sqlite' then
    local path = vim.fn.expand(connection.path)
    if vim.fn.filereadable(path) ~= 1 then
      vim.schedule(function() callback(false, 'Database file not found: ' .. path) end)
      return nil
    end
    return require('enhance.db.cli_credentials').system_async({ 'sqlite3', path, 'SELECT 1;' }, connection, db_type,
      function(output, code)
        if code == 0 then callback(true) else callback(false, 'Failed to connect to SQLite: ' .. output) end
      end)
  end
  local label = ({ sqlserver = 'SQL Server', mssql = 'SQL Server', mysql = 'MySQL', mariadb = 'MySQL',
    postgres = 'PostgreSQL', postgresql = 'PostgreSQL' })[db_type]
  if not label then
    vim.schedule(function() callback(false, 'Unsupported database type: ' .. connection.type) end)
    return nil
  end
  local runner = M._new_probe_runner()
  runner:run(connection, 'SELECT 1', function(response, err)
    if err then return callback(false, 'Failed to connect to ' .. label .. ': ' .. err) end
    if not response.ok then
      local first = response.errors and response.errors[1]
      return callback(false, 'Failed to connect to ' .. label .. ': '
        .. (first and first.message or 'the connection was refused'))
    end
    callback(true)
  end, { command_timeout_seconds = 15 })
  return { kill = function() runner:cancel() end }
end

M._new_probe_runner = function() return require('enhance.helper_runner').new() end

---Execute a query against a database connection
---@param connection table Database connection
---@param query string SQL query to execute
---@param query_bufnr number? Optional query buffer number (for associating results)
---The last query run from each query buffer, so its results can be re-run (r in results, R uncapped)
---@type table<integer, { connection: table, query: string }>
M.last_run = {}

---@param opts { max_rows: integer|false? }? max_rows overrides the max_rows option (false: every row)
---@return boolean started false when the run couldn't start (EnhanceQueryDone still fires, status "error")
---@return string? err Why
function M.execute(connection, query, query_bufnr, opts)
  local db_type = connection.type:lower():gsub("[%s%-_]", "")
  local runs = require('enhance.runs')
  local run = runs.start(connection, query_bufnr)
  opts = vim.tbl_extend('force', opts or {}, { run = run })
  if query_bufnr and not vim.api.nvim_buf_is_valid(query_bufnr) then
    runs.finish(run, { status = 'closed' })
    return false, 'The query buffer is gone'
  end
  if query_bufnr then M.last_run[query_bufnr] = { connection = connection, query = query } end
  require("enhance.progress").start(query_bufnr, connection.name) -- "Running on … 1.2s" until results show

  if db_type == "sqlite" then
    local started, err = M.execute_sqlite(connection, query, query_bufnr, opts)
    if started == false then
      require("enhance.progress").stop(query_bufnr)
      return false, err
    end
  elseif db_type == "sqlserver" or db_type == "mssql" then
    M.execute_sqlserver(connection, query, query_bufnr, opts)
  elseif db_type == "mysql" or db_type == "mariadb" then
    M.execute_mysql(connection, query, query_bufnr, opts)
  elseif db_type == "postgres" or db_type == "postgresql" then
    M.execute_postgres(connection, query, query_bufnr, opts)
  else
    local err = "Database type '" .. connection.type .. "' not yet supported"
    vim.notify(err, vim.log.levels.ERROR)
    require("enhance.progress").stop(query_bufnr)
    runs.finish(run, { status = 'error', message = err })
    return false, err
  end
  return true
end

---Execute a single SQLite statement and return parsed result (delegates to sqlite adapter)
---@param connection table SQLite connection
---@param statement_text string Single SQL statement
---@return table|nil Parsed result or nil on error
---@return string|nil Error message if execution failed
---@return number Execution time in milliseconds
---@return number Row count
local function execute_single_sqlite_statement(connection, statement_text)
  return sqlite_adapter.execute_single(connection, statement_text)
end

---Build a statement result object with a consistent structure
---@param stmt table Statement object with .type and .text fields
---@param connection table Database connection
---@param duration number Execution time in milliseconds
---@param row_count number Rows affected or returned
---@param parsed_result table|nil Parsed output (non-nil for successful SELECT)
---@param err string|nil Error message if execution failed
---@return table Statement result object
local function make_statement_result(stmt, connection, duration, row_count, parsed_result, err)
  local result = {
    type         = stmt.type,
    query_text   = stmt.text,
    elapsed      = duration,
    db_type      = connection.type,
    db_name      = connection.database or connection.name,
    executed_on  = os.date("%Y-%m-%d %H:%M:%S"),
  }

  if err then
    result.rows         = 0
    result.result_table = nil
    result.message      = "ERROR: " .. err
    result.error        = true
    return result
  end

  result.rows = row_count

  if stmt.type == "SELECT" or stmt.type == "UNKNOWN" or stmt.type == 'PRAGMA'
    or stmt.type == 'SHOW' or stmt.type == 'DESCRIBE' or stmt.type == 'EXPLAIN' then
    result.result_table = {
      headers = parsed_result and parsed_result.headers or {},
      rows    = parsed_result and parsed_result.rows    or {},
      column_types = parsed_result and parsed_result.column_types,
    }
    result.message = nil
  elseif stmt.type == "INSERT" or stmt.type == "UPDATE" or stmt.type == "DELETE" then
    result.result_table = nil
    local statement_matcher = require("enhance.statement_matcher")
    result.message = statement_matcher._generate_dml_message(stmt.type, row_count)
  elseif stmt.type == "CREATE" or stmt.type == "DROP" or stmt.type == "ALTER" then
    result.result_table = nil
    local statement_matcher = require("enhance.statement_matcher")
    local query_type = nil
    local upper = stmt.text:upper()
    if upper:match("^CREATE%s+TABLE") then
      query_type = "CREATE_TABLE"
    elseif upper:match("^DROP%s+TABLE") then
      query_type = "DROP_TABLE"
    elseif upper:match("^ALTER%s+TABLE") then
      query_type = "ALTER_TABLE"
    end
    result.message = statement_matcher._generate_ddl_message(query_type)
  end

  return result
end

---Execute statements individually (de-batched) using a DB-specific executor
---Shared implementation for all database types that support debatch mode.
---@param connection table Database connection
---@param groups table[] Execution groups from the statement classifier
---@param query_bufnr number? Optional query buffer number
---@param execute_single_fn function DB-specific single-statement executor
---  Signature: fn(connection, stmt_text) -> parsed_result, err, duration, row_count
---@param extra table? More metadata (run, truncated, max_rows)
local function display_debatch(connection, query_bufnr, all_statement_results, total_duration, had_error, extra)
  local formatter = require("enhance.formatter")
  local formatted_lines, total_table_rows, result_rows = formatter.format_multiple_statements(all_statement_results)

  -- Fallback: if the error result wasn't captured by the formatter, append a notice
  if had_error then
    local last = all_statement_results[#all_statement_results]
    if not (last and last.error) then
      table.insert(formatted_lines, "")
      table.insert(formatted_lines, "Query Execution Failed")
      table.insert(formatted_lines, "(Remaining statements not executed)")
    end
  end

  local metadata = {
    execution_time   = total_duration,
    row_count        = total_table_rows or 0,
    db_type          = connection.type,
    timestamp        = os.date("%Y-%m-%d %H:%M:%S"),
    connection_name  = connection.name,
    statement_count  = #all_statement_results,
    total_table_rows = total_table_rows,
    is_error         = had_error,
    statement_results = all_statement_results,
    result_rows     = result_rows,
  }
  for k, v in pairs(extra or {}) do metadata[k] = v end

  require("enhance.results").display(formatted_lines, connection, query_bufnr, metadata)

  if had_error then
    vim.notify("Query execution failed with partial results", vim.log.levels.WARN)
  end
end

local function group_sql(group)
  local texts = {}
  for _, stmt in ipairs(group.statements) do texts[#texts + 1] = stmt.text end
  -- Put separators on their own lines so a trailing -- comment cannot swallow them.
  return table.concat(texts, '\n;\n')
end

local function append_group_results(results, group, connection, sql, parsed_result, err, duration, row_count)
  if group.type == 'batch' and not err then
    local tables = parsed_result and parsed_result.result_sets or {}
    if #tables == 0 and parsed_result and parsed_result.headers then tables = { parsed_result } end
    for index, result_table in ipairs(tables) do
      local stmt = group.statements[index] or { type = 'SELECT', text = sql }
      table.insert(results, make_statement_result(stmt, connection, index == 1 and duration or 0,
        #result_table.rows, result_table, nil))
    end
  else
    table.insert(results, make_statement_result(group.statements[1], connection, duration, row_count, parsed_result, err))
  end
end

local function execute_debatch(connection, groups, query_bufnr, execute_single_fn)
  local results, duration, had_error = {}, 0, false
  for _, group in ipairs(groups) do
    local sql = group_sql(group)
    local parsed, err, elapsed, rows = execute_single_fn(connection, sql)
    duration = duration + elapsed
    append_group_results(results, group, connection, sql, parsed, err, elapsed, rows)
    if err then had_error = true; break end
  end
  display_debatch(connection, query_bufnr, results, duration, had_error)
end

---Execute SQLite statements individually (de-batched)
---@param connection table SQLite connection
---@param groups table[] Execution groups from classifier
---@param query_bufnr number? Optional query buffer number
local function execute_debatch_sqlite(connection, groups, query_bufnr)
  execute_debatch(connection, groups, query_bufnr, execute_single_sqlite_statement)
end

local sqlite_queries = {}
local sqlite_group = vim.api.nvim_create_augroup('EnhanceSQLiteQueries', { clear = true })
local function cancel_sqlite(key)
  local state = sqlite_queries[key]
  if not state then return false end
  sqlite_queries[key] = nil
  if state.timer and not state.timer:is_closing() then state.timer:stop(); state.timer:close() end
  if state.process then
    state.process:kill(9)
  elseif state.job and state.job > 0 then
    vim.fn.jobstop(state.job)
  end
  return true
end
vim.api.nvim_create_autocmd({ 'BufWipeout', 'VimLeavePre' }, {
  group = sqlite_group,
  callback = function(event)
    for key in pairs(sqlite_queries) do
      if event.event == 'VimLeavePre' or key == event.buf then cancel_sqlite(key) end
    end
  end,
})

---Execute SQLite query using sqlite3 CLI
---@param connection table SQLite connection
---@param query string SQL query
---@param query_bufnr number? Optional query buffer number
---@return boolean? started false when it couldn't start
---@return string? err
function M.execute_sqlite(connection, query, query_bufnr, opts)
  if query_bufnr and not vim.api.nvim_buf_is_valid(query_bufnr) then return false, 'The query buffer is gone' end
  local run = opts and opts.run
  -- runs without a buffer each get their own slot (a second one no longer stops the first)
  local key = query_bufnr or ('anon:' .. (run and run.id or tostring({})))
  cancel_sqlite(key)
  local state = {}
  sqlite_queries[key] = state
  local output_lines = {}
  local start_time = vim.loop.hrtime()
  local affected_rows = nil

  -- Expand path
  local db_path = vim.fn.expand(connection.path)

  -- Check if database exists
  if vim.fn.filereadable(db_path) ~= 1 then
    sqlite_queries[key] = nil
    local err = "Database file not found: " .. db_path
    vim.notify(err, vim.log.levels.ERROR)
    require('enhance.runs').finish(run, { status = 'error', message = err })
    return false, err
  end

  -- One sqlite3 process for the whole script (see db/sqlite.lua): PRAGMAs and temp tables apply to the
  -- statements after them; each statement's rows, changes or error come back separately
  local statements = require("enhance.statement_detector").detect_statements(query)
  if #statements == 0 then statements = { { type = 'UNKNOWN', text = query } } end
  local cap = opts and opts.max_rows
  if cap == nil then
    local ok_config, enhance = pcall(require, 'enhance')
    local config = ok_config and type(enhance.get_config) == 'function' and enhance.get_config() or nil
    cap = type(config) == 'table' and config.max_rows
    if cap == nil then cap = 10000 end
  end
  state.process = sqlite_adapter.run_script_async(connection, statements, { max_rows = cap or nil },
    function(results, err, duration)
      if sqlite_queries[key] ~= state then return end
      sqlite_queries[key] = nil
      if query_bufnr and not vim.api.nvim_buf_is_valid(query_bufnr) then return end
      if err then
        vim.notify("Query execution failed", vim.log.levels.ERROR)
        require("enhance.results").display({ "Query Execution Failed", err }, connection, query_bufnr, {
          execution_time = duration, db_type = connection.type, timestamp = os.date("%Y-%m-%d %H:%M:%S"),
          connection_name = connection.name, is_error = true, run = run,
        })
        return
      end

      -- one statement that returned rows: the same table display as the other engines
      local only = #statements == 1 and results[1]
      if only and only.result and not only.error then
        local parsed = only.result
        local lines, result_rows = require("enhance.formatter").format(parsed)
        require("enhance.results").display(lines, connection, query_bufnr, {
          execution_time = duration, row_count = #parsed.rows, db_type = connection.type,
          timestamp = os.date("%Y-%m-%d %H:%M:%S"), connection_name = connection.name,
          parsed_result = parsed, result_rows = result_rows, run = run,
          truncated = parsed.truncated, total_rows = parsed.total_rows, max_rows = parsed.truncated and cap or nil,
        })
        return
      end

      -- several statements (or a write): one section per statement that ran, stopping at an error
      local statement_results, had_error, truncated, total = {}, false, nil, 0
      for i, outcome in ipairs(results) do
        local stmt = statements[i]
        local is_write = stmt.type == 'INSERT' or stmt.type == 'UPDATE' or stmt.type == 'DELETE'
        local rows = outcome.result and #outcome.result.rows or (is_write and outcome.changes) or 0
        statement_results[#statement_results + 1] = make_statement_result(stmt, connection, i == 1 and duration or 0,
          rows, outcome.result, outcome.error)
        if outcome.result then
          total = total + outcome.result.total_rows
          truncated = truncated or outcome.result.truncated
        end
        if outcome.error then had_error = true; break end
      end
      display_debatch(connection, query_bufnr, statement_results, duration, had_error,
        { run = run, truncated = truncated, max_rows = truncated and cap or nil })
    end)
  -- (if sqlite3 couldn't start, the callback still runs, with the error, and frees the slot)
end

local sqlserver_queries = {}
local sqlserver_group = vim.api.nvim_create_augroup('EnhanceSQLServerQueries', { clear = true })
vim.api.nvim_create_autocmd({ 'BufWipeout', 'VimLeavePre' }, {
  group = sqlserver_group,
  callback = function(event)
    for key, state in pairs(sqlserver_queries) do
      if event.event == 'VimLeavePre' or key == event.buf then
        sqlserver_queries[key] = nil
        state.runner:cancel()
      end
    end
  end,
})

---Cancel a SQL Server query owned by a query buffer (or the anonymous owner).
---@param query_bufnr number?
---@return boolean
function M.cancel_query(query_bufnr)
  if not query_bufnr then -- every run without a buffer
    local any = false
    for key, state in pairs(sqlserver_queries) do
      if type(key) == 'string' and state.runner:cancel() then any = true end
    end
    return any
  end
  local state = sqlserver_queries[query_bufnr]
  if not (state and state.runner:cancel()) then return false end
  -- the helper stops the query on the server; the results window says how it went once it has
  require('enhance.progress').cancelling(query_bufnr)
  return true
end
M.cancel_sqlserver = M.cancel_query -- Compatibility alias for the shared query owner.

---Drop a query owner without cancelling (tests swap runners between cases)
---@param query_bufnr number?
function M._forget_query(query_bufnr)
  if query_bufnr then sqlserver_queries[query_bufnr] = nil; return end
  for key in pairs(sqlserver_queries) do
    if type(key) == 'string' then sqlserver_queries[key] = nil end
  end
end

---Execute unchanged server SQL through the structured helper, never CLI text.
---@param connection table SQL Server connection
---@param query string SQL query
---@param query_bufnr number? Optional query buffer number
---@param opts { max_rows: integer|false?, run: EnhanceRun? }?
local function execute_helper(connection, query, query_bufnr, opts)
  if query_bufnr and not vim.api.nvim_buf_is_valid(query_bufnr) then return end
  local run = opts and opts.run
  -- max_rows: the option (default 10,000), or this run's override (R in results: false, every row)
  local cap = opts and opts.max_rows
  if cap == nil then
    local ok, enhance = pcall(require, 'enhance')
    local config = ok and type(enhance.get_config) == 'function' and enhance.get_config() or nil
    cap = type(config) == 'table' and config.max_rows
    if cap == nil then cap = 10000 end
  end
  -- runs without a buffer each get their own slot (a second one no longer stops the first)
  local key = query_bufnr or ('anon:' .. (run and run.id or tostring({})))
  local state = sqlserver_queries[key]
  if not state then
    state = { runner = require('enhance.helper_runner').new(), generation = 0 }
    sqlserver_queries[key] = state
  end
  state.generation = state.generation + 1
  local generation = state.generation
  state.runner:run(connection, query, function(response, err)
    if sqlserver_queries[key] ~= state or state.generation ~= generation
      or (query_bufnr and not vim.api.nvim_buf_is_valid(query_bufnr)) then return end
    local metadata = {
      db_type = connection.type, connection_name = connection.name,
      timestamp = os.date('%Y-%m-%d %H:%M:%S'), execution_time = 0, row_count = 0,
      is_error = err ~= nil or not response.ok, transport = 'helper', run = run,
    }
    if type(key) == 'string' then sqlserver_queries[key] = nil end -- an anonymous run's slot is done
    local lines
    local cancelled = err and err:find(' helper cancelled', 1, true)
    if cancelled then metadata.status = 'cancelled' end
    if err then
      lines = { cancelled and 'Query Cancelled' or 'Query Execution Failed', err }
      -- Also replace parsed metadata in a reused results buffer on transport errors.
      metadata.parsed_result = { headers = {}, rows = {}, metadata = { db_type = connection.type, transport = 'helper' } }
      metadata.result_rows = {}
    else
      metadata.execution_time = response.duration_ms
      metadata.parsed_result = response.parsed_result
      metadata.messages, metadata.errors = response.messages, response.errors
      metadata.affected_rows = response.affected_rows
      local parsed = response.parsed_result
      local sets = parsed.multiple_results and parsed.result_sets or { parsed }
      for _, result in ipairs(sets) do
        metadata.row_count = metadata.row_count + #result.rows
        -- rows past max_rows were left out: the status line says how many there were
        metadata.total_rows = (metadata.total_rows or 0) + (result.total_rows or #result.rows)
        if result.truncated then metadata.truncated = true end
      end
      if metadata.truncated then metadata.max_rows = cap end
      lines, metadata.result_rows = require('enhance.formatter').format(parsed)
      if response.affected_rows ~= vim.NIL then
        lines[#lines + 1] = 'Rows affected: ' .. tostring(response.affected_rows)
      end
      for _, message in ipairs(response.messages) do
        for _, line in ipairs(vim.split(message.message, '\n', { plain = true })) do
          lines[#lines + 1] = 'Message: ' .. line
        end
      end
      local error_lines = {}
      for _, error in ipairs(response.errors) do
        local label = 'ERROR: '
        if type(error.number) == 'number' then label = label .. 'Msg ' .. error.number .. ': ' end
        if type(error.sqlState) == 'string' then label = label .. '[' .. error.sqlState .. '] ' end
        for _, line in ipairs(vim.split(error.message, '\n', { plain = true })) do
          error_lines[#error_lines + 1] = label .. line
        end
      end
      if #error_lines > 0 then
        -- errors first (not under thousands of rows), then what ran before them; cell lookups shift along
        error_lines[#error_lines + 1] = ''
        local shifted = {}
        for line, row in pairs(metadata.result_rows or {}) do shifted[line + #error_lines] = row end
        metadata.result_rows = shifted
        lines = vim.list_extend(error_lines, lines)
      end
    end
    if cancelled then
      vim.notify(err:find('not confirmed', 1, true) and err or 'Query cancelled', vim.log.levels.WARN)
    elseif metadata.is_error then
      vim.notify('Query execution failed', vim.log.levels.ERROR)
    end
    require('enhance.results').display(lines, connection, query_bufnr, metadata)
    -- enhance.bod's catalog follows schema changes anywhere in the script
    if not metadata.is_error and require('enhance.catalog').changes_schema(query) then
      require('enhance.catalog').refresh(connection)
    end
    local query_upper = query:upper():gsub('^%s+', '')
    if not metadata.is_error and (query_upper:match('^CREATE%s+TABLE')
      or query_upper:match('^DROP%s+TABLE') or query_upper:match('^ALTER%s+TABLE')) then
      local explorer = require('enhance.explorer')
      if explorer.is_open() then explorer.refresh() end
    end
  end, { max_rows = cap or nil })
end

M.execute_sqlserver = execute_helper

-- All network-engine query paths share the same lossless response consumers and ownership.
M.execute_mysql = execute_helper
M.execute_postgres = execute_helper

-- Expose for testing
M._execute_sqlite = M.execute_sqlite
M._execute_sqlserver = M.execute_sqlserver
M._execute_mysql = M.execute_mysql
M._execute_postgres = M.execute_postgres
M._execute_single_sqlite_statement = execute_single_sqlite_statement
M._execute_debatch_sqlite = execute_debatch_sqlite
M._prepare_sqlite_query = sqlite_adapter.prepare_query

return M
