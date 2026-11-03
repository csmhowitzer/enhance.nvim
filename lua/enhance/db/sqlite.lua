-- enhance.nvim - SQLite database module
-- Implements the database module contract for SQLite connections via sqlite3 CLI

local M = {}

local function run_sqlite(cmd)
  local ok, result = pcall(function()
    return vim.system(cmd, { text = true,
      timeout = require('enhance.db.query_timeout').command_seconds * 1000 }):wait()
  end)
  if not ok then return 'Failed to start SQLite CLI', -1 end
  local output = (result.stdout or '') .. (result.stderr or '')
  if result.code == 124 then
    return 'SQLite query timed out after ' .. require('enhance.db.query_timeout').command_seconds .. ' seconds', 124
  end
  return output, result.code or -1
end

---SQLite supports de-batch execution (each statement run individually)
---@type boolean
M.supports_debatch = true

---Test a SQLite connection by checking file accessibility and running a probe query
---@param connection table SQLite connection with .path field
---@return boolean success
---@return string? error_msg
function M.test_connection(connection)
  local db_path = vim.fn.expand(connection.path)

  if vim.fn.filereadable(db_path) == 0 then
    return false, "Database file not found: " .. db_path
  end

  local output, exit_code = run_sqlite({ "sqlite3", db_path, "SELECT 1;" })
  if exit_code ~= 0 then
    return false, "Failed to connect to SQLite database: " .. output
  end

  return true, nil
end

---Detect if a statement is DML and append SELECT changes() if so.
---SQLite does not natively return a row-count for DML; changes() gives us that.
---@param statement_text string Raw SQL statement
---@return boolean is_dml
---@return string exec_query Statement ready for execution (changes() appended for DML)
function M.prepare_query(statement_text)
  local trimmed = statement_text:upper():gsub("^%s+", "")
  local is_dml = trimmed:match("^INSERT%s") ~= nil
             or trimmed:match("^UPDATE%s") ~= nil
             or trimmed:match("^DELETE%s") ~= nil
  local exec_query = is_dml and (statement_text .. "; SELECT changes();") or statement_text
  return is_dml, exec_query
end

---Check output lines for detectable SQL errors.
---SQLite signals errors via non-zero exit code rather than output patterns,
---so this always returns false (error detection is handled by exit code in execute_single).
---@param _output_lines string[]
---@return boolean
function M.has_error(_output_lines)
  return false
end

---Private: normalize blank/empty column headers with positional fallbacks
local function normalize_headers(headers)
  local out = {}
  for i, h in ipairs(headers) do
    out[i] = (h == "" or h:match("^%s*$")) and string.format("(column-%d)", i) or h
  end
  return out
end

---Private: parse a single SQLite result set chunk.
---Chunk layout: [1]=header line, [2]=separator line (dashes), [3+]=data rows.
---@param chunk string[] Slice of output lines starting from the header line
---@return table {headers: string[], rows: string[][]}
local function parse_chunk(chunk)
  if not chunk or #chunk < 2 then return { headers = {}, rows = {} } end
  local header_line    = chunk[1]
  local separator_line = chunk[2]
  local headers, rows, col_pos, sp = {}, {}, {}, 1
  for dg in separator_line:gmatch("%S+") do
    local pos = separator_line:find(dg, sp, true)
    table.insert(col_pos, { start = pos, width = #dg })
    sp = pos + #dg
  end
  for h in header_line:gmatch("%S+") do table.insert(headers, h) end
  while #headers < #col_pos do table.insert(headers, "") end
  headers = normalize_headers(headers)
  for i = 3, #chunk do
    local line = chunk[i]
    if line == "" or line:match("^[%-%s]+$") then break end
    local row = {}
    for _, col in ipairs(col_pos) do
      table.insert(row, vim.trim(line:sub(col.start, col.start + col.width - 1)))
    end
    if #row > 0 then table.insert(rows, row) end
  end
  return { headers = headers, rows = rows }
end

---Grammar descriptor for the normalized parser pipeline.
---SQLite uses separator mode: dash separator lines mark the START of each result set.
---@type DbGrammar
M.grammar = {
  db_type        = "sqlite",
  boundary_mode  = "separator",
  boundary_match = function(line) return line:match("^[%-%s]+$") and line:match("%S") and true or false end,
  parse_chunk    = parse_chunk,
}

---Execute a single SQLite statement synchronously and return a parsed result.
---For DML statements, changes() is appended to capture the affected-row count.
---@param connection table SQLite connection
---@param statement_text string Single SQL statement
---@return table|nil parsed_result  nil on error
---@return string|nil error_msg     populated on error
---@return number duration          milliseconds
---@return number row_count
local function parse_execution(output, exit_code, duration, is_dml)
  -- Split output into non-empty lines
  local output_lines = {}
  for line in output:gmatch("[^\r\n]+") do
    if line ~= "" then
      table.insert(output_lines, line)
    end
  end

  if exit_code ~= 0 then
    return nil, output, duration, 0
  end

  local row_count = 0

  if is_dml and #output_lines > 0 then
    -- DML: the last output line is the changes() integer value.
    -- sqlite3 outputs: header line, separator line, value line.
    local changes = tonumber(output_lines[#output_lines])
    if changes then
      row_count = changes
      -- Remove the three changes() lines (value, separator, header) if present
      if #output_lines >= 3 then
        table.remove(output_lines) -- value
        table.remove(output_lines) -- separator
        table.remove(output_lines) -- header ("changes()")
      end
    end
  else
    -- SELECT: count non-empty data rows (skip header line + separator line at top)
    for i = 3, #output_lines do
      if output_lines[i]:match("%S") then
        row_count = row_count + 1
      end
    end
  end

  local parser = require("enhance.parser")
  local parsed_result = parser.parse(output_lines, M.grammar)

  return parsed_result, nil, duration, row_count
end

function M.execute_single(connection, statement_text)
  local start_time = vim.loop.hrtime()
  local is_dml, exec_query = M.prepare_query(statement_text)
  local output, exit_code = run_sqlite({ 'sqlite3', vim.fn.expand(connection.path), '-column', '-header', exec_query })
  return parse_execution(output, exit_code, (vim.loop.hrtime() - start_time) / 1000000, is_dml)
end

---Run one SQLite execution group without blocking the editor.
---@param connection table
---@param statement_text string
---@param callback fun(parsed: table?, err: string?, duration: number, row_count: number)
---@return table? process Process handle for cancellation
function M.execute_single_async(connection, statement_text, callback)
  local start_time = vim.loop.hrtime()
  local is_dml, exec_query = M.prepare_query(statement_text)
  local cmd = { 'sqlite3', vim.fn.expand(connection.path), '-column', '-header', exec_query }
  local ok, process = pcall(vim.system, cmd, {
    text = true, timeout = require('enhance.db.query_timeout').command_seconds * 1000,
  }, function(result)
    vim.schedule(function()
      local output = (result.stdout or '') .. (result.stderr or '')
      if result.code == 124 then
        output = 'SQLite query timed out after ' .. require('enhance.db.query_timeout').command_seconds .. ' seconds'
      end
      callback(parse_execution(output, result.code or -1,
        (vim.loop.hrtime() - start_time) / 1000000, is_dml))
    end)
  end)
  if not ok or not process then
    vim.schedule(function()
      callback(nil, 'Failed to start SQLite CLI', (vim.loop.hrtime() - start_time) / 1000000, 0)
    end)
    return nil
  end
  return process
end

-- Expose internals for testing (M._function_name pattern)
M._test_connection  = M.test_connection
M._prepare_query    = M.prepare_query
M._has_error        = M.has_error
M._execute_single   = M.execute_single

-- One script, one sqlite3 process -----------------------------------------------------------------------
-- The whole script goes to a single sqlite3 on stdin (no argv: no length limit, a leading "--" comment is
-- just a comment), so PRAGMAs, temp tables and transactions apply to the statements after them. A marker
-- line before each statement splits the output; ".mode quote" prints every value as a SQL literal, by
-- position ('text', NULL, X'00ff', 1.5), so NULL differs from '', multi-line text and duplicate column
-- names survive; ".changes on" reports each statement's affected rows; -bail stops at the first error.

---@param nonce string
---@param index integer
---@return string
local function marker(nonce, index)
  return '\1ENHANCE' .. nonce .. ':' .. index .. '\1'
end

---The stdin script for a list of statements
---@param statements { text: string }[]
---@param nonce string
---@return string
function M.script(statements, nonce)
  local out = { '.mode quote', '.headers on', '.changes on' }
  for i, stmt in ipairs(statements) do
    out[#out + 1] = '.print ' .. marker(nonce, i)
    -- the statement on its own lines, ended on its own line so a trailing -- comment can't swallow the ;
    out[#out + 1] = stmt.text
    out[#out + 1] = ';'
  end
  return table.concat(out, '\n') .. '\n'
end

---Parse one statement's quote-mode output: header row, data rows, "changes:" lines
---@param text string
---@param max_rows integer?
---@return { headers: string[], rows: table[], total_rows: integer, truncated: boolean? }? result nil when it printed no rows
---@return integer? changes
local function parse_quoted(text, max_rows)
  local i, n = 1, #text
  local rows, changes = {}, nil
  while i <= n do
    local changed, after = text:match('^changes:%s+(%d+)%s+total_changes:%s+%d+\n?()', i)
    if changed then
      changes, i = tonumber(changed), after
    else
      local row = {}
      while i <= n do
        local c = text:sub(i, i)
        if c == "'" then -- 'text' with '' for a quote; may span lines
          local parts, j = {}, i + 1
          while j <= n do
            local q = text:find("'", j, true)
            if not q then parts[#parts + 1] = text:sub(j); j = n + 1; break end
            parts[#parts + 1] = text:sub(j, q - 1)
            if text:sub(q + 1, q + 1) == "'" then parts[#parts + 1] = "'"; j = q + 2 else j = q + 1; break end
          end
          row[#row + 1] = table.concat(parts)
          i = j
        elseif text:sub(i, i + 1):upper() == "X'" then -- blob: shown as 0x… like SQL Server's binary
          local close = text:find("'", i + 2, true) or n
          row[#row + 1] = '0x' .. text:sub(i + 2, close - 1):upper()
          i = close + 1
        else -- NULL or a number, up to the next , or end of line
          local value, next_i = text:match('^([^,\n]*)()', i)
          row[#row + 1] = value == 'NULL' and vim.NIL or value
          i = next_i
        end
        local sep = text:sub(i, i)
        i = i + 1
        if sep ~= ',' then break end -- end of the row
      end
      rows[#rows + 1] = row
    end
  end
  if #rows == 0 then return nil, changes end
  local headers = table.remove(rows, 1)
  for k, h in ipairs(headers) do headers[k] = h == vim.NIL and '' or h end
  headers = normalize_headers(headers)
  local total = #rows
  local truncated = nil
  if max_rows and total > max_rows then
    for k = total, max_rows + 1, -1 do rows[k] = nil end
    truncated = true
  end
  return { headers = headers, rows = rows, total_rows = total, truncated = truncated }, changes
end

---Split a script run's output into per-statement results
---@param stdout string
---@param stderr string
---@param statements table[]
---@param nonce string
---@param max_rows integer?
---@return { result: table?, changes: integer?, error: string? }[] One entry per statement that ran (the failing one last)
function M.parse_script(stdout, stderr, statements, nonce, max_rows)
  local starts = {}
  for i = 1, #statements do
    local s, e = stdout:find(marker(nonce, i) .. '\n', 1, true)
    if not s then break end
    starts[i] = { s, e }
  end
  local out = {}
  for i, pos in ipairs(starts) do
    local stop = starts[i + 1] and starts[i + 1][1] - 1 or #stdout
    local result, changes = parse_quoted(stdout:sub(pos[2] + 1, stop), max_rows)
    out[i] = { result = result, changes = changes }
  end
  local err = vim.trim(stderr or '')
  if err ~= '' then
    -- -bail: the error belongs to the last statement that started
    local message = err:gsub('^%a+ error near line %d+:%s*', ''):gsub('\n.*$', '')
    if #out == 0 then out[1] = {} end
    out[#out].error = message
  end
  return out
end

---Run statements in one sqlite3 process
---@param connection table
---@param statements { text: string }[]
---@param opts { max_rows: integer?, timeout_ms: integer? }
---@param callback fun(results: table[]?, err: string?, duration_ms: number)
---@return vim.SystemObj?
function M.run_script_async(connection, statements, opts, callback)
  local nonce = tostring(math.random(100000000, 999999999))
  local start = vim.uv.hrtime()
  local ok, process = pcall(vim.system, { 'sqlite3', '-bail', vim.fn.expand(connection.path) }, {
    stdin = M.script(statements, nonce), text = true,
    timeout = opts.timeout_ms or require('enhance.db.query_timeout').command_seconds * 1000,
  }, function(result)
    local duration = (vim.uv.hrtime() - start) / 1e6
    vim.schedule(function()
      if result.code == 124 then
        return callback(nil, 'SQLite query timed out after '
          .. require('enhance.db.query_timeout').command_seconds .. ' seconds', duration)
      end
      if result.signal and result.signal ~= 0 then return callback(nil, 'SQLite query stopped', duration) end
      callback(M.parse_script(result.stdout or '', result.stderr or '', statements, nonce, opts.max_rows), nil, duration)
    end)
  end)
  if not ok then
    vim.schedule(function() callback(nil, 'Failed to start SQLite CLI', 0) end)
    return nil
  end
  return process
end

M._parse_quoted = parse_quoted

return M
