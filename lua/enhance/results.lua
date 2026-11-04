-- enhance.nvim - Results display
-- Handles displaying query results in buffers

local M = {}
local result_state = require('enhance.result_state')
local json_utils = require('enhance.json_utils')
local show_datatypes = false

---Format number with comma separators (e.g., 1000 -> 1,000)
---@param num number Number to format
---@return string Formatted number string
local function format_number(num)
  local formatted = tostring(num)
  -- Add commas for thousands separators
  while true do
    formatted, k = string.gsub(formatted, "^(-?%d+)(%d%d%d)", '%1,%2')
    if k == 0 then
      break
    end
  end
  return formatted
end

---Generate status line from metadata
---@param metadata table Execution metadata
---@return string[] Status line (2 lines: info, separator)
---@return table Highlight positions for granular coloring
local function generate_status_line(metadata)
  local parts = {}

  -- For multiple statements: show "Statements: X | Rows: Y | ..."
  -- For single statement: show "Rows: X | ..."
  -- Pad first part to 15 chars to align pipe with per-result-set headers
  if metadata.statement_count and metadata.statement_count > 1 then
    -- Multiple statements
    local first_part = "Statements: " .. tostring(metadata.statement_count)
    local padding = string.rep(" ", math.max(0, 15 - #first_part))

    table.insert(parts, { text = "Statements: ", type = "label" })
    table.insert(parts, { text = tostring(metadata.statement_count), type = "value" })
    table.insert(parts, { text = padding, type = "label" })
    table.insert(parts, { text = "| ", type = "label" })

    -- Show total table rows if any
    if metadata.total_table_rows and metadata.total_table_rows > 0 then
      table.insert(parts, { text = "Rows: ", type = "label" })
      table.insert(parts, { text = format_number(metadata.total_table_rows), type = "value" })
      table.insert(parts, { text = " | ", type = "label" })
    end
  else
    -- Single statement
    table.insert(parts, { text = "Rows: ", type = "label" })
    table.insert(parts, { text = metadata.row_count and format_number(metadata.row_count) or "N/A", type = "value" })
    if metadata.truncated and metadata.total_rows then
      table.insert(parts, { text = " of ", type = "label" })
      table.insert(parts, { text = format_number(metadata.total_rows), type = "value" })
    end
    table.insert(parts, { text = " | ", type = "label" })
  end
  -- max_rows left rows out: say so, and how to get them
  if metadata.truncated then
    table.insert(parts, { text = ("capped at %s · R: all rows"):format(format_number(metadata.max_rows or 0)), type = "timestamp" })
    table.insert(parts, { text = " | ", type = "label" })
  end

  -- Common parts: execution time, connection, db type, timestamp
  local ok_config, enhance = pcall(require, "enhance")
  local config = ok_config and type(enhance.get_config) == "function" and enhance.get_config() or nil
  local show_time = not (type(config) == "table" and type(config.ui) == "table" and config.ui.show_query_time == false)
  if show_time then -- ui.show_query_time = false leaves the time out
    table.insert(parts, { text = string.format("%.2fms", metadata.execution_time), type = "value" })
    table.insert(parts, { text = " | ", type = "label" })
  end
  table.insert(parts, { text = metadata.connection_name, type = "connection" })
  table.insert(parts, { text = " | ", type = "label" })
  table.insert(parts, { text = metadata.db_type, type = "db_type" })
  table.insert(parts, { text = " | ", type = "label" })
  table.insert(parts, { text = metadata.timestamp, type = "timestamp" })
  if metadata.query_name then -- whose results these are (they stay up while another query is shown)
    table.insert(parts, { text = " | ", type = "label" })
    table.insert(parts, { text = metadata.query_name, type = "query" })
  end

  -- Build full info line and track positions for highlighting
  local info = ""
  local highlights = {}

  for _, part in ipairs(parts) do
    local start_col = #info
    info = info .. part.text
    local end_col = #info
    table.insert(highlights, {
      type = part.type,
      start_col = start_col,
      end_col = end_col,
    })
  end

  -- Make separator match the length of the info line
  local separator = string.rep("─", #info)

  return { info, separator }, highlights
end

---The status line as a window bar: the same parts, each in its highlight group
---@param metadata table
---@param config table
---@return string
local function winbar_text(metadata, config)
  local info, highlights = generate_status_line(metadata)
  local groups = (config.status_line and config.status_line.highlights) or {}
  local out = { ' ' }
  for _, hl in ipairs(highlights) do
    local text = info[1]:sub(hl.start_col + 1, hl.end_col):gsub('%%', '%%%%')
    local group = groups[hl.type]
    out[#out + 1] = (group and ('%#' .. group .. '#') or '%*') .. text
  end
  return table.concat(out)
end

---Show a results buffer's window bar in whichever window shows it, and clear it when the window
---switches to another buffer (the bar is window-local)
---@param buf integer
local function follow_winbar(buf)
  if result_state.get(buf, 'enhance_winbar_autocmds') then return end
  result_state.set(buf, 'enhance_winbar_autocmds', true)
  local function set(win, value)
    pcall(vim.api.nvim_set_option_value, 'winbar', value, { scope = 'local', win = win })
  end
  vim.api.nvim_create_autocmd('BufWinEnter', {
    buffer = buf,
    callback = function()
      local text = result_state.get(buf, 'enhance_winbar')
      if text then set(vim.api.nvim_get_current_win(), text) end
    end,
  })
  vim.api.nvim_create_autocmd('BufWinLeave', {
    buffer = buf,
    callback = function()
      for _, win in ipairs(vim.fn.win_findbuf(buf)) do set(win, '') end
    end,
  })
end

---Apply highlight to status line in buffer
---@param bufnr number Buffer number
---@param config table Plugin configuration
---@param position string Status line position ('top' or 'bottom')
---@param highlights table Highlight positions from generate_status_line
local function apply_status_line_highlight(bufnr, config, position, highlights)
  -- Create namespace for status line highlights
  local ns_id = vim.api.nvim_create_namespace('enhance_status_line')

  -- Determine which line is the info line based on position
  local info_line, separator_line
  if position == 'top' then
    info_line = 0      -- First line (0-indexed)
    separator_line = 1 -- Second line (0-indexed)
  else  -- bottom
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    info_line = line_count - 2
    separator_line = line_count - 1
  end

  -- Apply granular highlights to info line
  if config.status_line and config.status_line.highlights then
    for _, hl in ipairs(highlights) do
      local hl_group = config.status_line.highlights[hl.type]
      if hl_group then
        vim.api.nvim_buf_add_highlight(bufnr, ns_id, hl_group, info_line, hl.start_col, hl.end_col)
      end
    end

    -- Apply separator highlight to separator line
    vim.api.nvim_buf_add_highlight(bufnr, ns_id, config.status_line.highlights.separator, separator_line, 0, -1)
  end
end

---Setup dynamic cursor line highlighting that changes on every 5th row
---@param bufnr number Buffer number
---@param win number Window number
function M.setup_dynamic_cursorline(bufnr, win)
  -- Create autocmd group for this specific buffer
  local group_name = string.format("EnhanceCursorLine_%d", bufnr)
  local group = vim.api.nvim_create_augroup(group_name, { clear = true })

  -- Only set 'winhighlight' when the accent flips (CursorMoved fires on every j/k, and setting it redraws);
  -- compared with the window's value, so a change made elsewhere is never missed
  local function set_cursorline(value)
    if vim.wo[win].winhighlight ~= value then
      vim.wo[win].winhighlight = value
    end
  end

  local function update_cursorline_highlight()
    if not vim.api.nvim_win_is_valid(win) then
      return
    end

    -- Data rows: every 5th gets the accent colour; headers, separators and no mapping get the plain one
    local mapping = result_state.get(bufnr, 'enhance_line_numbers')
    local row_num = mapping and mapping[vim.api.nvim_win_get_cursor(win)[1]]
    set_cursorline(row_num and row_num % 5 == 0 and 'CursorLine:EnhanceCursorLineAccent'
      or 'CursorLine:EnhanceCursorLine')
  end

  -- Update on cursor movement
  vim.api.nvim_create_autocmd({ "CursorMoved", "CursorMovedI" }, {
    group = group,
    buffer = bufnr,
    callback = update_cursorline_highlight,
  })

  -- Initial update
  update_cursorline_highlight()
end

---Build line number mapping for data rows
---@param lines table Array of buffer lines
---@param config table Plugin configuration
---@return table Mapping of line_number -> row_number (1-based)
local function build_line_number_mapping(lines, config)
  local mapping = {}
  local in_data_section = false
  local current_row = 0

  -- Determine starting line based on status line position
  local start_line = 1
  if config.status_line and config.status_line.enabled and config.status_line.position == 'top' then
    start_line = 3  -- Skip status line (2 lines)
  end

  for i = start_line, #lines do
    local line = lines[i]

    -- Reset row counter when we hit a new "Result Set" header
    if line:match("^Result Set") then
      in_data_section = false
      current_row = 0
    -- Skip blank lines
    elseif line:match("^%s*$") then
      in_data_section = false
    -- The header separator (| --- | --- |): only before a table's data starts, so a data row of blank or "-"
    -- cells doesn't restart the numbering
    elseif not in_data_section and line:match("^[-%s|]+$") and line:find("---", 1, true) then
      in_data_section = true
      current_row = 0
    -- Data rows come after separator
    elseif in_data_section then
      current_row = current_row + 1
      mapping[i] = current_row
    end
  end

  return mapping
end

---Associate displayed result sections with their original table values.
---@param lines string[]
---@param result_rows table<number, table>
---@param metadata table?
---@param offset integer Status line offset
---@return table[]
local function build_result_sections(lines, result_rows, metadata, offset)
  local sections = {}
  for line_num, line in ipairs(lines) do
    if line:match('^Result Set %d+/%d+') then
      sections[#sections + 1] = { header_line = line_num, row_lines = {} }
    end
  end
  if #sections == 0 then
    sections[1] = { header_line = offset + 1, row_lines = {} }
  end
  local section_idx = 1
  for line_num = 1, #lines do
    if section_idx < #sections and line_num >= sections[section_idx + 1].header_line then
      section_idx = section_idx + 1
    end
    local row = result_rows[line_num]
    if row then
      local section = sections[section_idx]
      section.row_lines[row.row_idx] = line_num
      section.headers, section.rows = row.headers, row.rows
      section.column_types = row.column_types
      section.json_columns = row.json_columns
    end
  end
  for i, section in ipairs(sections) do
    local statement = metadata and metadata.statement_results and metadata.statement_results[i]
    local parsed = metadata and metadata.parsed_result
    local table_result = statement and statement.result_table
    if not (metadata and metadata.statement_results) and parsed then
      table_result = parsed.multiple_results and parsed.result_sets[i] or i == 1 and parsed
    end
    if table_result and not section.headers then
      section.headers, section.rows = table_result.headers, table_result.rows
    end
    if table_result and not section.column_types then
      section.column_types = table_result.column_types
    end
  end
  return sections
end

---Display query results in a buffer
---@param lines string[] Result lines
---@param connection table Database connection
---@param query_bufnr number? Query buffer number (optional, for associating results)
---@param metadata table? Execution metadata (execution_time, row_count, db_type, timestamp, connection_name)
function M.display(lines, connection, query_bufnr, metadata)
  local explorer = require("enhance.explorer")
  local timestamp = os.date("%H:%M:%S")
  local config = require("enhance").get_config()
  -- a scratch pad's run is shown as (and named after) its temp copy
  local shown_query = require('enhance.pairing').copy_of(query_bufnr) or query_bufnr
  local query_name = shown_query and vim.api.nvim_buf_is_valid(shown_query)
    and vim.fn.fnamemodify(vim.api.nvim_buf_get_name(shown_query), ':t:r') or ''
  if metadata and query_name ~= '' then metadata.query_name = query_name end

  -- Count non-empty lines (excluding potential headers)
  local data_line_count = 0
  for _, line in ipairs(lines) do
    if line:match("%S") then
      data_line_count = data_line_count + 1
    end
  end

  -- Check if this is a DML/DDL statement with no result rows
  local is_non_select_statement = false

  if metadata and metadata.query_type then
    is_non_select_statement = true

    -- Generate appropriate message based on query type
    local message = ""
    if metadata.query_type == "CREATE_TABLE" then
      message = "✓ Table created successfully"
    elseif metadata.query_type == "DROP_TABLE" then
      message = "✓ Table dropped successfully"
    elseif metadata.query_type == "ALTER_TABLE" then
      message = "✓ Table altered successfully"
    elseif metadata.query_type == "INSERT" then
      message = string.format("✓ Inserted %s row%s",
        format_number(metadata.row_count),
        metadata.row_count == 1 and "" or "s")
    elseif metadata.query_type == "UPDATE" then
      message = string.format("✓ Updated %s row%s",
        format_number(metadata.row_count),
        metadata.row_count == 1 and "" or "s")
    elseif metadata.query_type == "DELETE" then
      message = string.format("✓ Deleted %s row%s",
        format_number(metadata.row_count),
        metadata.row_count == 1 and "" or "s")
    end

    -- Add message to output
    if message ~= "" and data_line_count == 0 then
      table.insert(lines, "")
      table.insert(lines, message)
      table.insert(lines, "")
    end
  end

  -- Generate and insert status line if metadata is provided
  local status_highlights = nil
  -- status lines in the buffer: only for 'top' and 'bottom' ('winbar' shows it in the window bar instead;
  -- treating it as 'bottom' painted the status colours over the last two result rows)
  if metadata and config.status_line and config.status_line.enabled
      and (config.status_line.position == 'top' or config.status_line.position == 'bottom') then
    local status_lines, highlights = generate_status_line(metadata)
    status_highlights = highlights

    if config.status_line.position == 'top' then
      -- Insert at beginning
      for i = #status_lines, 1, -1 do
        table.insert(lines, 1, status_lines[i])
      end
    elseif config.status_line.position == 'bottom' then
      -- Append at end
      for _, line in ipairs(status_lines) do
        table.insert(lines, line)
      end
    end
  end

  -- Re-running a query reuses its results buffer (any query: explorer buffers, attached buffers, pads)
  local pairing = require('enhance.pairing')
  local buf = pairing.results_for(query_bufnr) or pairing.results_for(pairing.copy_of(query_bufnr))
    or query_bufnr and explorer.get_result_buffer_info(query_bufnr)
  if buf and not vim.api.nvim_buf_is_valid(buf) then buf = nil end
  if not buf then
    buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'enhance-results'
  end
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  if query_bufnr then pairing.set(query_bufnr, buf) end

  -- Named after this run: query, connection and time
  pairing.rename(buf, string.format("[enhance-results] %s%s (%s)",
    query_name ~= '' and query_name .. ' · ' or '', connection.name, timestamp))

  local generation = (vim.b[buf].enhance_render_generation or 0) + 1
  vim.b[buf].enhance_render_generation = generation
  local function is_current()
    return vim.api.nvim_buf_is_valid(buf) and vim.b[buf].enhance_render_generation == generation
  end
  -- Reused buffers must not retain colors from headers that are no longer present.
  vim.api.nvim_buf_clear_namespace(buf, vim.api.nvim_create_namespace('enhance_result_set_headers'), 0, -1)
  local has_result_set_headers = false
  for _, line in ipairs(lines) do
    if line:match('^Result Set %d+/%d+') then
      has_result_set_headers = true
      break
    end
  end
  -- Do not leave the previous query's JSON source available on errors or raw output.
  result_state.set(buf, 'enhance_parsed_result', nil)
  result_state.set(buf, 'enhance_json_columns', nil)

  -- Build and store line number mapping for data rows
  local line_number_mapping = build_line_number_mapping(lines, config)
  result_state.set(buf, 'enhance_line_numbers', line_number_mapping)

  -- Keep original values and rendered column widths aligned with displayed rows.
  -- A reused buffer must lose its previous query's mapping.
  local result_rows = {}
  local offset = metadata and config.status_line and config.status_line.enabled
    and config.status_line.position == 'top' and 2 or 0
  for line_num, row in pairs(metadata and metadata.result_rows or {}) do
    result_rows[line_num + offset] = row
  end
  result_state.set(buf, 'enhance_result_rows', result_rows)

  result_state.set(buf, 'enhance_result_sections', build_result_sections(lines, result_rows, metadata, offset))
  M.render_datatypes(buf)

  -- Associate result buffer with query buffer (and a pad's temp copy, for the explorer)
  if query_bufnr then
    explorer.associate_result_buffer(query_bufnr, buf, timestamp)
    if shown_query ~= query_bufnr then explorer.associate_result_buffer(shown_query, buf, timestamp) end
  end

  -- Get or create results window
  local results_win = explorer.get_results_window()

  -- Check if results window is still valid
  if results_win and vim.api.nvim_win_is_valid(results_win) then
    -- Reuse existing results window - just switch buffer
    require('enhance.results_window').show(results_win, buf)
    -- Move cursor to results window (ensures cursor moves on every execution)
    vim.api.nvim_set_current_win(results_win)
  else
    -- Create new results window (bottom split from query editor)
    -- Open in configured position
    if config.ui and config.ui.results_position == "vsplit" then
      vim.cmd('vsplit')
    elseif config.ui and config.ui.results_position == "tab" then
      vim.cmd('tabnew')
    else
      vim.cmd('split')
    end

    results_win = vim.api.nvim_get_current_win()
    require('enhance.results_window').show(results_win, buf)

    -- Track the results window
    explorer.set_results_window(results_win)
  end

  -- The query is done: drop its "Running…" bar; the status goes in the results window's bar
  if query_bufnr then require('enhance.progress').stop(query_bufnr) end
  result_state.set(buf, 'enhance_query_bufnr', query_bufnr) -- for r (re-run) and <C-c> (cancel)
  local winbar = metadata and config.status_line and config.status_line.enabled
    and config.status_line.position == 'winbar' and winbar_text(metadata, config) or nil
  result_state.set(buf, 'enhance_winbar', winbar)
  if winbar then follow_winbar(buf) end
  if results_win and vim.api.nvim_win_is_valid(results_win) then
    pcall(vim.api.nvim_set_option_value, 'winbar', winbar or '', { scope = 'local', win = results_win })
  end

  -- Set buffer-local window options for results window
  if results_win and vim.api.nvim_win_is_valid(results_win) then
    -- Disable relative line numbers (use absolute)
    vim.wo[results_win].relativenumber = false
    vim.wo[results_win].number = true

    -- Remove vertical line (colorcolumn)
    vim.wo[results_win].colorcolumn = ""

    -- Custom line numbering: offset to start at 1 on first data row (line 3)
    -- Lines 1-2 (status line) show no numbers, line 3+ shows 1, 2, 3...
    vim.wo[results_win].statuscolumn = '%{%v:lua.require("enhance.results")._line_number()%}'

    -- Enable cursorline and use custom highlight
    vim.wo[results_win].cursorline = true
    vim.wo[results_win].winhighlight = 'CursorLine:EnhanceCursorLine'

    -- Setup dynamic cursor line color that changes on every 5th row
    M.setup_dynamic_cursorline(buf, results_win)
  end

  -- Set keymaps
  M.setup_keymaps(buf)

  -- Apply status line highlight if metadata is provided
  -- Use vim.schedule to ensure highlights are applied after buffer is fully rendered
  if status_highlights or has_result_set_headers then
    vim.schedule(function()
      if not is_current() then return end
      -- Re-define highlights to ensure they exist (in case colorscheme changed)
      require("enhance").setup_highlights()
      if status_highlights then
        apply_status_line_highlight(buf, config, config.status_line.position, status_highlights)
      end

      -- A single statement can return multiple result sets; color actual headers.
      if has_result_set_headers then
        M.apply_result_set_highlighting(buf, config)
      end
    end)
  end

  -- Detect JSON columns and apply highlighting
  local json_columns = nil
  if metadata and metadata.parsed_result then
    local detector = require("enhance.json_detector")

    -- Handle multiple result sets
    if metadata.parsed_result.multiple_results then
      json_columns = {}
      for i, result_set in ipairs(metadata.parsed_result.result_sets) do
        json_columns[i] = detector.detect_json_columns(
          result_set.headers,
          result_set.rows, nil, result_set.metadata and result_set.metadata.transport == 'helper'
        )
      end
    -- Handle single result set (backward compatibility)
    else
      json_columns = detector.detect_json_columns(
        metadata.parsed_result.headers,
        metadata.parsed_result.rows, nil, metadata.parsed_result.metadata and metadata.parsed_result.metadata.transport == 'helper'
      )
    end

    -- Store parsed_result in buffer for JSON viewer access
    result_state.set(buf, 'enhance_parsed_result', metadata.parsed_result)
    result_state.set(buf, 'enhance_json_columns', json_columns)
  end

  -- Apply error highlighting if this is an error display
  if metadata and metadata.is_error then
    vim.schedule(function()
      if not is_current() then return end
      M.apply_error_highlighting(buf, config, metadata)
    end)
  end

  -- Apply NULL highlighting to result cells
  vim.schedule(function()
    if not is_current() then return end
    M.apply_null_highlighting(buf, config)
  end)

  -- Apply JSON highlighting to detected JSON columns
  vim.schedule(function()
    if not is_current() then return end
    M.apply_json_highlighting(buf, config, json_columns or {}, metadata)
  end)

  -- Type colors use SQL Server column metadata; other databases stay plain.
  if metadata and metadata.result_rows then
    vim.schedule(function()
      if not is_current() then return end
      M.apply_type_highlighting(buf, config, metadata)
    end)
  end

  -- Public completion event for integrations (see README: User EnhanceQueryDone), once per run
  require('enhance.runs').finish(require('enhance.runs').for_display(query_bufnr, metadata), {
    bufnr = query_bufnr,
    result_bufnr = buf,
    connection = connection and connection.name,
    row_count = metadata and metadata.row_count,
    execution_time = metadata and metadata.execution_time,
    is_error = metadata and metadata.is_error or false,
    status = metadata and metadata.status or nil,
  })

  -- Refresh explorer to show updated results timestamp
  -- Use vim.schedule to defer UI update to main event loop (we're in async callback)
  vim.schedule(function()
    if not is_current() then return end
    explorer.refresh_explorer()
  end)
end

---The one message buffer (errors and notices shown in the results window)
---@type integer?
local message_buf

---Display a message in the results window (for errors, warnings, etc.)
---@param lines string[] Message lines to display
---@param is_error boolean? Whether this is an error message (for red highlighting)
function M.display_message(lines, is_error)
  if not (message_buf and vim.api.nvim_buf_is_valid(message_buf)) then
    message_buf = vim.api.nvim_create_buf(false, true)
    vim.bo[message_buf].filetype = 'enhance-results'
    vim.bo[message_buf].bufhidden = 'hide' -- one buffer, reused; kept so the results window can restore it
    pcall(vim.api.nvim_buf_set_name, message_buf, '[Enhance] Message')
  end
  local buf = message_buf

  -- Set message content BEFORE making it non-modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false

  -- Get or create results window
  local explorer = require("enhance.explorer")
  local results_win = explorer.get_results_window()

  -- Check if results window is still valid
  if results_win and vim.api.nvim_win_is_valid(results_win) then
    -- Reuse existing results window - just switch buffer
    require('enhance.results_window').show(results_win, buf)
    -- Move cursor to results window (ensures cursor moves on every message display)
    vim.api.nvim_set_current_win(results_win)
  else
    -- Create new results window, positioned like results (ui.results_position)
    local position = (require("enhance").get_config().ui or {}).results_position
    vim.cmd(position == 'vsplit' and 'vsplit' or position == 'tab' and 'tabnew' or 'split')
    results_win = vim.api.nvim_get_current_win()
    require('enhance.results_window').show(results_win, buf)

    -- Track the results window
    explorer.set_results_window(results_win)
  end

  -- Apply error highlighting if this is an error message
  if is_error then
    local config = require("enhance").get_config()
    vim.schedule(function()
      M.apply_error_highlighting(buf, config)
    end)
  end

  -- Set keymaps
  M.setup_keymaps(buf)
end

---Setup keymaps for results buffer
---@param bufnr integer Buffer number
function M.setup_keymaps(bufnr)
  vim.keymap.set('n', 'yc', function()
    M.copy_cell()
  end, { buffer = bufnr, desc = "Copy full result cell" })

  vim.keymap.set('n', 'yr', function()
    M.copy_row()
  end, { buffer = bufnr, desc = "Copy full result row" })

  vim.keymap.set('n', 'ys', function()
    M.copy_result_set()
  end, { buffer = bufnr, desc = "Copy result set with headers and row numbers" })

  vim.keymap.set('n', 'gk', function()
    M.show_cell()
  end, { buffer = bufnr, desc = "Show full result cell" })
  vim.keymap.set('n', '<CR>', function()
    M.show_cell()
  end, { buffer = bufnr, desc = "Show full result cell (JSON opens the viewer)" })

  -- results-only global keys under the prefix (<leader>o by default)
  local enhance = require('enhance')
  local prefixed = type(enhance.prefixed) == 'function' and enhance.prefixed or function() return nil end
  local json_key, types_key = prefixed('j'), prefixed('h')
  if json_key then
    vim.keymap.set('n', json_key, function() require('enhance.json_viewer').show() end,
      { buffer = bufnr, desc = "Display [J]SON field" })
  end
  if types_key then
    vim.keymap.set('n', types_key, function() M.toggle_datatypes() end,
      { buffer = bufnr, desc = "Toggle type [H]eaders" })
  end

  vim.keymap.set('n', 'q', function()
    -- close the results window q is pressed in (the explorer's tracked one, or any other), never the last
    local explorer, win = require('enhance.explorer'), vim.api.nvim_get_current_win()
    if win == explorer.get_results_window() then
      explorer.close_results()
    elseif #vim.api.nvim_tabpage_list_wins(0) > 1 then
      vim.api.nvim_win_close(win, false)
    end
  end, { buffer = bufnr, nowait = true, desc = "Close results" })

  for _, mapping in ipairs({
    -- gh/gl = column left/right; Alt+hjkl stay free for window/pane moves
    { 'gh', 'column', -1 }, { 'gl', 'column', 1 },
  }) do
    vim.keymap.set('n', mapping[1], function()
      M.navigate(mapping[2], mapping[3])
    end, { buffer = bufnr, desc = (mapping[3] < 0 and 'Previous ' or 'Next ') .. 'result ' .. mapping[2] })
  end
  -- n/p = next/previous result set, only when there's more than one; otherwise n stays search-next
  for _, mapping in ipairs({ { 'n', 1 }, { 'p', -1 } }) do
    vim.keymap.set('n', mapping[1], function()
      local sections = result_state.get(bufnr, 'enhance_result_sections')
      if not sections or #sections < 2 then return mapping[1] end
      vim.schedule(function() M.navigate('set', mapping[2]) end)
      return ''
    end, { buffer = bufnr, expr = true,
      desc = (mapping[2] < 0 and 'Previous' or 'Next') .. ' result set (search-next with one set)' })
  end

  -- Re-run the query that produced these results (same text, connection and query buffer)
  vim.keymap.set('n', 'r', function()
    local executor = require('enhance.executor')
    local query_bufnr = result_state.get(bufnr, 'enhance_query_bufnr')
    local run = query_bufnr and executor.last_run[query_bufnr]
    if not (run and vim.api.nvim_buf_is_valid(query_bufnr)) then
      return vim.notify('Nothing to re-run: the query buffer is gone', vim.log.levels.WARN)
    end
    executor.execute(run.connection, run.query, query_bufnr)
  end, { buffer = bufnr, desc = "Re-run the query" })

  vim.keymap.set('n', 'R', function()
    local executor = require('enhance.executor')
    local query_bufnr = result_state.get(bufnr, 'enhance_query_bufnr')
    local run = query_bufnr and executor.last_run[query_bufnr]
    if not run or not vim.api.nvim_buf_is_valid(query_bufnr) then
      return vim.notify('Nothing to re-run: the query buffer is gone', vim.log.levels.WARN)
    end
    executor.execute(run.connection, run.query, query_bufnr, { max_rows = false })
  end, { buffer = bufnr, nowait = true, desc = "Re-run the query with every row (no max_rows cap)" })

  vim.keymap.set('n', '<C-c>', function()
    require('enhance.executor').cancel_query(result_state.get(bufnr, 'enhance_query_bufnr'))
  end, { buffer = bufnr, desc = "Cancel the running query" })

  -- Smart redirect :w to save associated query buffer
  -- Create buffer-local command
  vim.api.nvim_buf_create_user_command(bufnr, 'Write', function()
    M._save_query_from_results()
  end, { desc = "Save associated query buffer" })

  -- :w (and :up, :wq) saves the query buffer: the results buffer writes through BufWriteCmd instead of a
  -- command-line abbreviation (which also rewrote "w" typed inside other commands)
  vim.bo[bufnr].buftype = 'acwrite'
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = vim.api.nvim_create_augroup('EnhanceResultsWrite' .. bufnr, { clear = true }),
    buffer = bufnr,
    callback = function()
      M._save_query_from_results()
      vim.bo[bufnr].modified = false
    end,
  })
end

---Get the original data row under the cursor in a results buffer.
---@return table? row Row values and rendered column widths
local function current_result_row()
  local bufnr = vim.api.nvim_get_current_buf()
  if vim.bo[bufnr].filetype ~= 'enhance-results' then return nil end
  local rows = result_state.get(bufnr, 'enhance_result_rows')
  local ok = rows ~= nil
  if not ok then return nil end
  local line_num = vim.api.nvim_win_get_cursor(0)[1]
  return rows[line_num] or rows[tostring(line_num)]
end

---Return the rendered byte range of a column (excluding the surrounding separators).
---@param widths number[]
---@param column number
---@return number start_col 0-based inclusive
---@return number end_col 0-based exclusive
local function column_range(widths, column)
  local start_col = 2 -- "| " before the first value
  for i = 1, column - 1 do
    start_col = start_col + widths[i] + 3 -- " | " between columns
  end
  return start_col, start_col + widths[column]
end

local numeric_types = {
  tinyint = true, smallint = true, int = true, bigint = true,
  decimal = true, numeric = true, float = true, real = true,
  money = true, smallmoney = true, bit = true,
}
local date_types = {
  date = true, time = true, datetime = true, datetime2 = true,
  smalldatetime = true, datetimeoffset = true,
}

---Return a result-cell highlight only for known SQL Server types.
---@param type_name string?
---@return string? highlight_group
local function type_highlight(type_name)
  if type(type_name) ~= 'string' then return nil end
  local base = type_name:lower():match('^%s*([%a]+)')
  if not base then return nil end
  if numeric_types[base] then return 'EnhanceNumberCell' end
  if date_types[base] then return 'EnhanceDateCell' end
  return nil
end

---Show declared types between each table header and its separator. Virtual
---lines leave actual result lines, row positions and clipboard data intact.
---@param bufnr number Results buffer
function M.render_datatypes(bufnr)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local ns = vim.api.nvim_create_namespace('enhance_datatype_headers')
  vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
  if not show_datatypes then return end
  local sections = result_state.get(bufnr, 'enhance_result_sections')
  local ok = sections ~= nil
  if not ok then return end
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
  for i, section in ipairs(sections) do
    if section.column_types and #section.column_types > 0 then
      local last = sections[i + 1] and sections[i + 1].header_line - 1 or #lines
      for sep = section.header_line + 1, last do
        if lines[sep]:match('^| %-+') then
          local widths = {}
          for dashes in lines[sep]:gmatch('%-+') do widths[#widths + 1] = #dashes end
          if #widths == #section.headers then
            local chunks = { { '| ', 'Normal' } }
            for col, width in ipairs(widths) do
              local type_name = section.column_types[col] or ''
              local label = #type_name > width and type_name:sub(1, width - 3) .. '...' or type_name
              local group = section.json_columns and section.json_columns[col] and 'EnhanceJsonCell'
                or type_highlight(type_name) or 'Normal'
              chunks[#chunks + 1] = { label .. string.rep(' ', width - #label), group }
              chunks[#chunks + 1] = { ' | ', 'Normal' }
            end
            vim.api.nvim_buf_set_extmark(bufnr, ns, sep - 2, 0, { virt_lines = { chunks } })
          end
          break
        end
      end
    end
  end
end

---Toggle datatype labels across current and future result buffers.
function M.toggle_datatypes()
  show_datatypes = not show_datatypes
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(buf) and vim.bo[buf].filetype == 'enhance-results' then
      M.render_datatypes(buf)
    end
  end
end

---Color SQL Server result values by their declared result-column type.
---NULL and JSON cells keep their existing, separate highlight groups.
---@param bufnr number Buffer number
---@param config table Plugin configuration
---@param metadata table? Execution metadata with formatted row positions
function M.apply_type_highlighting(bufnr, config, metadata)
  if not vim.api.nvim_buf_is_valid(bufnr) then return end
  local ns_id = vim.api.nvim_create_namespace('enhance_type_highlight')
  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)
  if not metadata or not metadata.result_rows then return end

  local offset = config.status_line and config.status_line.enabled
    and config.status_line.position == 'top' and 2 or 0
  for line_num, row in pairs(metadata.result_rows) do
    for col, type_name in ipairs(type(row) == 'table' and row.column_types or {}) do
      local value = row.values[col]
      local group = type_highlight(type_name)
      if group and value ~= nil and value ~= vim.NIL and value ~= '' and (row.explicit_nulls or value ~= 'NULL')
          and not (row.json_columns and row.json_columns[col] and json_utils.is_json(value)) then
        local start_col, end_col = column_range(row.byte_widths or row.widths, col)
        vim.api.nvim_buf_add_highlight(bufnr, ns_id, group, line_num + offset - 1, start_col, end_col)
      end
    end
  end
end

---Show the complete value under the cursor in a scrollable floating window.
---Detected JSON uses the syntax-highlighted JSON viewer instead.
function M.show_cell()
  local row = current_result_row()
  if not row then
    vim.notify("Place the cursor on a result data row", vim.log.levels.WARN)
    return
  end

  local cursor_col = vim.api.nvim_win_get_cursor(0)[2]
  local column
  for i = 1, #row.widths do
    local start_col, end_col = column_range(row.byte_widths or row.widths, i)
    if cursor_col >= start_col and cursor_col < end_col then
      column = i
      break
    end
  end
  if not column then
    vim.notify("Place the cursor inside a result cell", vim.log.levels.WARN)
    return
  end

  local value = row.values[column]
  local text = (value == nil or value == vim.NIL) and 'NULL' or tostring(value)
  local is_json = row.json_columns and row.json_columns[column] and json_utils.is_json(text)
  if is_json then
    require('enhance.json_viewer').show()
    return
  end

  local group = (value == nil or value == vim.NIL or (not row.explicit_nulls and value == 'NULL')) and 'EnhanceNull'
    or type_highlight(row.column_types and row.column_types[column])
  local header = row.headers and row.headers[column]
  if not header or header == '' then header = string.format('Column %d', column) end
  local type_name = row.column_types and row.column_types[column]
  local title = type_name and type_name ~= ''
    and string.format(' %s (%s) ', header, type_name)
    or string.format(' %s ', header)
  local lines = vim.split(text, '\n', { plain = true })
  local max_width = math.max(5, math.min(80, vim.o.columns - 4))
  local width = math.min(max_width, math.max(5, vim.fn.strdisplaywidth(title) + 2))
  for _, line in ipairs(lines) do
    width = math.min(max_width, math.max(width, vim.fn.strdisplaywidth(line) + 4))
  end
  local display_lines = 0
  for _, line in ipairs(lines) do
    display_lines = display_lines + math.max(1, math.ceil(vim.fn.strdisplaywidth(line) / (width - 4)))
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.bo[buf].bufhidden = 'wipe'
  local padded = { '' }
  for _, line in ipairs(lines) do padded[#padded + 1] = '  ' .. line .. '  ' end
  padded[#padded + 1] = ''
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, padded)
  vim.bo[buf].modifiable = false
  if group then
    local ns = vim.api.nvim_create_namespace('enhance_cell_hover')
    for i, line in ipairs(lines) do
      vim.api.nvim_buf_add_highlight(buf, ns, group, i, 2, #line + 2)
    end
  end

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'cursor', row = 1, col = 0,
    width = width, height = math.min(display_lines + 2, math.max(1, vim.o.lines - 4)),
    style = 'minimal', border = 'rounded', title = title, title_pos = 'center',
  })
  vim.wo[win].wrap = true
  vim.wo[win].breakindent = true
  local winhighlight = 'NormalFloat:Normal'
  if group then
    winhighlight = winhighlight .. ',FloatBorder:' .. group .. ',FloatTitle:' .. group
  end
  vim.wo[win].winhighlight = winhighlight
  local function close()
    if vim.api.nvim_win_is_valid(win) then vim.api.nvim_win_close(win, true) end
  end
  vim.keymap.set('n', 'q', close, { buffer = buf, nowait = true, desc = 'Close cell popup' })
  vim.keymap.set('n', '<Esc>', close, { buffer = buf, nowait = true, desc = 'Close cell popup' })
end

---Return the section at the cursor and its index (or the first section before it).
---@return table?, integer?, table?
local function current_section()
  local bufnr = vim.api.nvim_get_current_buf()
  if vim.bo[bufnr].filetype ~= 'enhance-results' then return end
  local sections = result_state.get(bufnr, 'enhance_result_sections')
  local ok = sections ~= nil
  if not ok or #sections == 0 then return end
  local line = vim.api.nvim_win_get_cursor(0)[1]
  local index = 0
  for i, section in ipairs(sections) do
    if line < section.header_line then break end
    index = i
  end
  return sections[index], index, sections
end

---Move to the next/previous result set or column in a results buffer.
---@param kind 'set'|'column'
---@param direction integer -1 or 1
function M.navigate(kind, direction)
  local section, index, sections = current_section()
  if not sections then return end
  local cursor = vim.api.nvim_win_get_cursor(0)

  if kind == 'set' then
    local target_idx = index == 0 and (direction > 0 and 1 or #sections)
      or (index - 1 + direction) % #sections + 1
    local target = sections[target_idx]
    local line = target.row_lines[1] or target.header_line
    local col = target.row_lines[1] and 2 or 0
    vim.api.nvim_win_set_cursor(0, { line, col })
    return
  end
  -- The status line sits before the first section. Right enters its table.
  if not section and direction > 0 then section = sections[1] end
  if not section or not section.row_lines[1] then return end

  local current_row = 0
  for row_idx, line in ipairs(section.row_lines) do
    if line > cursor[1] then break end
    current_row = row_idx
  end
  if kind ~= 'column' then return end
  local line = section.row_lines[math.max(1, current_row)]
  local row = (result_state.get(0, 'enhance_result_rows') or {})[line]
  if type(row) ~= 'table' or #row.widths == 0 then return end
  local col_index = 0
  if current_row > 0 then
    for i = 1, #row.widths do
      local start_col = column_range(row.byte_widths or row.widths, i)
      if cursor[2] < start_col then break end
      col_index = i
    end
  end
  local target_col = col_index + direction
  if target_col < 1 then target_col = #row.widths end
  if target_col > #row.widths then target_col = 1 end
  local start_col = column_range(row.byte_widths or row.widths, target_col)
  vim.api.nvim_win_set_cursor(0, { line, start_col })
end

---Copy to both Neovim's unnamed register and the system clipboard.
---@param text string
local function copy_text(text)
  vim.fn.setreg('"', text)
  local ok = pcall(vim.fn.setreg, '+', text)
  if not ok then
    vim.notify("System clipboard unavailable; copied to the unnamed register", vim.log.levels.WARN)
  end
end

---Copy the complete value under the cursor (including text hidden by truncation).
function M.copy_cell()
  local row = current_result_row()
  if not row then
    vim.notify("Place the cursor on a result data row", vim.log.levels.WARN)
    return
  end

  local col = vim.api.nvim_win_get_cursor(0)[2]
  for i = 1, #row.widths do
    local start_col, end_col = column_range(row.byte_widths or row.widths, i)
    if col >= start_col and col < end_col then
      local value = row.values[i]
      copy_text((value == nil or value == vim.NIL) and 'NULL' or tostring(value))
      return
    end
  end
  vim.notify("Place the cursor inside a result cell", vim.log.levels.WARN)
end

---Copy all full cell values on the current result row as tab-separated text.
function M.copy_row()
  local row = current_result_row()
  if not row then
    vim.notify("Place the cursor on a result data row", vim.log.levels.WARN)
    return
  end

  local values = {}
  for i = 1, #row.widths do
    local value = row.values[i]
    values[i] = (value == nil or value == vim.NIL) and 'NULL' or tostring(value)
  end
  copy_text(table.concat(values, '\t'))
end

---Copy the current table as TSV with full cell values, headers and row numbers.
function M.copy_result_set()
  local section = current_section()
  if not section or not section.headers or #section.headers == 0 then
    vim.notify('Place the cursor in a result set with columns', vim.log.levels.WARN)
    return
  end

  local function tsv(value)
    value = (value == nil or value == vim.NIL) and 'NULL' or tostring(value)
    if value:find('[\t\r\n]') then
      return '"' .. value:gsub('"', '""') .. '"'
    end
    return value
  end
  local lines = { '#\t' .. table.concat(section.headers, '\t') }
  for row_idx, row in ipairs(section.rows or {}) do
    local values = { tostring(row_idx) }
    for col = 1, #section.headers do
      values[#values + 1] = tsv(row[col])
    end
    lines[#lines + 1] = table.concat(values, '\t')
  end
  copy_text(table.concat(lines, '\n'))
end

---Save query buffer from results buffer (called via :w abbreviation)
function M._save_query_from_results()
  local explorer = require('enhance.explorer')

  -- Get the currently visible editor buffer (not the associated query buffer)
  local query_bufnr = explorer.get_current_editor_buffer()
  if not query_bufnr or not vim.api.nvim_buf_is_valid(query_bufnr) then
    vim.notify("No query buffer visible in editor", vim.log.levels.WARN)
    return
  end

  -- Get query buffer filepath
  local query_filepath = vim.api.nvim_buf_get_name(query_bufnr)
  if not query_filepath or query_filepath == "" then
    vim.notify("Query buffer has no file", vim.log.levels.WARN)
    return
  end

  -- Check if it's a tmp file (needs save prompt) or saved query (direct save)
  local is_tmp = explorer.is_tmp_file(query_filepath)

  if is_tmp then
    -- Switch to query buffer and trigger save (will show prompt)
    local query_win = vim.fn.bufwinid(query_bufnr)
    if query_win ~= -1 then
      vim.api.nvim_set_current_win(query_win)
    end
    vim.cmd('write')
  else
    -- It's already a saved query, write it properly to update buffer state
    vim.api.nvim_buf_call(query_bufnr, function()
      vim.cmd('write!')  -- Use write! to force overwrite
    end)
  end
end



---Custom line number function for statuscolumn
---Uses buffer-local mapping to show row numbers only for data rows
---Each result set has its own numbering (1, 2, 3...)
---Every 5th line gets a different highlight color
---@return string Line number text with highlight
function M._line_number()
  local line = vim.v.lnum
  local bufnr = vim.api.nvim_get_current_buf()

  -- Get line number mapping from buffer variable
  local mapping = result_state.get(bufnr, 'enhance_line_numbers')
  local ok = mapping ~= nil
  if not ok or not mapping then
    return ""
  end

  -- Check if this line has a row number
  local row_num = mapping[line]
  if not row_num then
    return ""
  end

  -- Get config for highlight groups
  local config = require("enhance").get_config()
  local hl_group

  -- Every 5th line gets accent color
  if row_num % 5 == 0 then
    hl_group = (config.status_line and config.status_line.highlights and config.status_line.highlights.line_number_accent) or "EnhanceLineNumberAccent"
  else
    hl_group = (config.status_line and config.status_line.highlights and config.status_line.highlights.line_number) or "EnhanceLineNumber"
  end

  -- Return with highlight: %#HighlightGroup#text
  return string.format("%%#%s#%4d ", hl_group, row_num)
end

---Apply error highlighting to error messages
---@param bufnr number Buffer number
---@param config table Plugin configuration
---@param metadata table? Execution metadata with statement_results
function M.apply_error_highlighting(bufnr, config, metadata)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- Create namespace for error highlights
  local ns_id = vim.api.nvim_create_namespace('enhance_error_highlight')

  -- Get all lines in buffer
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- Data-driven approach: Use metadata.statement_results to determine what to highlight
  if metadata and metadata.statement_results then
    -- Check if we have a single error result (Scenario 6 case)
    if #metadata.statement_results == 1 and metadata.statement_results[1].error then
      -- Single error result: highlight everything after the status line (line 0) and separator (line 1)
      for line_num = 2, #lines - 1 do
        vim.api.nvim_buf_add_highlight(
          bufnr,
          ns_id,
          'EnhanceError',
          line_num,
          0,
          -1
        )
      end
      return
    end
    -- Find all "Result Set X/Y" lines and check if statement X has error flag
    for line_num = 0, #lines - 1 do
      local line = lines[line_num + 1]  -- Lua is 1-indexed
      local result_set_num = line and line:match("^Result Set (%d+)/%d+")

      if result_set_num then
        local stmt_idx = tonumber(result_set_num)
        local statement = metadata.statement_results[stmt_idx]

        -- If this statement has error flag, highlight this result set
        if statement and statement.error then
          -- Highlight from line AFTER "Result Set X/Y" header until next "Result Set" or end
          -- (Skip the header line to preserve its special highlighting)
          local section_start = line_num + 1  -- Start after header line
          local section_end = #lines - 1  -- Default to end of buffer

          -- Find next "Result Set" line
          for next_line_num = line_num + 1, #lines - 1 do
            local next_line = lines[next_line_num + 1]
            if next_line and next_line:match("^Result Set") then
              section_end = next_line_num - 1  -- Stop before next result set
              break
            end
          end

          -- Highlight this error result set section (excluding header)
          for hl_line_num = section_start, section_end do
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceError',
              hl_line_num,
              0,
              -1
            )
          end
        end
      end
    end
    return
  end

  -- Strategy 3: Fallback - highlight all lines after status line (old behavior)
  local data_start_line = 0
  if config.status_line and config.status_line.enabled and config.status_line.position == 'top' then
    data_start_line = 2  -- Skip status line (2 lines)
  end

  for line_num = data_start_line, #lines - 1 do
    vim.api.nvim_buf_add_highlight(
      bufnr,
      ns_id,
      'EnhanceError',
      line_num,
      0,
      -1
    )
  end
end

---Apply NULL highlighting to result buffer
---@param bufnr number Buffer number
---@param config table Plugin configuration
function M.apply_null_highlighting(bufnr, config)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- Create namespace for NULL highlights
  local ns_id = vim.api.nvim_create_namespace('enhance_null_highlight')
  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)

  -- Structured rows carry actual NULL identity; never infer it from displayed text.
  local rows = result_state.get(bufnr, 'enhance_result_rows')
  local has_rows = rows ~= nil
  if has_rows then
    for line_num, row in pairs(rows) do
      if type(row) == 'table' and row.explicit_nulls then
        for col = 1, #row.widths do
          local value = row.values[col]
          if value == nil or value == vim.NIL then
            local start_col, end_col = column_range(row.byte_widths or row.widths, col)
            vim.api.nvim_buf_add_highlight(bufnr, ns_id, 'EnhanceNull', tonumber(line_num) - 1, start_col, end_col)
          end
        end
      end
    end
  end

  -- Get all lines in buffer
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- Determine data start line based on status line position
  local data_start_line = 0
  if config.status_line and config.status_line.enabled and config.status_line.position == 'top' then
    data_start_line = 2  -- Skip status line (2 lines)
  end

  -- Search for NULL values in each line and highlight them
  for line_num = data_start_line, #lines - 1 do
    local line = lines[line_num + 1]  -- Lua is 1-indexed, nvim is 0-indexed
    local row = has_rows and (rows[line_num + 1] or rows[tostring(line_num + 1)])
    if line and not (type(row) == 'table' and row.explicit_nulls) then
      -- Find all occurrences of " NULL " (with spaces to avoid partial matches)
      local start_pos = 1
      while true do
        local null_start, null_end = line:find(" NULL ", start_pos, true)
        if not null_start then
          break
        end
        -- Highlight the word NULL (excluding surrounding spaces)
        -- null_start points to the space before NULL, so add 1
        -- null_end points to the space after NULL, so subtract 1
        vim.api.nvim_buf_add_highlight(
          bufnr,
          ns_id,
          'EnhanceNull',
          line_num,
          null_start,  -- Start at space before NULL
          null_end - 1  -- End before space after NULL
        )
        start_pos = null_end + 1
      end
    end
  end
end

---Apply JSON highlighting to detected JSON columns
---@param bufnr number Buffer number
---@param config table Plugin configuration
---@param json_columns table<number, boolean>|table<number, table<number, boolean>> Map of column_index -> is_json_column, or array of such maps for multiple result sets
---@param metadata table? Metadata containing parsed_result info
function M.apply_json_highlighting(bufnr, config, json_columns, metadata)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- Create namespace for JSON highlights
  local ns_id = vim.api.nvim_create_namespace('enhance_json_highlight')
  vim.api.nvim_buf_clear_namespace(bufnr, ns_id, 0, -1)

  -- Rendered widths, rather than pipe scanning, locate JSON values even when
  -- the original value contains pipes or has been shortened for display.
  if metadata and metadata.result_rows then
    local offset = config.status_line and config.status_line.enabled
      and config.status_line.position == 'top' and 2 or 0
    for line_num, row in pairs(metadata.result_rows) do
      for col, is_json in pairs(row.json_columns or {}) do
        if is_json and json_utils.is_json(row.values[col]) then
          local start_col, end_col = column_range(row.byte_widths or row.widths, col)
          vim.api.nvim_buf_add_highlight(bufnr, ns_id, 'EnhanceJsonCell', line_num + offset - 1, start_col, end_col)
        end
      end
    end
    return
  end

  -- Get all lines in buffer
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- Check if we have multiple result sets
  local is_multiple = metadata and metadata.parsed_result and metadata.parsed_result.multiple_results

  if is_multiple then
    -- Handle multiple result sets - find each table and apply its JSON columns
    M._apply_json_highlighting_multiple(bufnr, ns_id, lines, json_columns, config)
  else
    -- Handle single result set (backward compatibility)
    M._apply_json_highlighting_single(bufnr, ns_id, lines, json_columns, config)
  end
end

---Apply JSON highlighting for a single result set
---@param bufnr number Buffer number
---@param ns_id number Namespace ID
---@param lines string[] Buffer lines
---@param json_columns table<number, boolean> Map of column_index -> is_json_column
---@param config table Plugin configuration
function M._apply_json_highlighting_single(bufnr, ns_id, lines, json_columns, config)
  -- Determine data start line based on status line position
  local data_start_line = 0
  if config.status_line and config.status_line.enabled and config.status_line.position == 'top' then
    data_start_line = 4  -- Skip status line (2 lines) + header (1 line) + separator (1 line)
  else
    data_start_line = 2  -- Skip header + separator
  end

  -- Apply highlighting to JSON cells in data rows
  M._highlight_json_cells(bufnr, ns_id, lines, json_columns, data_start_line, #lines - 1)
end

---Apply JSON highlighting for multiple result sets
---@param bufnr number Buffer number
---@param ns_id number Namespace ID
---@param lines string[] Buffer lines
---@param json_columns_array table<number, table<number, boolean>> Array of JSON column maps
---@param config table Plugin configuration
function M._apply_json_highlighting_multiple(bufnr, ns_id, lines, json_columns_array, config)
  -- Find all "Result Set X/Y" headers to determine table boundaries
  local result_set_indices = {}
  for line_num = 0, #lines - 1 do
    local line = lines[line_num + 1]
    if line and line:match("^Result Set %d+/%d+") then
      table.insert(result_set_indices, line_num)
    end
  end

  -- For each result set, find its table and apply JSON highlighting
  for i, json_columns in ipairs(json_columns_array) do
    local result_set_line = result_set_indices[i]
    if result_set_line then
      -- Find the table separator line (starts with | -)
      local separator_line = nil
      for line_num = result_set_line + 1, #lines - 1 do
        local line = lines[line_num + 1]
        if line and line:match("^| %-") then
          separator_line = line_num
          break
        end
      end

      if separator_line then
        -- Data starts after separator
        local data_start = separator_line + 1

        -- Data ends at next "Result Set" header or end of buffer
        local data_end = #lines - 1
        if result_set_indices[i + 1] then
          data_end = result_set_indices[i + 1] - 1
        end

        -- Apply highlighting to this result set's table
        M._highlight_json_cells(bufnr, ns_id, lines, json_columns, data_start, data_end)
      end
    end
  end
end

---Helper function to highlight JSON cells in a range of lines
---@param bufnr number Buffer number
---@param ns_id number Namespace ID
---@param lines string[] Buffer lines
---@param json_columns table<number, boolean> Map of column_index -> is_json_column
---@param start_line number Start line (0-indexed)
---@param end_line number End line (0-indexed)
function M._highlight_json_cells(bufnr, ns_id, lines, json_columns, start_line, end_line)
  for line_num = start_line, end_line do
    local line = lines[line_num + 1]  -- Lua is 1-indexed, nvim is 0-indexed
    if line and line:match("|") and not line:match("^| %-") then  -- Skip separator lines
      -- Split line by pipes to get cells
      local cells = {}
      local cell_positions = {}
      local current_pos = 1

      -- Find all pipe positions and extract cells
      for cell in line:gmatch("([^|]+)") do
        local pipe_pos = line:find("|", current_pos, true)
        if pipe_pos then
          table.insert(cells, cell)
          table.insert(cell_positions, { start = current_pos, finish = pipe_pos - 1 })
          current_pos = pipe_pos + 1
        end
      end

      -- Add the last cell after the final pipe (if any)
      if current_pos <= #line then
        local last_cell = line:sub(current_pos)
        table.insert(cells, last_cell)
        -- Find the trailing pipe position (if exists) to exclude it from highlighting
        local trailing_pipe_pos = line:find("|%s*$")
        local cell_end = trailing_pipe_pos and (trailing_pipe_pos - 1) or #line
        table.insert(cell_positions, { start = current_pos, finish = cell_end })
      end

      -- Apply highlighting to JSON columns
      -- cells[1] is empty (before first pipe), so data columns start at cells[2]
      for col_idx, cell in ipairs(cells) do
        local data_col_idx = col_idx - 1  -- Adjust for leading empty cell
        if data_col_idx > 0 and json_columns[data_col_idx] and cell_positions[col_idx] then
          local pos = cell_positions[col_idx]
          vim.api.nvim_buf_add_highlight(
            bufnr,
            ns_id,
            'EnhanceJsonCell',
            line_num,
            pos.start - 1,  -- 0-indexed
            pos.finish      -- 0-indexed, exclusive end
          )
        end
      end
    end
  end
end

---Apply highlighting to "Result Set X/Y" headers
---@param bufnr number Buffer number
---@param config table Plugin configuration
function M.apply_result_set_highlighting(bufnr, config)
  if not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end

  -- Create namespace for result set header highlights
  local ns_id = vim.api.nvim_create_namespace('enhance_result_set_headers')

  -- Get all lines in buffer
  local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)

  -- Find and highlight "Result Set X/Y" lines
  for line_num = 0, #lines - 1 do
    local line = lines[line_num + 1]  -- Lua is 1-indexed
    if line and line:match("^Result Set") then
      -- Pattern: "Result Set X/Y" with optional "| Rows: N"
      -- We want: "Result Set " (blue) + "X/Y" (green) + " | Rows:" (blue) + " N" (green)

      -- Find "Result Set " and the X/Y part
      local result_set_end = line:find(" ", 11)  -- Find space after "Result Set"
      if not result_set_end then
        result_set_end = 11  -- "Result Set " is 11 chars
      end

      -- Highlight "Result Set " (label)
      vim.api.nvim_buf_add_highlight(
        bufnr,
        ns_id,
        'EnhanceStatusLabel',
        line_num,
        0,
        result_set_end
      )

      -- Find first pipe position to know where X/Y ends
      local first_pipe_pos = line:find("|")

      if first_pipe_pos then
        -- Highlight "X/Y " part (value) - from after "Result Set " to before first pipe
        vim.api.nvim_buf_add_highlight(
          bufnr,
          ns_id,
          'EnhanceStatusValue',
          line_num,
          result_set_end,
          first_pipe_pos - 1
        )

        -- Pattern: "Result Set X/Y | Rows: N | XX.XXms" or "Result Set X/Y | Rows: N" or "Result Set X/Y | XX.XXms"
        -- We need to handle Rows (if present) and elapsed time (if present)
        -- Order: Rows BEFORE elapsed time

        -- Find "Rows:" label (if present)
        local rows_start = line:find("Rows:", first_pipe_pos)

        if rows_start then
          -- Check if there's elapsed time after "Rows:"
          local second_pipe_pos = line:find("|", rows_start)

          if second_pipe_pos then
            -- Pattern: "Result Set X/Y | Rows: N | XX.XXms"
            -- Highlight "| Rows:" (label)
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusLabel',
              line_num,
              first_pipe_pos - 1,
              rows_start + 4  -- "Rows:" is 5 chars, so +4 from start
            )

            -- Highlight row count value (N)
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusValue',
              line_num,
              rows_start + 5,  -- After "Rows:"
              second_pipe_pos - 1
            )

            -- Highlight " | " before elapsed time (label)
            -- second_pipe_pos is 1-indexed from line:find(), so convert to 0-indexed
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusLabel',
              line_num,
              second_pipe_pos - 2,  -- Start of " | " (space before pipe)
              second_pipe_pos + 1   -- End after " | " (exclusive)
            )

            -- Highlight elapsed time value (XX.XXms)
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusValue',
              line_num,
              second_pipe_pos + 1,  -- Start after " | "
              #line
            )
          else
            -- Pattern: "Result Set X/Y | Rows: N" (no elapsed time)
            -- Highlight "| Rows:" part (label)
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusLabel',
              line_num,
              first_pipe_pos - 1,
              rows_start + 4  -- "Rows:" is 5 chars, so +4 from start
            )

            -- Highlight the number part (value) - everything after "Rows:"
            vim.api.nvim_buf_add_highlight(
              bufnr,
              ns_id,
              'EnhanceStatusValue',
              line_num,
              rows_start + 5,  -- After "Rows:"
              #line
            )
          end
        else
          -- Pattern: "Result Set X/Y | XX.XXms" (elapsed time only, no Rows)
          -- Highlight "| " (label)
          vim.api.nvim_buf_add_highlight(
            bufnr,
            ns_id,
            'EnhanceStatusLabel',
            line_num,
            first_pipe_pos - 1,
            first_pipe_pos + 1  -- "| "
          )

          -- Highlight elapsed time value (XX.XXms)
          vim.api.nvim_buf_add_highlight(
            bufnr,
            ns_id,
            'EnhanceStatusValue',
            line_num,
            first_pipe_pos + 1,
            #line
          )
        end
      else
        -- No pipe, highlight X/Y part as value
        vim.api.nvim_buf_add_highlight(
          bufnr,
          ns_id,
          'EnhanceStatusValue',
          line_num,
          result_set_end,
          #line
        )
      end
    end
  end
end

-- Expose for testing
M._setup_keymaps = M.setup_keymaps
M._build_result_sections = build_result_sections
M._apply_null_highlighting = M.apply_null_highlighting
M._apply_json_highlighting = M.apply_json_highlighting
M._apply_result_set_highlighting = M.apply_result_set_highlighting

M._status_line = generate_status_line

M._line_numbers = build_line_number_mapping

return M
