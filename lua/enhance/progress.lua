-- "Running on <connection>… 1.2s" in the window bar of the buffer a query runs from, until its results
-- (or error) are shown. Replaces the "Executing … query" notifications.

local M = {}

---@type table<integer, { timer: uv.uv_timer_t, wins: table<integer, string>, start: integer, label: string }>
local active = {}

local LIMIT_S = 300 -- never show it longer than the slowest query timeout

---@param s string
---@return string
local function escape(s)
  return (tostring(s):gsub('%%', '%%%%'))
end

---@param win integer
---@param value string
local function set_winbar(win, value)
  if vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_set_option_value, 'winbar', value, { scope = 'local', win = win })
  end
end

---Start showing the indicator for a query running from `bufnr`
---@param bufnr integer?
---@param connection_name string
function M.start(bufnr, connection_name)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then return end
  M.stop(bufnr)
  local state = { start = vim.uv.hrtime(), wins = {}, label = 'Running' }
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do
    state.wins[win] = vim.api.nvim_get_option_value('winbar', { scope = 'local', win = win })
  end
  if vim.tbl_isempty(state.wins) then return end
  local name = escape(connection_name or '')
  local function draw()
    local seconds = (vim.uv.hrtime() - state.start) / 1e9
    if seconds > LIMIT_S then return M.stop(bufnr) end
    local text = ('%%#EnhanceStatusLabel# %s %%#EnhanceStatusSeparator#on %%#EnhanceStatusConnection#%s'
      .. '%%#EnhanceStatusSeparator# … %%#EnhanceStatusTimestamp#%.1fs'):format(state.label, name, seconds)
    for win in pairs(state.wins) do set_winbar(win, text) end
  end
  draw()
  state.timer = vim.uv.new_timer()
  state.timer:start(100, 100, vim.schedule_wrap(function()
    if active[bufnr] == state then draw() end
  end))
  active[bufnr] = state
end

---Stop the indicator for `bufnr` and put back each window's own bar
---@param bufnr integer?
function M.stop(bufnr)
  local state = bufnr and active[bufnr]
  if not state then return end
  active[bufnr] = nil
  state.timer:stop()
  state.timer:close()
  for win, previous in pairs(state.wins) do set_winbar(win, previous) end
end

---The query from `bufnr` is being cancelled: "Cancelling on <connection>…" until its results window says so
---@param bufnr integer?
function M.cancelling(bufnr)
  local state = bufnr and active[bufnr]
  if state then state.label = 'Cancelling' end
end

---@param bufnr integer
---@return boolean
function M.is_running(bufnr)
  return active[bufnr] ~= nil
end

return M
