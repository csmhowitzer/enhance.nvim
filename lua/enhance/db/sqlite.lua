-- enhance.nvim - SQLite: the whole script runs in one sqlite3 process (see below)

local M = {}

---Private: normalize blank/empty column headers with positional fallbacks
local function normalize_headers(headers)
  local out = {}
  for i, h in ipairs(headers) do
    out[i] = (h == "" or h:match("^%s*$")) and string.format("(column-%d)", i) or h
  end
  return out
end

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
