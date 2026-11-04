-- enhance.nvim - Connection management
-- Handles database connections and connection browser

local M = {}

---@type table[]
local connections = {}

---@type table?
local current_connection = nil
local probe_revision, probe_process = 0, nil

local function cancel_probe()
  probe_revision = probe_revision + 1
  if probe_process then probe_process:kill(9); probe_process = nil end
end

---Setup connections from JSON file or array (for testing)
---@param connections_file_or_array string|table[]|nil Path to connections JSON file or array of connections
function M.setup(connections_file_or_array)
  -- Nothing configured: no connections (no made-up default one)
  if connections_file_or_array == nil or (type(connections_file_or_array) == "table" and #connections_file_or_array == 0) then
    connections = {}
    return
  end

  -- Handle direct connection array (for testing)
  if type(connections_file_or_array) == "table" then
    local valid, err = require('enhance.config').validate_storage_names(connections_file_or_array)
    if not valid then
      connections = {}
      vim.notify('Invalid connections: ' .. err, vim.log.levels.ERROR)
      return false
    end
    connections = connections_file_or_array
    return true
  end

  -- Load connections from file
  local config = require("enhance.config")
  local loaded_connections, err, skipped = config.load_connections(connections_file_or_array)
  if skipped then
    vim.notify("Enhance: skipped connections in " .. connections_file_or_array .. ":\n  "
      .. table.concat(skipped, "\n  "), vim.log.levels.WARN)
  end

  if err then
    vim.notify("Failed to load connections: " .. err, vim.log.levels.ERROR)
    connections = {}
    return
  end

  connections = loaded_connections

  if #connections == 0 then
    vim.notify("No connections found in " .. connections_file_or_array, vim.log.levels.WARN)
  end
end

---Get all connections
---@return table[] List of connections
function M.get_connections()
  return connections
end

---Get connection by name
---@param name string Connection name
---@return table? Connection or nil if not found
function M.get_connection(name)
  for _, conn in ipairs(connections) do
    if conn.name == name then
      return conn
    end
  end
  return nil
end

---Fields never copied into a buffer variable (anyone can read those with :let b:)
local SECRET = { password = true, url = true }

---Remember a buffer's connection: b:enhance_connection gets a copy without the password (or a URL that can
---hold one); for_buffer() returns the full connection
---@param bufnr integer
---@param conn table?
function M.set_buffer(bufnr, conn)
  if type(conn) ~= 'table' then
    vim.b[bufnr].enhance_connection = nil
    return
  end
  local public = {}
  for key, value in pairs(conn) do
    if not SECRET[key] then public[key] = value end
  end
  vim.b[bufnr].enhance_connection = public
end

---A buffer's full connection (password included), looked up by the name in b:enhance_connection
---@param bufnr integer
---@return table?
function M.for_buffer(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  local public = vim.b[bufnr].enhance_connection
  if type(public) ~= 'table' then return nil end
  return (public.name and M.get_connection(public.name)) or public
end

---Set current active connection
---@param conn table Connection to set as active
function M.set_current(conn)
  current_connection = conn
  local explorer = package.loaded["enhance.explorer"]
  if explorer and explorer.show_dashboard then
    explorer.show_dashboard(conn)
  end
end

---Get current active connection
---@return table? Current connection or nil
function M.get_current()
  return current_connection
end

---Disconnect from current connection
function M.disconnect()
  cancel_probe()
  if not current_connection then
    vim.notify("No active connection to disconnect", vim.log.levels.WARN)
    return
  end

  local conn_name = current_connection.name
  current_connection = nil

  -- Collapse the tree and redraw it. Not explorer.refresh(): that also drops every cache and kills
  -- running catalog lookups, and warns when the explorer is hidden
  local explorer = require("enhance.explorer")
  if explorer.is_initialized() then
    explorer.collapse_connection(conn_name)
    explorer.refresh_explorer()
  end
end

---Connect from the interactive connection browser without blocking the editor.
---@param conn table
---@param callback fun(success: boolean)?
---@param still_open fun(): boolean? Guard for a closed connection browser
function M.connect_async(conn, callback, still_open)
  if not conn then
    vim.notify('Invalid connection', vim.log.levels.ERROR)
    if callback then callback(false) end
    return
  end
  cancel_probe()
  local revision, previous = probe_revision, current_connection
  local finished = false
  local process = require('enhance.executor').test_connection_async(conn, function(success, error_msg)
    finished = true
    if revision ~= probe_revision or current_connection ~= previous
      or (still_open and not still_open()) then return end
    probe_process = nil
    if not success then
      vim.notify('Connection failed: ' .. (error_msg or 'Unknown error'), vim.log.levels.ERROR)
    else
      M.set_current(conn)
      -- redraw only: refresh() would kill the dashboard's catalog lookups set_current just started
      local explorer = require('enhance.explorer')
      if explorer.is_initialized() then explorer.refresh_explorer() end
    end
    if callback then callback(success) end
  end)
  if not finished then probe_process = process end
end

-- Expose for testing
M._connections = connections
M._disconnect = M.disconnect

return M
