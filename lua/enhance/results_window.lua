-- The results window only shows results. Swapping buffers in it (:b, a picker, a harpoon jump) never
-- replaces them: another results buffer shows there and brings its query to the editor window; any other
-- buffer opens in the editor window instead (its results follow if it has any), and the cursor goes with it.
-- Results follow the query: showing a query that has run brings its last results back.

local M = {}

local pairing = require('enhance.pairing')

local showing = false -- Enhance itself is changing the results window's buffer
local last -- the last results shown in the results window
local placeholder_buf -- "No results yet", shown when the window opens before anything has run

---@param buf integer
---@return boolean
local function is_results(buf)
  return vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].filetype == 'enhance-results'
end

---Put a results buffer in the results window (Enhance's own changes, which the guard lets through)
---@param win integer
---@param buf integer
function M.show(win, buf)
  showing = true
  local ok, err = pcall(vim.api.nvim_win_set_buf, win, buf)
  showing = false
  if not ok then error(err) end
  vim.w[win].enhance_results_buf = buf
  if buf ~= placeholder_buf then last = buf end
end

---The last results shown, if their buffer is still there
---@return integer?
function M.last_results()
  if last and is_results(last) then return last end
  return nil
end

---The one "No results yet" buffer
---@return integer
function M.placeholder()
  if not (placeholder_buf and vim.api.nvim_buf_is_valid(placeholder_buf)) then
    placeholder_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[placeholder_buf].filetype = 'enhance-results'
    vim.bo[placeholder_buf].bufhidden = 'hide'
    pcall(vim.api.nvim_buf_set_name, placeholder_buf, '[Enhance] Results')
    vim.api.nvim_buf_set_lines(placeholder_buf, 0, -1, false, { 'No results yet. Execute a query to see results here.' })
    vim.bo[placeholder_buf].modifiable = false
  end
  return placeholder_buf
end

---The window query buffers belong in: the workspace's editor window, else another ordinary window in the
---results window's tab, else a new one above the results
---@param results_win integer
---@return integer
local function editor_window(results_win)
  local explorer = require('enhance.explorer')
  local tab = vim.api.nvim_win_get_tabpage(results_win)
  local editor = explorer.get_query_editor_window()
  if editor and editor ~= results_win and vim.api.nvim_win_get_tabpage(editor) == tab then return editor end
  local drawer = explorer.get_explorer_window()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
    if win ~= results_win and win ~= drawer and vim.api.nvim_win_get_config(win).relative == ''
      and not is_results(vim.api.nvim_win_get_buf(win)) then
      return win
    end
  end
  return vim.api.nvim_win_call(results_win, function()
    vim.cmd('aboveleft split')
    return vim.api.nvim_get_current_win()
  end)
end

---A buffer entered the results window
---@param win integer
---@param buf integer
local function on_enter(win, buf)
  if showing then return end -- Enhance's own change (show records the buffer)
  if is_results(buf) then
    local previous = vim.w[win].enhance_results_buf
    vim.w[win].enhance_results_buf = buf
    if buf ~= placeholder_buf then last = buf end
    if previous == buf then return end
    -- swapped to other results: their query comes to the editor window
    vim.schedule(function()
      local query = pairing.query_for(buf)
      if not query or not vim.api.nvim_win_is_valid(win) then return end
      local editor = editor_window(win)
      if vim.api.nvim_win_get_buf(editor) ~= query then vim.api.nvim_win_set_buf(editor, query) end
    end)
    return
  end
  -- anything else goes to the editor window; the results window keeps (or gets) results
  local restore = vim.w[win].enhance_results_buf
  vim.schedule(function()
    if not vim.api.nvim_win_is_valid(win) or vim.api.nvim_win_get_buf(win) ~= buf then return end
    local editor = editor_window(win)
    vim.api.nvim_win_set_buf(editor, buf)
    local results = pairing.results_for(buf)
    if not results and restore and is_results(restore) then results = restore end
    if results then
      M.show(win, results)
    else
      pcall(vim.api.nvim_win_close, win, false) -- nothing left to show
    end
    vim.api.nvim_set_current_win(editor)
  end)
end

---A query buffer is shown (or focused) elsewhere: its last results take over the results window, if it's
---open in this tab. A query that hasn't run leaves the results that are there (their status line names
---their query); the window never opens by itself.
---@param results_win integer
---@param buf integer
local function follow(results_win, buf)
  if is_results(buf) or vim.api.nvim_win_get_config(0).relative ~= '' then return end -- floats: pads, pickers
  local results = pairing.results_for(buf)
  if not results or vim.api.nvim_win_get_buf(results_win) == results then return end
  if vim.api.nvim_win_get_tabpage(results_win) ~= vim.api.nvim_get_current_tabpage() then return end
  M.show(results_win, results)
end

local group = vim.api.nvim_create_augroup('EnhanceResultsWindow', { clear = true })
vim.api.nvim_create_autocmd('BufWinEnter', {
  group = group,
  callback = function(args)
    local results_win = require('enhance.explorer').get_results_window()
    if not (results_win and vim.api.nvim_win_is_valid(results_win)) then return end
    local win = vim.api.nvim_get_current_win()
    if win == results_win then
      on_enter(win, args.buf)
    else
      follow(results_win, args.buf)
    end
  end,
})
vim.api.nvim_create_autocmd('BufEnter', {
  group = group,
  callback = function(args)
    local results_win = require('enhance.explorer').get_results_window()
    if results_win and vim.api.nvim_win_is_valid(results_win) and vim.api.nvim_get_current_win() ~= results_win then
      follow(results_win, args.buf)
    end
  end,
})

return M
