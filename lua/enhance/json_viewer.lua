-- enhance.nvim - JSON Viewer
-- Floating window for viewing and navigating JSON fields

local M = {}
local result_state = require('enhance.result_state')
local json_utils = require("enhance.json_utils")

-- Persistent state
local state = {
  buf = nil,           -- Persistent buffer for JSON content
  win = nil,           -- Current floating window (if open)
  rows = nil,          -- All rows from parsed_result
  col_idx = nil,       -- Current column index
  row_idx = nil,       -- Current row index
  total_rows = nil,    -- Total number of rows
  json_columns = nil,  -- Map of column indices that contain JSON
  headers = nil,       -- Column headers for title display
  column_types = nil,  -- SQL result-column types (when available)
}

---Check if we're in a results buffer and get cell data
---@return boolean is_results_buffer
---@return string|nil cell_value
---@return number|nil row_idx (within result set)
---@return number|nil col_idx
---@return number|nil result_set_idx (for multiple result sets)
local function get_current_cell_info()
  local bufnr = vim.api.nvim_get_current_buf()

  -- Check if this is a results buffer
  if vim.bo[bufnr].filetype ~= 'enhance-results' then
    return false, nil, nil, nil, nil
  end

  -- Get cursor position
  local cursor = vim.api.nvim_win_get_cursor(0)
  local line_num = cursor[1]  -- 1-based line number

  -- Formatted result rows carry their source values and rendered widths. Use
  -- them instead of counting pipes, which may also occur inside JSON values.
  local result_rows = result_state.get(bufnr, 'enhance_result_rows')
  local has_rows = result_rows ~= nil
  if has_rows then
    local row = result_rows[line_num] or result_rows[tostring(line_num)]
    if row then
      local start_col = 2 -- "| " before the first cell
      for col_idx, width in ipairs(row.byte_widths or row.widths) do
        if cursor[2] >= start_col and cursor[2] < start_col + width then
          return true, row.values[col_idx], row.row_idx, col_idx, 1
        end
        start_col = start_col + width + 3
      end
    end
    return true, nil, nil, nil, nil
  end

  -- Get all lines to find result set boundaries
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- Find all "Result Set X/Y" headers
  local result_set_indices = {}
  for i, line in ipairs(lines) do
    if line:match("^Result Set %d+/%d+") then
      table.insert(result_set_indices, i)
    end
  end

  -- Determine which result set we're in
  local result_set_idx = nil
  local result_set_start_line = nil

  if #result_set_indices > 0 then
    -- Multiple result sets - find which one cursor is in
    for i, rs_line in ipairs(result_set_indices) do
      local next_rs_line = result_set_indices[i + 1] or (#lines + 1)
      if line_num >= rs_line and line_num < next_rs_line then
        result_set_idx = i
        result_set_start_line = rs_line
        break
      end
    end
  else
    -- Single result set (backward compatibility)
    result_set_idx = 1
    result_set_start_line = 1
  end

  if not result_set_idx then
    return true, nil, nil, nil, nil  -- Not in a result set
  end

  -- Find the separator line for this result set
  local separator_line = nil
  for i = result_set_start_line, #lines do
    if lines[i]:match("^| %-") then
      separator_line = i
      break
    end
  end

  if not separator_line then
    return true, nil, nil, nil, result_set_idx  -- No separator found
  end

  -- Data starts after separator
  local data_start_line = separator_line + 1

  -- Check if cursor is on a data row
  if line_num < data_start_line then
    return true, nil, nil, nil, result_set_idx  -- Not on data row
  end

  -- Calculate row index within this result set (1-based)
  local row_idx = line_num - data_start_line + 1

  -- Get the line content
  local line = vim.api.nvim_get_current_line()

  -- Find all pipe positions
  local pipe_positions = {}
  for i = 1, #line do
    if line:sub(i, i) == '|' then
      table.insert(pipe_positions, i)
    end
  end

  -- Get cursor column (0-based)
  local col_pos = cursor[2]

  -- Find which cell the cursor is in based on pipe positions
  local col_idx = nil
  for i = 1, #pipe_positions - 1 do
    local start_pos = pipe_positions[i]
    local end_pos = pipe_positions[i + 1]

    -- Cursor is between these two pipes (0-based cursor position)
    if col_pos >= start_pos and col_pos < end_pos then
      col_idx = i  -- This is the column index (1-based, but first is empty)
      break
    end
  end

  if not col_idx or col_idx == 0 then
    return true, nil, nil, nil, result_set_idx
  end

  -- Extract cell value between the pipes
  local start_pipe = pipe_positions[col_idx]
  local end_pipe = pipe_positions[col_idx + 1]
  local cell_value = vim.trim(line:sub(start_pipe + 1, end_pipe - 1))

  return true, cell_value, row_idx, col_idx, result_set_idx
end

---Create or get the persistent JSON buffer
---@return number bufnr
local function get_or_create_buffer()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end

  -- Create new buffer
  state.buf = vim.api.nvim_create_buf(false, true)
  vim.bo[state.buf].filetype = 'json'
  vim.bo[state.buf].bufhidden = 'hide'

  return state.buf
end

---Load JSON content into buffer
---@param json_str string JSON string to parse and display
---@param row_idx number Current row index
---@param total_rows number Total number of rows
---Window size for the viewer's content: as wide as the widest line plus the line numbers, as tall as the
---content, within sensible bounds (at least 40x3, at most 80x40 and 80% of the screen)
---@param bufnr integer
---@return integer width
---@return integer height
local function fit_size(bufnr)
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  local widest = 0
  for _, line in ipairs(lines) do widest = math.max(widest, vim.fn.strdisplaywidth(line)) end
  local gutter = #tostring(#lines) + 2 -- line numbers
  local max_w = math.min(80, math.floor(vim.o.columns * 0.8))
  local max_h = math.min(40, math.floor(vim.o.lines * 0.8))
  return math.max(math.min(widest + gutter + 1, max_w), math.min(40, max_w)),
    math.max(math.min(#lines, max_h), math.min(3, max_h))
end

---Resize the open viewer to its current content (after n/p/gh/gl load another value)
local function refit()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    local width, height = fit_size(vim.api.nvim_win_get_buf(state.win))
    vim.api.nvim_win_set_config(state.win, { relative = 'editor', row = 1, col = vim.o.columns - width,
      width = width, height = height })
  end
end

local function load_json_content(json_str, row_idx, total_rows)
  local bufnr = get_or_create_buffer()

  -- Validate JSON
  local is_json = json_utils.is_json(json_str)

  if not is_json then
    -- Not valid JSON, show error
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "Error: Not valid JSON" })
    return false
  end

  -- Pretty print JSON (preserves key order)
  local formatted = json_utils.pretty_print_string(json_str)
  local lines = vim.split(formatted, "\n")

  -- Set buffer content
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)

  -- Store metadata for navigation
  vim.api.nvim_buf_set_var(bufnr, 'enhance_json_row_idx', row_idx)
  vim.api.nvim_buf_set_var(bufnr, 'enhance_json_total_rows', total_rows)
  refit()

  return true
end

---Build the title from the currently selected JSON column and row.
---@param row_idx integer
---@param total_rows integer
---@return string
local function window_title(row_idx, total_rows)
  local col_name = state.headers and state.col_idx and state.headers[state.col_idx] or ''
  local type_name = state.column_types and state.col_idx and state.column_types[state.col_idx]
  if col_name == '' and state.col_idx then col_name = 'Column ' .. state.col_idx end
  if type_name and type_name ~= '' then col_name = col_name .. ' (' .. type_name .. ')' end
  return col_name ~= ''
    and string.format(' JSON View - %s (Row %d/%d) ', col_name, row_idx, total_rows)
    or string.format(' JSON View - Row %d/%d ', row_idx, total_rows)
end

---Show floating window with JSON content
local function show_floating_window()
  local bufnr = get_or_create_buffer()
  
  -- Check if buffer has content
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  if line_count == 0 or (line_count == 1 and vim.api.nvim_buf_get_lines(bufnr, 0, 1, false)[1] == "") then
    -- No content, silent fail
    return
  end
  
  -- Close existing window if open
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_win_close(state.win, true)
  end
  
  -- Sized to the content (at most 80x40 and 80% of the screen)
  local width, height = fit_size(bufnr)

  -- Get row info for title
  local row_idx = vim.api.nvim_buf_get_var(bufnr, 'enhance_json_row_idx')
  local total_rows = vim.api.nvim_buf_get_var(bufnr, 'enhance_json_total_rows')
  local title = window_title(row_idx, total_rows)

  -- Build footer with navigation hints
  local footer_parts = { " q: close", "n/p: rows" }

  -- Add column navigation if multiple JSON columns exist
  if state.json_columns and vim.tbl_count(state.json_columns) > 1 then
    table.insert(footer_parts, "gh/gl: columns")
  end

  local footer = " " .. table.concat(footer_parts, " | ") .. " "

  -- Create floating window (right-aligned like scratch-manager)
  local win_opts = {
    relative = "editor",
    width = width,
    height = height,
    row = 1,
    col = vim.o.columns - width,
    style = "minimal",
    border = "rounded",
    title = title,
    title_pos = "center",
    footer = footer,
    footer_pos = "center",
  }
  
  state.win = vim.api.nvim_open_win(bufnr, true, win_opts)

  -- Apply custom highlights (matching scratch-manager style)
  vim.api.nvim_set_option_value(
    "winhighlight",
    "FloatBorder:EnhanceJsonBorder,FloatTitle:EnhanceJsonTitle,FloatFooter:EnhanceJsonFooter",
    { win = state.win }
  )

  -- Enable line numbers in the floating window
  vim.wo[state.win].number = true
  vim.wo[state.win].relativenumber = false
  
  -- Set buffer-local keymaps
  vim.keymap.set('n', 'q', function() M.close() end, { buffer = bufnr, nowait = true, desc = 'Close JSON viewer' })
  vim.keymap.set('n', '<Esc>', function() M.close() end, { buffer = bufnr, nowait = true, desc = 'Close JSON viewer' })
  -- Same keys as the results buffer: n/p = next/previous row, gh/gl = column left/right
  vim.keymap.set('n', 'n', function() M.navigate_next() end, { buffer = bufnr, nowait = true, desc = 'Next JSON row' })
  vim.keymap.set('n', 'p', function() M.navigate_prev() end, { buffer = bufnr, nowait = true, desc = 'Previous JSON row' })
  vim.keymap.set('n', 'gl', function() M.navigate_next_column() end, { buffer = bufnr, nowait = true, desc = 'Next JSON column' })
  vim.keymap.set('n', 'gh', function() M.navigate_prev_column() end, { buffer = bufnr, nowait = true, desc = 'Previous JSON column' })
end

---Close the floating window
function M.close()
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    vim.api.nvim_win_close(state.win, true)
    state.win = nil
  end
end

---Navigate to next row (same column)
function M.navigate_next()
  if not state.rows or not state.row_idx or not state.col_idx then
    return
  end

  -- Move to next row (wrap around)
  local next_row_idx = state.row_idx + 1
  if next_row_idx > state.total_rows then
    next_row_idx = 1  -- Wrap to first row
  end

  -- Load JSON from next row
  local json_value = state.rows[next_row_idx][state.col_idx]
  if json_value then
    load_json_content(json_value, next_row_idx, state.total_rows)
    state.row_idx = next_row_idx

    -- Update window title (preserve center alignment)
    if state.win and vim.api.nvim_win_is_valid(state.win) then
      vim.api.nvim_win_set_config(state.win, { title = window_title(next_row_idx, state.total_rows), title_pos = "center" })
    end
  end
end

---Navigate to previous row (same column)
function M.navigate_prev()
  if not state.rows or not state.row_idx or not state.col_idx then
    return
  end

  -- Move to previous row (wrap around)
  local prev_row_idx = state.row_idx - 1
  if prev_row_idx < 1 then
    prev_row_idx = state.total_rows  -- Wrap to last row
  end

  -- Load JSON from previous row
  local json_value = state.rows[prev_row_idx][state.col_idx]
  if json_value then
    load_json_content(json_value, prev_row_idx, state.total_rows)
    state.row_idx = prev_row_idx

    -- Update window title (preserve center alignment)
    if state.win and vim.api.nvim_win_is_valid(state.win) then
      vim.api.nvim_win_set_config(state.win, { title = window_title(prev_row_idx, state.total_rows), title_pos = "center" })
    end
  end
end

---Main entry point: Show JSON viewer
---Tries to load cell under cursor if in results buffer, otherwise shows last content
function M.show()
  -- Try to get current cell info
  local is_results, cell_value, row_idx, col_idx, result_set_idx = get_current_cell_info()

  if is_results and row_idx and col_idx and result_set_idx then
    -- We're in results buffer on a cell - get actual data from buffer metadata
    local bufnr = vim.api.nvim_get_current_buf()
    local result_rows = result_state.get(bufnr, 'enhance_result_rows')
    local has_rows = result_rows ~= nil
    local line_num = vim.api.nvim_win_get_cursor(0)[1]
    local row = has_rows and (result_rows[line_num] or result_rows[tostring(line_num)])
    if row then
      local value = row.values[col_idx]
      if json_utils.is_json(value) and load_json_content(value, row.row_idx, #row.rows) then
        state.rows = row.rows
        state.row_idx = row.row_idx
        state.col_idx = col_idx
        state.total_rows = #row.rows
        state.json_columns = row.json_columns
        state.headers = row.headers
        state.column_types = row.column_types
        show_floating_window()
      end
      return
    end

    local parsed_result = result_state.get(bufnr, 'enhance_parsed_result')
    local ok = parsed_result ~= nil
    local json_columns = result_state.get(bufnr, 'enhance_json_columns')
    local ok2 = json_columns ~= nil

    if ok and ok2 and parsed_result and json_columns then
      -- Handle multiple result sets
        local rows, headers, json_cols, column_types
      if parsed_result.multiple_results then
        local result_set = parsed_result.result_sets[result_set_idx]
        if result_set then
          rows = result_set.rows
          headers = result_set.headers
          json_cols = json_columns[result_set_idx]
          column_types = result_set.column_types
        end
      else
        -- Single result set (backward compatibility)
        rows = parsed_result.rows
        headers = parsed_result.headers
        json_cols = json_columns
        column_types = parsed_result.column_types
      end

      -- Check if this column is a JSON column
      if rows and json_cols and json_cols[col_idx] then
        -- Get actual cell value from parsed_result (not truncated display)
        local actual_value = rows[row_idx] and rows[row_idx][col_idx]

        if actual_value then
          -- Load this JSON into buffer
          local total_rows = #rows
          load_json_content(actual_value, row_idx, total_rows)

          -- Store state for navigation
          state.rows = rows
          state.row_idx = row_idx
          state.col_idx = col_idx
          state.total_rows = total_rows
          state.json_columns = json_cols
          state.headers = headers
          state.column_types = column_types
        end
      end
    end
  end

  -- Show floating window (with current or last content)
  show_floating_window()
end

---Navigate to next JSON column (same row)
function M.navigate_next_column()
  if not state.rows or not state.row_idx or not state.json_columns then
    return
  end

  -- Get list of JSON column indices (sorted)
  local json_col_indices = {}
  for col_idx, is_json in pairs(state.json_columns) do
    if is_json then
      table.insert(json_col_indices, col_idx)
    end
  end
  table.sort(json_col_indices)

  if #json_col_indices <= 1 then
    return  -- Only one JSON column, nothing to navigate to
  end

  -- Find current position in the list
  local current_pos = nil
  for i, col_idx in ipairs(json_col_indices) do
    if col_idx == state.col_idx then
      current_pos = i
      break
    end
  end

  if not current_pos then
    return
  end

  -- Move to next column (wrap around)
  local next_pos = current_pos + 1
  if next_pos > #json_col_indices then
    next_pos = 1
  end

  local next_col_idx = json_col_indices[next_pos]

  -- Load JSON from same row, different column
  local json_value = state.rows[state.row_idx][next_col_idx]
  if json_value then
    load_json_content(json_value, state.row_idx, state.total_rows)
    state.col_idx = next_col_idx

    -- Update window title
    if state.win and vim.api.nvim_win_is_valid(state.win) then
      vim.api.nvim_win_set_config(state.win, { title = window_title(state.row_idx, state.total_rows), title_pos = "center" })
    end
  end
end

---Navigate to previous JSON column (same row)
function M.navigate_prev_column()
  if not state.rows or not state.row_idx or not state.json_columns then
    return
  end

  -- Get list of JSON column indices (sorted)
  local json_col_indices = {}
  for col_idx, is_json in pairs(state.json_columns) do
    if is_json then
      table.insert(json_col_indices, col_idx)
    end
  end
  table.sort(json_col_indices)

  if #json_col_indices <= 1 then
    return  -- Only one JSON column, nothing to navigate to
  end

  -- Find current position in the list
  local current_pos = nil
  for i, col_idx in ipairs(json_col_indices) do
    if col_idx == state.col_idx then
      current_pos = i
      break
    end
  end

  if not current_pos then
    return
  end

  -- Move to previous column (wrap around)
  local prev_pos = current_pos - 1
  if prev_pos < 1 then
    prev_pos = #json_col_indices
  end

  local prev_col_idx = json_col_indices[prev_pos]

  -- Load JSON from same row, different column
  local json_value = state.rows[state.row_idx][prev_col_idx]
  if json_value then
    load_json_content(json_value, state.row_idx, state.total_rows)
    state.col_idx = prev_col_idx

    -- Update window title
    if state.win and vim.api.nvim_win_is_valid(state.win) then
      vim.api.nvim_win_set_config(state.win, { title = window_title(state.row_idx, state.total_rows), title_pos = "center" })
    end
  end
end

-- Expose internal functions for testing
M._get_current_cell_info = get_current_cell_info
M._load_json_content = load_json_content

return M
