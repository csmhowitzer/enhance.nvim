-- The connected database's catalog for enhance.bod (completion): tables and views, their columns (type,
-- nullable, primary and foreign keys) and routines. Fetched once per connection in the background through
-- the helper (the password goes over stdin, never into a command line or buffer variable), kept for the
-- session; refresh() after DDL.

local M = {}

---@class EnhanceCatalogColumn
---@field name string
---@field type string e.g. "nvarchar(50)", "int"
---@field nullable boolean
---@field pk boolean
---@field fk { schema: string, table: string, column: string }?

---@class EnhanceCatalogTable
---@field schema string
---@field name string
---@field kind 'table'|'view'
---@field columns EnhanceCatalogColumn[]

---@class EnhanceCatalog
---@field state 'loading'|'ready'|'failed'
---@field default_schema string
---@field tables EnhanceCatalogTable[]
---@field by_key table<string, EnhanceCatalogTable> "schema.table" and "table" (lowercase) -> table
---@field schemas table<string, EnhanceCatalogTable[]> schema -> its tables
---@field routines { schema: string, name: string, kind: 'procedure'|'function' }[]
---@field truncated boolean More columns than COLUMN_LIMIT: only the first were kept

local COLUMN_LIMIT = 50000

local QUERIES = {
  sqlserver = [[
SET NOCOUNT ON;
SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE FROM INFORMATION_SCHEMA.TABLES ORDER BY TABLE_SCHEMA, TABLE_NAME;
SELECT TOP (%d) TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, DATA_TYPE, CHARACTER_MAXIMUM_LENGTH, IS_NULLABLE
FROM INFORMATION_SCHEMA.COLUMNS ORDER BY TABLE_SCHEMA, TABLE_NAME, ORDINAL_POSITION;
SELECT k.TABLE_SCHEMA, k.TABLE_NAME, k.COLUMN_NAME
FROM INFORMATION_SCHEMA.TABLE_CONSTRAINTS AS c
JOIN INFORMATION_SCHEMA.KEY_COLUMN_USAGE AS k
  ON k.CONSTRAINT_SCHEMA = c.CONSTRAINT_SCHEMA AND k.CONSTRAINT_NAME = c.CONSTRAINT_NAME
WHERE c.CONSTRAINT_TYPE = 'PRIMARY KEY';
SELECT OBJECT_SCHEMA_NAME(f.parent_object_id), OBJECT_NAME(f.parent_object_id), pc.name,
  OBJECT_SCHEMA_NAME(f.referenced_object_id), OBJECT_NAME(f.referenced_object_id), rc.name
FROM sys.foreign_key_columns AS f
JOIN sys.columns AS pc ON pc.object_id = f.parent_object_id AND pc.column_id = f.parent_column_id
JOIN sys.columns AS rc ON rc.object_id = f.referenced_object_id AND rc.column_id = f.referenced_column_id;
SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE FROM INFORMATION_SCHEMA.ROUTINES ORDER BY ROUTINE_SCHEMA, ROUTINE_NAME;
]],
  mysql = [[
SELECT TABLE_SCHEMA, TABLE_NAME, TABLE_TYPE FROM information_schema.TABLES
WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME;
SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, DATA_TYPE, CHARACTER_MAXIMUM_LENGTH, IS_NULLABLE
FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME, ORDINAL_POSITION LIMIT %d;
SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME FROM information_schema.KEY_COLUMN_USAGE
WHERE TABLE_SCHEMA = DATABASE() AND CONSTRAINT_NAME = 'PRIMARY';
SELECT TABLE_SCHEMA, TABLE_NAME, COLUMN_NAME, REFERENCED_TABLE_SCHEMA, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME
FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = DATABASE() AND REFERENCED_TABLE_NAME IS NOT NULL;
SELECT ROUTINE_SCHEMA, ROUTINE_NAME, ROUTINE_TYPE FROM information_schema.ROUTINES
WHERE ROUTINE_SCHEMA = DATABASE() ORDER BY ROUTINE_NAME;
]],
  postgresql = [[
SELECT table_schema, table_name, table_type FROM information_schema.tables
WHERE table_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY table_schema, table_name;
SELECT table_schema, table_name, column_name, data_type, character_maximum_length, is_nullable
FROM information_schema.columns WHERE table_schema NOT IN ('pg_catalog', 'information_schema')
ORDER BY table_schema, table_name, ordinal_position LIMIT %d;
SELECT k.table_schema, k.table_name, k.column_name
FROM information_schema.table_constraints AS c
JOIN information_schema.key_column_usage AS k
  ON k.constraint_schema = c.constraint_schema AND k.constraint_name = c.constraint_name
WHERE c.constraint_type = 'PRIMARY KEY' AND c.table_schema NOT IN ('pg_catalog', 'information_schema');
SELECT k.table_schema, k.table_name, k.column_name, u.table_schema, u.table_name, u.column_name
FROM information_schema.referential_constraints AS r
JOIN information_schema.key_column_usage AS k
  ON k.constraint_schema = r.constraint_schema AND k.constraint_name = r.constraint_name
JOIN information_schema.key_column_usage AS u
  ON u.constraint_schema = r.unique_constraint_schema AND u.constraint_name = r.unique_constraint_name
 AND u.ordinal_position = k.position_in_unique_constraint;
SELECT routine_schema, routine_name, routine_type FROM information_schema.routines
WHERE routine_schema NOT IN ('pg_catalog', 'information_schema') ORDER BY routine_schema, routine_name;
]],
}

---@param connection table
---@return string? db 'sqlserver'|'mysql'|'postgresql'
local function engine(connection)
  local db = type(connection.type) == 'string' and connection.type:lower():gsub('[%s%-_]', '') or 'sqlserver'
  db = ({ mssql = 'sqlserver', mariadb = 'mysql', postgres = 'postgresql' })[db] or db
  return QUERIES[db] and db or nil
end

---@type table<string, table> key -> EnhanceCatalog, or { state = "loading" | "failed" }
local catalogs = {}
---@type table<string, table> key -> runner owning that catalog's fetch
local runners = {}

local function new_runner() return require('enhance.helper_runner').new() end

---One catalog per connection and database
---@param connection table
---@return string
local function key_of(connection)
  return table.concat({ connection.name or '', connection.server or connection.host or '',
    tostring(connection.port or ''), connection.database or '' }, '\0')
end

---@param value any
---@return string?
local function text(value)
  return value ~= vim.NIL and value ~= nil and tostring(value) or nil
end

---@param data_type string
---@param length string?
---@return string
local function type_label(data_type, length)
  local n = tonumber(length)
  if not n then return data_type end
  return ('%s(%s)'):format(data_type, n < 0 and 'max' or tostring(n))
end

---Build the catalog from the five result sets (tables, columns, primary keys, foreign keys, routines)
---@param sets table[]
---@param db string
---@param connection table
---@return EnhanceCatalog
local function build(sets, db, connection)
  local cat = {
    state = 'ready', tables = {}, by_key = {}, schemas = {}, routines = {}, truncated = false,
    default_schema = db == 'sqlserver' and 'dbo' or db == 'postgresql' and 'public' or (connection.database or ''),
  }
  local function find(schema, name)
    return cat.by_key[(schema .. '.' .. name):lower()]
  end
  for _, row in ipairs(sets[1] and sets[1].rows or {}) do
    local schema, name = text(row[1]), text(row[2])
    if schema and name then
      local t = { schema = schema, name = name, columns = {},
        kind = (text(row[3]) or ''):upper():find('VIEW', 1, true) and 'view' or 'table' }
      cat.tables[#cat.tables + 1] = t
      cat.by_key[(schema .. '.' .. name):lower()] = t
      -- the bare name finds the default schema's table first, else the first one with that name
      local bare = name:lower()
      if not cat.by_key[bare] or schema == cat.default_schema then cat.by_key[bare] = t end
      cat.schemas[schema] = cat.schemas[schema] or {}
      table.insert(cat.schemas[schema], t)
    end
  end
  local column_rows = sets[2] and sets[2].rows or {}
  cat.truncated = #column_rows >= COLUMN_LIMIT
  for _, row in ipairs(column_rows) do
    local t = find(text(row[1]) or '', text(row[2]) or '')
    local name = text(row[3])
    if t and name then
      t.columns[#t.columns + 1] = { name = name, type = type_label(text(row[4]) or '?', text(row[5])),
        nullable = (text(row[6]) or ''):upper() == 'YES', pk = false }
    end
  end
  local function column(schema, tbl, name)
    local t = find(schema or '', tbl or '')
    for _, c in ipairs(t and t.columns or {}) do
      if c.name == name then return c end
    end
  end
  for _, row in ipairs(sets[3] and sets[3].rows or {}) do
    local c = column(text(row[1]), text(row[2]), text(row[3]))
    if c then c.pk = true end
  end
  for _, row in ipairs(sets[4] and sets[4].rows or {}) do
    local c = column(text(row[1]), text(row[2]), text(row[3]))
    if c then c.fk = { schema = text(row[4]) or '', table = text(row[5]) or '', column = text(row[6]) or '' } end
  end
  for _, row in ipairs(sets[5] and sets[5].rows or {}) do
    local schema, name = text(row[1]), text(row[2])
    if schema and name then
      cat.routines[#cat.routines + 1] = { schema = schema, name = name,
        kind = (text(row[3]) or ''):upper() == 'FUNCTION' and 'function' or 'procedure' }
    end
  end
  return cat
end

---Fetch (again) in the background
---@param connection table
function M.refresh(connection)
  local db = engine(connection)
  if not db then return end
  local key = key_of(connection)
  local previous = catalogs[key]
  -- keep serving the old catalog while the new one loads
  if not (previous and previous.state == 'ready') then catalogs[key] = { state = 'loading' } end
  runners[key] = runners[key] or M._new_runner()
  runners[key]:run(connection, QUERIES[db]:format(COLUMN_LIMIT), function(response, err)
    if err or not response or not response.ok then
      local first = response and response.errors and response.errors[1]
      if not (catalogs[key] and catalogs[key].state == 'ready') then
        catalogs[key] = { state = 'failed', error = err or (first and first.message) or 'catalog query failed' }
      end
      pcall(vim.api.nvim_exec_autocmds, 'User', { pattern = 'EnhanceCatalogReady', modeline = false,
        data = { connection = connection.name, failed = true } })
      return
    end
    local parsed = response.parsed_result
    catalogs[key] = build(parsed.multiple_results and parsed.result_sets or { parsed }, db, connection)
    pcall(vim.api.nvim_exec_autocmds, 'User', { pattern = 'EnhanceCatalogReady', modeline = false,
      data = { connection = connection.name } })
  end)
end

---Whether a script changes what the catalog holds: CREATE / ALTER / DROP (also CREATE OR ALTER / REPLACE) of
---a table, view, procedure, function or schema, or sp_rename. Comments are ignored.
---@param query string
---@return boolean
function M.changes_schema(query)
  local text = ' ' .. query:gsub('%-%-[^\n]*', ' '):gsub('/%*.-%*/', ' '):upper():gsub('%s+', ' ') .. ' '
  if text:find('SP_RENAME', 1, true) then return true end
  for _, verb in ipairs({ 'CREATE', 'ALTER', 'DROP' }) do
    for _, object in ipairs({ 'TABLE', 'VIEW', 'PROCEDURE', 'PROC', 'FUNCTION', 'SCHEMA' }) do
      for _, middle in ipairs({ ' ', ' OR ALTER ', ' OR REPLACE ', ' TEMPORARY ', ' TEMP ' }) do
        if text:find('[^%w_]' .. verb .. middle .. object .. '[^%w_]') then return true end
      end
    end
  end
  return false
end

---Whether enhance.catalog can read this connection's database (SQL Server, MySQL, PostgreSQL)
---@param connection table
---@return boolean
function M.supports(connection)
  return engine(connection) ~= nil
end

---The connection's catalog: fetched on first use (nil until the first fetch is done; never blocks)
---@param connection table?
---@return EnhanceCatalog?
function M.get(connection)
  if not connection or not engine(connection) then return nil end
  local key = key_of(connection)
  if not catalogs[key] then M.refresh(connection) end
  local cat = catalogs[key]
  return cat and cat.state == 'ready' and cat or nil
end

---Why the connection's catalog couldn't be loaded (nil unless its last fetch failed)
---@param connection table
---@return string?
function M.error(connection)
  local cat = catalogs[key_of(connection)]
  return cat and cat.state == 'failed' and cat.error or nil
end

---Find a table by name, "schema.name", or with [brackets] / "quotes" / `backticks`
---@param cat EnhanceCatalog
---@param name string
---@return EnhanceCatalogTable?
function M.find_table(cat, name)
  local clean = name:gsub('[%[%]"`]', ''):lower()
  return cat.by_key[clean]
end

M._new_runner = new_runner
M._build = build
M._queries = QUERIES
---Forget every catalog (tests)
function M._reset() catalogs, runners = {}, {} end

return M
