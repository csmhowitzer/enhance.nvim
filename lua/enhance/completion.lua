-- Completion in Enhance's query buffers and attached buffers (DB pads): enhance.bod ([EB], the default:
-- the catalog comes through the helper, so the password never lands in a buffer variable or a command line),
-- or vim-dadbod-completion (completion = "dadbod"; SQL Server only, needs the password in b:db).
local M = {}

---Encode connection fields without changing their values for Dadbod's URL parser.
---@param value string
---@return string
local function encode(value)
  return tostring(value):gsub('([^%w%-._~])', function(char)
    return string.format('%%%02X', string.byte(char))
  end)
end

---Build the Dadbod SQL Server URL from an Enhance connection.
---@param connection ConnectionConfig
---@return string? url
function M.sqlserver_url(connection)
  if type(connection) ~= 'table' then return nil end
  local db_type = type(connection.type) == 'string'
    and connection.type:lower():gsub('[%s%-_]', '') or ''
  if db_type ~= 'sqlserver' and db_type ~= 'mssql' then return nil end

  local server = connection.server or connection.host
  if not server or not connection.database then return nil end
  local host, server_port = server:match('^([^,]+),(%d+)$')
  host = host or server
  local port = connection.port or server_port
  local url = 'sqlserver://' .. encode(host)
    .. (port and ':' .. tostring(port) or '') .. '/' .. encode(connection.database)
  local params = {}
  local user = connection.user or connection.username
  if user then
    params[#params + 1] = 'user=' .. encode(user)
    if connection.password then
      params[#params + 1] = 'password=' .. encode(connection.password)
    end
  end
  if connection.trust_server_certificate == true then -- one rule everywhere: check certificates unless told not to
    params[#params + 1] = 'TrustServerCertificate=true'
  end
  if #params > 0 then url = url .. ';' .. table.concat(params, ';') end
  return url
end

local BOD_OMNIFUNC = "v:lua.require'enhance.bod'.omnifunc"

---The completion option: 'bod' (default), 'dadbod' or false
---@return string|false
local function mode()
  local ok, enhance = pcall(require, 'enhance')
  local config = ok and type(enhance.get_config) == 'function' and enhance.get_config() or nil
  if type(config) ~= 'table' or config.completion == nil then return 'bod' end
  return config.completion
end

---Undo either kind of completion setup on a buffer
---@param bufnr integer
function M.clear(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  if vim.bo[bufnr].omnifunc == 'vim_dadbod_completion#omni' then vim.b[bufnr].db = nil end
  if vim.bo[bufnr].omnifunc == 'vim_dadbod_completion#omni' or vim.bo[bufnr].omnifunc == BOD_OMNIFUNC then
    vim.bo[bufnr].omnifunc = ''
  end
  vim.b[bufnr].enhance_bod = nil
end

---Enable database-aware completion on an Enhance SQL query buffer (or an attached one)
---@param bufnr integer
---@param connection ConnectionConfig?
function M.setup(bufnr, connection)
  if vim.bo[bufnr].filetype ~= 'sql' then return end
  local how = mode()
  M.clear(bufnr)
  if how == 'dadbod' then
    local url = M.sqlserver_url(connection)
    if not url then return end
    vim.b[bufnr].db = url
    vim.bo[bufnr].omnifunc = 'vim_dadbod_completion#omni'
    return
  end
  if how ~= 'bod' or type(connection) ~= 'table' or not require('enhance.catalog').supports(connection) then return end
  require('enhance.bod').register()
  vim.b[bufnr].enhance_bod = true
  vim.bo[bufnr].omnifunc = BOD_OMNIFUNC
  require('enhance.catalog').get(connection) -- start loading now, in the background
end

return M
