-- enhance.nvim - Query buffer management
-- Handles SQL query buffers and execution

local M = {}

---Find existing query buffer by name
---@param buf_name string Buffer name to search for
---@return integer|nil bufnr Buffer number if found, nil otherwise
local function find_buffer_by_name(buf_name)
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) then
      local name = vim.api.nvim_buf_get_name(buf)
      if name == buf_name then
        return buf
      end
    end
  end
  return nil
end

---Create a new query buffer for a connection (or reuse existing one)
---@param connection table Database connection
---@return integer bufnr Buffer number
function M.create_query_buffer(connection)
  local buf_name = string.format("[enhance] %s", connection.name)

  -- Check if buffer already exists
  local existing_buf = find_buffer_by_name(buf_name)
  if existing_buf then
    require('enhance.completion').setup(existing_buf, connection)
    -- Buffer exists, find or create window for it
    -- Move to rightmost window (away from explorer)
    vim.cmd('wincmd l')

    -- If we're still in the explorer, create a vsplit
    local current_buf = vim.api.nvim_get_current_buf()
    if vim.bo[current_buf].filetype == 'enhance-explorer' then
      vim.cmd('vsplit')
    end

    vim.api.nvim_win_set_buf(0, existing_buf)
    return existing_buf
  end

  -- Create new buffer
  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].filetype = 'sql'
  vim.bo[buf].buftype = 'nofile'

  -- Store connection info in buffer variable
  require("enhance.connections").set_buffer(buf, connection)

  -- Set buffer name
  local ok, err = pcall(vim.api.nvim_buf_set_name, buf, buf_name)
  if not ok then
    vim.notify("Failed to set buffer name: " .. tostring(err), vim.log.levels.ERROR)
    return buf
  end

  -- Set keymaps
  M.setup_keymaps(buf)

  -- Open in right side (vsplit from explorer)
  -- Move to rightmost window first
  vim.cmd('wincmd l')

  -- If we're still in the explorer, create a vsplit
  local current_buf = vim.api.nvim_get_current_buf()
  if vim.bo[current_buf].filetype == 'enhance-explorer' then
    vim.cmd('vsplit')
  end

  vim.api.nvim_win_set_buf(0, buf)
  
  -- Add helpful header comment
  local header = {
    "-- Query buffer for: " .. connection.name,
    "-- Press <F5> to execute query",
    "-- Press :w to save query (TODO)",
    "",
    "", -- Empty line for cursor positioning
  }
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, header)

  -- Move cursor to last line (empty line after header)
  vim.api.nvim_win_set_cursor(0, {#header, 0})
  
  return buf
end

---Setup keymaps for query buffer
---@param bufnr integer Buffer number
function M.setup_keymaps(bufnr)
  local config = require("enhance").get_config()

  -- your line-number settings and an always-there top bar in every window showing it
  require('enhance.query_window').attach(bufnr)

  require('enhance.completion').setup(bufnr, require('enhance.connections').for_buffer(bufnr))

  -- Execute query keymap
  vim.keymap.set('n', config.keymaps.execute_query, function()
    M.execute_current_query(bufnr)
  end, { buffer = bufnr, desc = "Execute SQL query" })

  -- Visual mode execution: the selection is read while still in visual mode (a block's "$" is only known
  -- there), then visual mode ends and the text runs
  vim.keymap.set('x', config.keymaps.execute_query, function()
    local lines = M.selected_lines()
    vim.api.nvim_feedkeys(vim.keycode('<Esc>'), 'nx', false)
    M.execute_visual_selection(bufnr, lines)
  end, { buffer = bufnr, desc = "Execute selected SQL" })

  -- Format the query (or the selected lines), and automatically on save / run / leave when configured
  local format_key = require("enhance").prefixed("f")
  if format_key then
    vim.keymap.set('n', format_key, function()
      require('enhance.format').buffer(bufnr)
    end, { buffer = bufnr, desc = "Format the query" })
    vim.keymap.set('x', format_key, function()
      local a, b = vim.fn.line("v"), vim.fn.line(".")
      vim.api.nvim_feedkeys(vim.keycode('<Esc>'), 'nx', false)
      require('enhance.format').buffer(bufnr, math.min(a, b), math.max(a, b))
    end, { buffer = bufnr, desc = "Format the selected lines" })
  end
  M.setup_format_triggers(bufnr)

  vim.keymap.set('n', '<C-c>', function()
    require('enhance.executor').cancel_query(bufnr)
  end, { buffer = bufnr, desc = "Cancel the running query" })

  -- Delete current file (asks first)
  local delete_key = require("enhance").prefixed("d")
  if delete_key then
    vim.keymap.set('n', delete_key, function()
      require("enhance").confirm_delete_file()
    end, { buffer = bufnr, desc = "Delete query file (asks first)" })
  end
end

---Is automatic formatting on for this trigger in this buffer? Never for temporary (throwaway) query files.
---@param bufnr integer
---@param trigger "save"|"run"|"leave"
---@return boolean
function M.formats_on(bufnr, trigger)
  local config = require("enhance").get_config()
  local on = config and config.format and config.format.on or {}
  if not vim.tbl_contains(on, trigger) then return false end
  return not require('enhance.format').is_throwaway(vim.api.nvim_buf_get_name(bufnr))
end

---Format before saving / when leaving the buffer, if configured (set once per buffer)
---@param bufnr integer
function M.setup_format_triggers(bufnr)
  local group = vim.api.nvim_create_augroup('EnhanceFormat' .. bufnr, { clear = true })
  vim.api.nvim_create_autocmd('BufWritePre', {
    group = group, buffer = bufnr,
    callback = function()
      if M.formats_on(bufnr, 'save') then require('enhance.format').buffer(bufnr) end
    end,
  })
  vim.api.nvim_create_autocmd('BufLeave', {
    group = group, buffer = bufnr,
    callback = function()
      if M.formats_on(bufnr, 'leave') and vim.bo[bufnr].modifiable then require('enhance.format').buffer(bufnr) end
    end,
  })
end

---Execute the entire buffer content
---@param bufnr integer Buffer number
function M.execute_current_query(bufnr)
  local connection = require('enhance.connections').for_buffer(bufnr)

  if not connection then
    -- Show notification and helpful message in results window
    vim.notify("No database connection established", vim.log.levels.WARN)
    local results = require("enhance.results")
    results.display_message({
      "No database connection established",
      "",
      "To execute queries, you need to:",
      "1. Open the explorer with " .. (require("enhance").prefixed("e") or ":EnhanceStart"),
      "2. Press <CR> on a connection to test/connect",
      "3. Click 'New Query' or use " .. (require("enhance").prefixed("q") or ":EnhanceQuery"),
      "",
      "Or click a table sub-item (List, Columns, etc.) to auto-execute a query.",
    })
    return
  end

  if M.formats_on(bufnr, 'run') then require('enhance.format').buffer(bufnr) end

  -- Get all buffer lines
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local query = table.concat(lines, "\n")

  -- Check emptiness without rewriting SQL literals, comments, or whitespace.
  if vim.trim(query) == "" then
    vim.notify("No query to execute", vim.log.levels.WARN)
    return
  end

  -- Execute query (pass buffer number for result association)
  require("enhance.executor").execute(connection, query, bufnr)
end

---The visual selection's text, read while still in visual mode: by character, by line, or a block (Ctrl-V,
---e.g. to leave out the "-- " of commented-out statements; with "$" every line to its end)
---@return string[]
function M.selected_lines()
  local mode = vim.fn.mode()
  local from, to = vim.fn.getpos("v"), vim.fn.getpos(".")
  if mode == "\22" and vim.fn.winsaveview().curswant == vim.v.maxcol then
    -- block to "$": each line from the block's left column to its end (getregion would stop every line at
    -- the column of the line the cursor is on)
    local left = math.min(vim.fn.virtcol({ from[2], from[3] }), vim.fn.virtcol({ to[2], to[3] }))
    local lines = {}
    for l = math.min(from[2], to[2]), math.max(from[2], to[2]) do
      local line = vim.fn.getline(l)
      local col = vim.fn.virtcol2col(0, l, left)
      lines[#lines + 1] = (col > 0 and vim.fn.strdisplaywidth(line) >= left) and line:sub(col) or ""
    end
    return lines
  end
  local kind = (mode == "v" or mode == "V" or mode == "\22") and mode or "v"
  return vim.fn.getregion(from, to, { type = kind })
end

---Execute visual selection
---@param bufnr integer Buffer number
---@param lines string[]? The selected text (selected_lines); default: the last selection, from its marks
function M.execute_visual_selection(bufnr, lines)
  local connection = require('enhance.connections').for_buffer(bufnr)
  if not connection then
    -- Show notification and helpful message in results window
    vim.notify("No database connection established", vim.log.levels.WARN)
    local results = require("enhance.results")
    results.display_message({
      "No database connection established",
      "",
      "To execute queries, you need to:",
      "1. Open the explorer with " .. (require("enhance").prefixed("e") or ":EnhanceStart"),
      "2. Press <CR> on a connection to test/connect",
      "3. Click 'New Query' or use " .. (require("enhance").prefixed("q") or ":EnhanceQuery"),
      "",
      "Or click a table sub-item (List, Columns, etc.) to auto-execute a query.",
    })
    return
  end

  if not lines then
    local mode = vim.fn.visualmode()
    lines = vim.fn.getregion(vim.fn.getpos("'<"), vim.fn.getpos("'>"), { type = mode ~= "" and mode or "v" })
  end

  -- Safety check
  if not lines or #lines == 0 then
    vim.notify("No text selected", vim.log.levels.WARN)
    return
  end

  local query = table.concat(lines, "\n")

  if vim.trim(query) == "" then
    vim.notify("No query to execute", vim.log.levels.WARN)
    return
  end

  -- Execute query (pass buffer number for result association)
  require("enhance.executor").execute(connection, query, bufnr)
end

-- Expose for testing
M._setup_keymaps = M.setup_keymaps

return M
