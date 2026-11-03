-- Metadata queries for the explorer's dashboards and object scripts through the helper (no sqlcmd/mysql/psql),
-- handing back the shape their parsers read from the CLIs: rows as "a|b|c" lines, or text joined per engine.
-- explorer_source = "cli" keeps the CLI path (for comparing; to be removed).

local M = {}

---@return boolean
function M.enabled()
  local ok, enhance = pcall(require, 'enhance')
  local config = ok and type(enhance.get_config) == 'function' and enhance.get_config() or nil
  return not (type(config) == 'table' and config.explorer_source == 'cli')
end

M._new_runner = function() return require('enhance.helper_runner').new() end

---Every row of every result set, NULL as "NULL" (as the CLIs printed it)
---@param connection table
---@param query string
---@param callback fun(rows: string[][]?)
---@return { kill: fun(self) } handle Stops the query
function M.rows(connection, query, callback)
  local runner = M._new_runner()
  runner:run(connection, query, function(response, err)
    if err or not response or not response.ok then return callback(nil) end
    local parsed = response.parsed_result
    local out = {}
    for _, set in ipairs(parsed.multiple_results and parsed.result_sets or { parsed }) do
      for _, row in ipairs(set.rows or {}) do
        local cells = {}
        for i, value in ipairs(row) do cells[i] = value == vim.NIL and 'NULL' or value end
        out[#out + 1] = cells
      end
    end
    callback(out)
  end)
  return { kill = function() runner:cancel() end }
end

---Rows as lines: cells joined with "|", a multi-line cell (a definition) split into its lines
---@param connection table
---@param query string
---@param callback fun(lines: string[]?)
---@return { kill: fun(self) }
function M.lines(connection, query, callback)
  return M.rows(connection, query, function(rows)
    if not rows then return callback(nil) end
    local lines = {}
    for _, cells in ipairs(rows) do
      for _, line in ipairs(vim.split(table.concat(cells, '|'), '\r?\n')) do lines[#lines + 1] = line end
    end
    callback(lines)
  end)
end

---The whole result as text, cells joined like the engine's CLI did (MySQL -B tabs, psql -A "|", sqlcmd spaces)
---@param connection table
---@param query string
---@param callback fun(text: string?)? Without one, waits (up to 30 s) and returns the text
---@return string|table|nil
function M.text(connection, query, callback)
  local db = (connection.type or ''):lower()
  local sep = (db:find('mysql') or db:find('maria')) and '\t' or db:find('postgres') and '|' or ' '
  local function join(rows)
    if not rows then return nil end
    local lines = {}
    for _, cells in ipairs(rows) do lines[#lines + 1] = table.concat(cells, sep) end
    local text = table.concat(lines, '\n')
    return text ~= '' and text or nil
  end
  if callback then
    return M.rows(connection, query, function(rows) callback(join(rows)) end)
  end
  local done, result = false, nil
  M.rows(connection, query, function(rows) done, result = true, join(rows) end)
  vim.wait(30000, function() return done end, 20)
  return result
end

return M
