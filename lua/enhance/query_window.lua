-- Windows showing a query buffer:
--   * your own line-number settings (number, relativenumber, statuscolumn, signcolumn from your config), whatever
--     window the query lands in (a split of the results window or the dashboard's window would carry theirs)
--   * a top bar that's always there: the connection's name when idle, "Running on … 1.2s" while a query runs
--     (enhance.progress), so the text never jumps down a line when a query starts

local M = {}

local NUMBER_OPTIONS = { 'number', 'relativenumber', 'statuscolumn', 'signcolumn' }

---Your settings for those, recorded at setup() (after your options.lua). A window option's "global" value is
---per window in Neovim: a window split from the results window would report the results window's values.
---@type table<string, any>?
local defaults

---Record your number settings from the window setup() runs in
function M.remember_defaults()
  defaults = {}
  for _, option in ipairs(NUMBER_OPTIONS) do
    defaults[option] = vim.api.nvim_get_option_value(option, { scope = 'global' })
  end
end

---@param s string
---@return string
local function escape(s)
  return (tostring(s):gsub('%%', '%%%%'))
end

---The idle top bar: the connection, dimmed
---@param bufnr integer
---@return string
function M.idle_bar(bufnr)
  local conn = vim.b[bufnr].enhance_connection
  local name = type(conn) == 'table' and conn.name or vim.b[bufnr].enhance_attached or ''
  return '%#EnhanceStatusSeparator# 󰆼 ' .. escape(name)
end

---Give a window showing a query buffer your number settings and the query bar
---@param win integer
---@param bufnr integer
function M.apply(win, bufnr)
  if not (vim.api.nvim_win_is_valid(win) and vim.api.nvim_buf_is_valid(bufnr)) then return end
  if not defaults then M.remember_defaults() end
  for _, option in ipairs(NUMBER_OPTIONS) do
    if vim.wo[win][option] ~= defaults[option] then vim.wo[win][option] = defaults[option] end
  end
  if not require('enhance.progress').is_running(bufnr) then -- while running, progress owns the bar
    vim.api.nvim_set_option_value('winbar', M.idle_bar(bufnr), { scope = 'local', win = win })
  end
  vim.w[win].enhance_query_bar = true
end

local attached = {}

---Keep a query buffer's windows looking like query windows
---@param bufnr integer
function M.attach(bufnr)
  if attached[bufnr] then return end
  attached[bufnr] = true
  vim.api.nvim_create_autocmd('BufWinEnter', {
    buffer = bufnr,
    callback = function() M.apply(vim.api.nvim_get_current_win(), bufnr) end,
  })
  vim.api.nvim_create_autocmd('BufWipeout', {
    buffer = bufnr,
    once = true,
    callback = function() attached[bufnr] = nil end,
  })
  for _, win in ipairs(vim.fn.win_findbuf(bufnr)) do M.apply(win, bufnr) end
end

-- another buffer in a window that had the query bar: the bar goes
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = vim.api.nvim_create_augroup('EnhanceQueryWindow', { clear = true }),
  callback = function(args)
    local win = vim.api.nvim_get_current_win()
    if vim.w[win].enhance_query_bar and not attached[args.buf] then
      vim.w[win].enhance_query_bar = nil
      vim.api.nvim_set_option_value('winbar', '', { scope = 'local', win = win })
    end
  end,
})

M._attached = attached
return M
