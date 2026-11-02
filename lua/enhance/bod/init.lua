-- enhance.bod: SQL completion from the connected database's catalog (enhance.catalog) and the script.
-- Suggestions fit where the cursor is:
--   after FROM / JOIN / UPDATE / INTO   tables and views first
--   after EXEC / CALL                   procedures first
--   SELECT, WHERE, ON, BY, SET …        the columns of the tables in this statement (types and keys shown)
--   x.                                  a schema's tables, or a table's or alias's columns (nothing else)
-- SQL keywords come last, never after a dot. Every item is labelled [EB].

local M = {}

local catalog = require('enhance.catalog')

local KIND = vim.lsp.protocol.CompletionItemKind
local LABEL = { description = '[EB]' }

-- score_offset per group: what fits the context first, keywords last
local RANK = { first = 8, second = 4, third = 0, keyword = -8 }

local KEYWORDS = require('enhance.bod.keywords')
local RESERVED = {}
for _, word in ipairs(KEYWORDS) do RESERVED[word] = true end

-- the keyword that decides what comes next
local CLAUSES = {
  FROM = 'table', JOIN = 'table', UPDATE = 'table', INTO = 'table', TABLE = 'table',
  EXEC = 'routine', EXECUTE = 'routine', CALL = 'routine',
  SELECT = 'column', WHERE = 'column', ON = 'column', AND = 'column', OR = 'column', BY = 'column',
  SET = 'column', HAVING = 'column', VALUES = 'column', WHEN = 'column', THEN = 'column', ELSE = 'column',
  CASE = 'column', NOT = 'column', IN = 'column', TOP = 'column', DISTINCT = 'column',
}
-- words that can't be an alias ("FROM Orders WHERE" has no alias)
local NOT_ALIAS = {
  WHERE = true, ON = true, JOIN = true, INNER = true, LEFT = true, RIGHT = true, FULL = true, OUTER = true,
  CROSS = true, GROUP = true, ORDER = true, HAVING = true, SET = true, UNION = true, EXCEPT = true,
  INTERSECT = true, WITH = true, OUTPUT = true, VALUES = true, SELECT = true, LIMIT = true, OFFSET = true,
  USING = true, NATURAL = true, APPLY = true, PIVOT = true, UNPIVOT = true, OPTION = true, FOR = true, AS = true,
}

---The database type for quoting: sqlserver [x], mysql `x`, postgresql "x"
---@param connection table
---@return string
local function dialect(connection)
  local t = (connection.type or ''):lower()
  if t:find('mysql') or t:find('maria') then return 'mysql' end
  if t:find('postgres') then return 'postgresql' end
  return 'sqlserver'
end

---@param name string
---@param db string
---@return string
local function quote(name, db)
  if name:match('^[%a_][%w_]*$') and not RESERVED[name:upper()] then return name end
  if db == 'mysql' then return '`' .. name:gsub('`', '``') .. '`' end
  if db == 'postgresql' then return '"' .. name:gsub('"', '""') .. '"' end
  return '[' .. name:gsub('%]', ']]') .. ']'
end

---Remove the quotes around an identifier part
---@param part string
---@return string
local function unquote(part)
  return (part:gsub('^%[(.*)%]$', '%1'):gsub('^"(.*)"$', '%1'):gsub('^`(.*)`$', '%1'))
end

---Tokens of SQL text: identifiers (dotted and quoted kept whole), words, punctuation; comments and strings
---dropped
---@param text string
---@return string[]
local function tokens(text)
  local out, i, n = {}, 1, #text
  while i <= n do
    local c = text:sub(i, i)
    if text:sub(i, i + 1) == '--' then
      i = (text:find('\n', i, true) or n) + 1
    elseif text:sub(i, i + 1) == '/*' then
      i = (select(2, text:find('*/', i + 2, true)) or n) + 1
    elseif c == "'" then
      local j = i + 1
      while j <= n do
        if text:sub(j, j) == "'" then
          if text:sub(j + 1, j + 1) == "'" then j = j + 2 else break end
        else j = j + 1 end
      end
      i = j + 1
    elseif c:match('[%w_@#%[%"`]') then
      -- an identifier, possibly dotted, with [quoted] "quoted" `quoted` parts
      local j = i
      while j <= n do
        local d = text:sub(j, j)
        if d == '[' then j = (text:find(']', j, true) or n) + 1
        elseif d == '"' then j = (text:find('"', j + 1, true) or n) + 1
        elseif d == '`' then j = (text:find('`', j + 1, true) or n) + 1
        elseif d:match('[%w_@#$]') then j = j + 1
        else break end
        if text:sub(j, j) == '.' and text:sub(j + 1, j + 1):match('[%w_@#%[%"`]') then j = j + 1 end
      end
      out[#out + 1] = text:sub(i, j - 1)
      i = j
    elseif c:match('%s') then
      i = i + 1
    else
      out[#out + 1] = c
      i = i + 1
    end
  end
  return out
end

---The statement around the cursor: from the last ";" or GO line before it to the next one after it
---@param lines string[] The buffer
---@param row integer 1-based cursor row
---@param col integer 0-based cursor column
---@return string before Statement text before the cursor
---@return string whole The whole statement
local function statement(lines, row, col)
  local first, last = math.max(1, row - 300), math.min(#lines, row + 300)
  local before = { lines[row]:sub(1, col) }
  for r = row - 1, first, -1 do
    local line = lines[r]
    if line:match('^%s*[Gg][Oo]%s*$') then break end
    table.insert(before, 1, line)
  end
  local after = { lines[row]:sub(col + 1) }
  for r = row + 1, last do
    local line = lines[r]
    if line:match('^%s*[Gg][Oo]%s*$') then break end
    after[#after + 1] = line
  end
  local b = table.concat(before, '\n')
  b = b:match('.*;(.-)$') or b
  local a = table.concat(after, '\n')
  a = a:match('^(.-);') or a
  return b, b .. a
end

---Tables a statement uses, with their aliases: FROM a x, b AS y JOIN c ON … UPDATE d … INTO e
---@param toks string[]
---@return { name: string, alias: string? }[]
local function statement_tables(toks)
  local out, i = {}, 1
  while i <= #toks do
    local word = toks[i]:upper()
    if word == 'FROM' or word == 'JOIN' or word == 'UPDATE' or word == 'INTO' or word == 'APPLY' then
      local j = i + 1
      while true do
        local name = toks[j]
        if not name or name == '(' or not name:match('^[%w_@#%[%"`]') or CLAUSES[name:upper()] then break end
        local entry = { name = name }
        j = j + 1
        if toks[j] and toks[j]:upper() == 'AS' then j = j + 1 end
        local alias = toks[j]
        if alias and alias:match('^[%a_%[%"`][%w_%]%"`]*$') and not NOT_ALIAS[alias:upper()]
          and not CLAUSES[alias:upper()] then
          entry.alias = unquote(alias)
          j = j + 1
        end
        out[#out + 1] = entry
        if toks[j] ~= ',' then break end -- "FROM a x, b y": another table
        j = j + 1
      end
      i = j -- the next keyword (JOIN, WHERE …) is read by the outer loop
    else
      i = i + 1
    end
  end
  return out
end

---What the cursor is in: the last clause keyword before it
---@param toks string[]
---@return string context 'table'|'routine'|'column'|'start'
local function context(toks)
  for i = #toks, 1, -1 do
    local word = toks[i]:upper()
    if CLAUSES[word] then return CLAUSES[word] end -- "FROM a, b" is still FROM's table list
  end
  return 'start'
end

---@param c EnhanceCatalogColumn
---@return string
local function column_detail(c)
  local parts = { c.type, c.nullable and 'null' or 'not null' }
  if c.pk then parts[#parts + 1] = 'PK' end
  if c.fk then parts[#parts + 1] = ('FK → %s.%s.%s'):format(c.fk.schema, c.fk.table, c.fk.column) end
  return table.concat(parts, ' · ')
end

---@param t EnhanceCatalogTable
---@param db string
---@param rank integer
---@param qualified boolean? Insert schema.name (the table isn't in the default schema)
local function table_item(t, db, rank, qualified)
  return {
    label = t.name, insertText = qualified and (quote(t.schema, db) .. '.' .. quote(t.name, db)) or quote(t.name, db),
    kind = t.kind == 'view' and KIND.Interface or KIND.Class, labelDetails = LABEL, score_offset = rank,
    detail = ('%s %s.%s · %d columns'):format(t.kind, t.schema, t.name, #t.columns),
  }
end

---@param c EnhanceCatalogColumn
---@param t EnhanceCatalogTable
---@param db string
---@param rank integer
local function column_item(c, t, db, rank)
  return {
    label = c.name, insertText = quote(c.name, db), kind = KIND.Field, labelDetails = LABEL, score_offset = rank,
    detail = column_detail(c), documentation = ('%s.%s.%s\n%s'):format(t.schema, t.name, c.name, column_detail(c)),
  }
end

---Completion items for the cursor position
---@param connection table
---@param lines string[] The buffer
---@param row integer 1-based
---@param col integer 0-based (bytes before the cursor)
---@return table[]? items nil while the catalog is still loading
function M.items(connection, lines, row, col)
  local cat = catalog.get(connection)
  if not cat then return nil end
  local db = dialect(connection)
  local before, whole = statement(lines, row, col)
  local stmt_tables = statement_tables(tokens(whole))
  local items = {}
  local function add(item) items[#items + 1] = item end

  ---The table a name or alias refers to in this statement
  local function resolve(name)
    local clean = unquote(name):lower()
    for _, entry in ipairs(stmt_tables) do
      if entry.alias and entry.alias:lower() == clean then return catalog.find_table(cat, entry.name) end
    end
    return catalog.find_table(cat, name)
  end

  -- after "x." (or "schema.table."): only a schema's tables or a table's columns
  local qualifier = (lines[row]:sub(1, col)):match('([%w_@#%[%]"`%.]-)%.[%w_%[%]"`]*$')
  if qualifier and qualifier ~= '' then
    local schema_tables = cat.schemas[unquote(qualifier)]
    if not schema_tables then
      for schema, list in pairs(cat.schemas) do
        if schema:lower() == unquote(qualifier):lower() then schema_tables = list end
      end
    end
    if schema_tables then
      for _, t in ipairs(schema_tables) do add(table_item(t, db, RANK.first)) end
    else
      local t = resolve(qualifier)
      for _, c in ipairs(t and t.columns or {}) do add(column_item(c, t, db, RANK.first)) end
    end
    return items
  end

  local where = context(tokens(before))
  local default = cat.default_schema
  local function add_tables(rank)
    for _, t in ipairs(cat.tables) do add(table_item(t, db, rank, t.schema ~= default)) end
    for schema in pairs(cat.schemas) do
      add({ label = schema, insertText = quote(schema, db), kind = KIND.Folder, labelDetails = LABEL,
        score_offset = rank - 1, detail = 'schema' })
    end
  end
  local function add_routines(rank, only)
    for _, r in ipairs(cat.routines) do
      if not only or r.kind == only then
        add({ label = r.name, insertText = (r.schema ~= default and quote(r.schema, db) .. '.' or '') .. quote(r.name, db),
          kind = r.kind == 'function' and KIND.Function or KIND.Method, labelDetails = LABEL, score_offset = rank,
          detail = ('%s %s.%s'):format(r.kind, r.schema, r.name) })
      end
    end
  end

  if where == 'table' then
    add_tables(RANK.first)
  elseif where == 'routine' then
    add_routines(RANK.first, 'procedure')
    add_routines(RANK.third, 'function')
  else
    -- the columns of this statement's tables, then its aliases, then everything else
    local seen = {}
    for _, entry in ipairs(stmt_tables) do
      local t = catalog.find_table(cat, entry.name)
      if t and not seen[t] then
        seen[t] = true
        for _, c in ipairs(t.columns) do add(column_item(c, t, db, RANK.first)) end
      end
      if entry.alias and t then
        add({ label = entry.alias, insertText = entry.alias, kind = KIND.Variable, labelDetails = LABEL,
          score_offset = RANK.second, detail = ('alias for %s.%s'):format(t.schema, t.name) })
      end
    end
    add_tables(RANK.third)
    add_routines(RANK.third, 'function')
  end

  for _, word in ipairs(KEYWORDS) do
    add({ label = word, insertText = word, kind = KIND.Keyword, labelDetails = LABEL, score_offset = RANK.keyword })
  end
  return items
end

---The connection of a buffer Enhance opened or attached
---@param bufnr integer
---@return table?
function M.connection(bufnr)
  local conn = vim.b[bufnr].enhance_connection
  local name = vim.b[bufnr].enhance_attached or (type(conn) == 'table' and conn.name)
  if name then
    local ok, full = pcall(require('enhance.connections').get_connection, name)
    if ok and full then return full end
  end
  return type(conn) == 'table' and conn or nil
end

---Omnifunc (<C-x><C-o>) for completion without blink
---@param findstart integer
---@param base string
---@return integer|table
function M.omnifunc(findstart, base)
  local line, col = vim.api.nvim_get_current_line(), vim.fn.col('.') - 1
  if findstart == 1 then
    local start = line:sub(1, col):find('[%w_@#%[%"`]*$')
    return start - 1
  end
  local bufnr = vim.api.nvim_get_current_buf()
  local connection = M.connection(bufnr)
  if not connection then return {} end
  local row = vim.fn.line('.')
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  lines[row] = line:sub(1, col) .. base .. line:sub(col + 1)
  local items = M.items(connection, lines, row, col + #base) or {}
  local letters = { [KIND.Class] = 'T', [KIND.Interface] = 'V', [KIND.Field] = 'C', [KIND.Variable] = 'A',
    [KIND.Folder] = 'S', [KIND.Function] = 'F', [KIND.Method] = 'P', [KIND.Keyword] = 'K' }
  table.sort(items, function(a, b) return a.score_offset > b.score_offset end)
  local out, prefix = {}, base:lower()
  for _, item in ipairs(items) do
    if item.label:lower():sub(1, #prefix) == prefix then
      out[#out + 1] = { word = item.insertText, abbr = item.label, menu = '[EB]', kind = letters[item.kind] or '',
        info = item.documentation or item.detail or '' }
    end
  end
  return out
end

local registered = false

---Add the [EB] source to blink.cmp for SQL buffers (once; it only switches on in Enhance's buffers).
---Without blink, the omnifunc still works.
---@return boolean registered
function M.register()
  if registered then return true end
  local ok, blink = pcall(require, 'blink.cmp')
  if not ok or type(blink.add_source_provider) ~= 'function' then return false end
  registered = pcall(blink.add_source_provider, 'enhance.bod', { name = 'EB', module = 'enhance.bod.blink' })
  if registered then
    for _, ft in ipairs({ 'sql', 'mysql', 'plsql' }) do pcall(blink.add_filetype_source, ft, 'enhance.bod') end
  end
  return registered
end

M._tokens = tokens
M._statement = statement
M._statement_tables = statement_tables
M._context = context
M._quote = quote

return M
