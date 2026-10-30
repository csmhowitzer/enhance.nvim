-- T-SQL colours for SQL Server query buffers. Treesitter's generic sql parser can't parse T-SQL
-- (DECLARE @var, TOP (n), [names], WITH (NOLOCK), GO, #temp, OUTPUT, EXEC...), so its highlighting
-- breaks; SQL Server buffers get syntax/enhance_tsql.vim instead. Other engines keep treesitter.

local M = {}

local SQL_SERVER = { sqlserver = true, mssql = true }

---The connection type of an Enhance query buffer or an attached buffer (e.g. a scratch-manager DB pad)
---@param buf integer
---@return string? normalised type
local function connection_type(buf)
  local conn = vim.b[buf].enhance_connection
  if not conn and vim.b[buf].enhance_attached then
    conn = require('enhance.connections').get_connection(vim.b[buf].enhance_attached)
  end
  return conn and type(conn.type) == 'string' and conn.type:lower():gsub('[%s%-_]', '') or nil
end

---Should this buffer get the T-SQL syntax? Buffers tied to a connection follow its engine; others
---only with syntax.all_sql_files.
---@param buf integer
---@param opts table the syntax config
---@return boolean
function M.wants_tsql(buf, opts)
  local db_type = connection_type(buf)
  if db_type then return SQL_SERVER[db_type] == true end
  return opts.all_sql_files == true
end

---Switch a SQL buffer to the T-SQL syntax when it should have it (idempotent)
---@param buf integer
function M.apply(buf)
  if not vim.api.nvim_buf_is_valid(buf) or vim.bo[buf].filetype ~= 'sql' then return end
  local config = require('enhance').config
  local opts = config and config.syntax or {}
  if opts.tsql == false or vim.b[buf].enhance_tsql or not M.wants_tsql(buf, opts) then return end
  pcall(vim.treesitter.stop, buf)
  vim.bo[buf].syntax = 'enhance_tsql'
  vim.b[buf].enhance_tsql = true
end

function M.setup()
  local group = vim.api.nvim_create_augroup('EnhanceSyntax', { clear = true })
  -- FileType for new buffers; BufWinEnter because Enhance sets a buffer's connection after creating it.
  -- Scheduled so it runs after the treesitter FileType handler it replaces.
  vim.api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
    group = group,
    callback = function(ev)
      if vim.bo[ev.buf].filetype ~= 'sql' then return end
      vim.schedule(function() M.apply(ev.buf) end)
    end,
  })
end

return M
