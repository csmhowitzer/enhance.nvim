-- enhance.nvim - Result Formatter
-- Formats parsed database results into consistent table display

local M = {}

---Default formatting configuration
---@class FormatterConfig
---@field max_column_width number Maximum width for any column (default: 50)
---@field min_column_width number Minimum width for any column (default: 3)
---@field null_display string How to display NULL values (default: "NULL")
---@field truncate_indicator string Indicator for truncated values (default: "...")
---@field separator string Column separator (default: " | ")
---@field header_separator_char string Character for header separator line (default: "-")

---@type FormatterConfig
local default_config = {
  max_column_width = 50,
  min_column_width = 3,
  null_display = "NULL",
  truncate_indicator = "...",
  separator = " | ",
  header_separator_char = "-",
}

---Keep physical result rows on one screen line; retain raw values in row_map.
local function display_value(value)
  return tostring(value):gsub("\r\n", "\\n"):gsub("\n", "\\n")
    :gsub("\r", "\\r"):gsub("\t", "\\t"):gsub('%z', '\\0')
end

---Calculate optimal column widths based on data
---@param headers string[] Column headers
---@param rows string[][] Data rows
---@param config FormatterConfig Configuration
---@param column_types string[]? Known result-column types
---@return number[] Column widths
local function calculate_column_widths(headers, rows, config, column_types)
  local widths = {}
  
  -- Initialize with header widths
  for i, header in ipairs(headers) do
    widths[i] = vim.fn.strdisplaywidth(header)
  end
  
  -- Check data rows for wider values
  for _, row in ipairs(rows) do
    for i, cell in ipairs(row) do
      if widths[i] then
        local displayed = display_value((cell == nil or cell == vim.NIL) and config.null_display or cell)
        local cell_width = vim.fn.strdisplaywidth(displayed)
        if cell_width > widths[i] then
          widths[i] = cell_width
        end
      end
    end
  end

  -- A toggleable type row must fit without shifting any result columns.
  for i, type_name in ipairs(column_types or {}) do
    if widths[i] then widths[i] = math.max(widths[i], vim.fn.strdisplaywidth(type_name)) end
  end
  
  -- Apply min/max constraints
  for i = 1, #widths do
    -- The data cap must not hide a complete column name or a visible type label.
    widths[i] = math.max(config.min_column_width, vim.fn.strdisplaywidth(headers[i]),
      column_types and column_types[i] and vim.fn.strdisplaywidth(column_types[i]) or 0,
      math.min(config.max_column_width, widths[i]))
  end
  
  return widths
end

---Truncate a value to fit within width
---@param value string Value to truncate
---@param width number Target width
---@param indicator string Truncation indicator
---@return string Truncated value
local function truncate_value(value, width, indicator)
  if vim.fn.strdisplaywidth(value) <= width then
    return value
  end

  local indicator_width = vim.fn.strdisplaywidth(indicator)
  local limit = width - indicator_width
  if limit < 0 then
    value, limit, indicator = indicator, width, ''
  end

  local prefix = ''
  for i = 1, vim.fn.strchars(value) do
    local candidate = vim.fn.strcharpart(value, 0, i)
    if vim.fn.strdisplaywidth(candidate) > limit then break end
    prefix = candidate
  end
  return prefix .. indicator
end

---Pad a value to fit within width
---@param value string Value to pad
---@param width number Target width
---@return string Padded value
local function pad_value(value, width)
  local padding = width - vim.fn.strdisplaywidth(value)
  if padding <= 0 then
    return value
  end
  return value .. string.rep(" ", padding)
end

---Format a single row
---@param row string[] Row data
---@param widths number[] Column widths
---@param config FormatterConfig Configuration
---@return string Formatted row
local function format_row(row, widths, config)
  local cells = {}
  local byte_widths = {}

  -- Iterate over all columns (based on widths, not row length)
  for i = 1, #widths do
    local width = widths[i] or config.min_column_width
    local cell = row[i]

    -- Empty text is a value; only absent/explicit NULL cells use null_display.
    local value
    if cell == nil or cell == vim.NIL then
      value = config.null_display
    else
      value = cell
    end

    -- Truncate if needed
    local truncated = truncate_value(display_value(value), width, config.truncate_indicator)

    -- Pad to width
    local padded = pad_value(truncated, width)

    table.insert(cells, padded)
    byte_widths[i] = #padded
  end

  -- Build row with separators, trim trailing space
  local row = config.separator .. table.concat(cells, config.separator) .. config.separator
  return vim.trim(row), byte_widths
end

---Generate header separator line
---@param widths number[] Column widths
---@param config FormatterConfig Configuration
---@return string Separator line
local function generate_separator(widths, config)
  local segments = {}
  
  for _, width in ipairs(widths) do
    table.insert(segments, string.rep(config.header_separator_char, width))
  end

  -- Build separator with pipes, trim trailing space
  local separator = config.separator .. table.concat(segments, config.separator) .. config.separator
  return vim.trim(separator)
end

---Format parsed result into table lines
---@param parsed_result table Parsed result from parser {headers, rows, metadata} or {multiple_results, result_sets, metadata}
---@param user_config FormatterConfig? User configuration overrides
---@return string[] Formatted lines
---@return table<number, table> Data rows by formatted line number
function M.format(parsed_result, user_config)
  -- Check if we have multiple result sets
  if parsed_result.multiple_results and parsed_result.result_sets then
    return M.format_multiple_result_sets(parsed_result.result_sets, user_config)
  end

  -- Merge config
  local config = vim.tbl_deep_extend("force", default_config, user_config or {})

  local headers = parsed_result.headers or {}
  local rows = parsed_result.rows or {}

  -- Handle empty results
  if #headers == 0 then
    return { "No results" }
  end

  -- Calculate column widths
  local widths = calculate_column_widths(headers, rows, config, parsed_result.column_types)
  local explicit_nulls = parsed_result.metadata and parsed_result.metadata.transport == 'helper' or false
  local json_columns = require("enhance.json_detector").detect_json_columns(headers, rows, nil, explicit_nulls)

  local lines = {}
  local row_map = {}

  -- Format header
  local header_line = format_row(headers, widths, config)
  table.insert(lines, header_line)

  -- Add separator
  table.insert(lines, generate_separator(widths, config))

  -- Format data rows
  for row_idx, row in ipairs(rows) do
    local line, byte_widths = format_row(row, widths, config)
    table.insert(lines, line)
    row_map[#lines] = {
      values = row, widths = widths, byte_widths = byte_widths, json_columns = json_columns,
      explicit_nulls = explicit_nulls,
      column_types = parsed_result.column_types,
      rows = rows, headers = headers, row_idx = row_idx,
    }
  end

  return lines, row_map
end

---Format multiple result sets (from multiple SELECT statements)
---@param result_sets table[] Array of result sets, each with {headers, rows, metadata}
---@param user_config FormatterConfig? User configuration overrides
---@return string[] Formatted lines
---@return table<number, table> Data rows by formatted line number
function M.format_multiple_result_sets(result_sets, user_config)
  local config = vim.tbl_deep_extend("force", default_config, user_config or {})
  local all_lines = {}
  local row_map = {}

  for i, result_set in ipairs(result_sets) do
    -- Add "Result Set X/Y" header
    if i > 1 then
      table.insert(all_lines, "") -- Blank line between result sets
    end
    -- same header as multi-statement results: label padded to 15, then "| Rows: N"
    local label = string.format("Result Set %d/%d", i, #result_sets)
    table.insert(all_lines, label .. string.rep(" ", math.max(0, 15 - #label))
      .. string.format("| Rows: %d", #(result_set.rows or {})))
    table.insert(all_lines, "") -- Blank line after header

    -- Format this result set
    local headers = result_set.headers or {}
    local rows = result_set.rows or {}

    if #headers > 0 then
      local widths = calculate_column_widths(headers, rows, config, result_set.column_types)
      local explicit_nulls = result_set.metadata and result_set.metadata.transport == 'helper' or false
      local json_columns = require("enhance.json_detector").detect_json_columns(headers, rows, nil, explicit_nulls)

      -- Format header
      local header_line = format_row(headers, widths, config)
      table.insert(all_lines, header_line)

      -- Add separator
      table.insert(all_lines, generate_separator(widths, config))

      -- Format data rows
      for row_idx, row in ipairs(rows) do
        local line, byte_widths = format_row(row, widths, config)
        table.insert(all_lines, line)
        row_map[#all_lines] = {
          values = row, widths = widths, byte_widths = byte_widths, json_columns = json_columns,
          explicit_nulls = explicit_nulls,
          column_types = result_set.column_types,
          rows = rows, headers = headers, row_idx = row_idx,
        }
      end
    else
      table.insert(all_lines, "No results")
    end
  end

  return all_lines, row_map
end

---Format a single statement result
---@param statement table Statement Result Object
---@param statement_num number Statement number (1-based)
---@param total_statements number Total number of statements
---@param user_config FormatterConfig? User configuration overrides
---@return string[] Formatted lines
---@return table<number, table> Data rows by formatted line number
local function format_single_statement(statement, statement_num, total_statements, user_config)
  local lines = {}
  local row_map = {}

  -- Add "Result Set X/Y | Rows: N | XXms" header if multiple statements
  if total_statements > 1 then
    -- Format: "Result Set X/Y" padded to 15 chars, then " | Rows: N" and/or " | XXms"
    -- This aligns the first pipe with the global status line
    local result_set_label = string.format("Result Set %d/%d", statement_num, total_statements)
    local padded_label = result_set_label .. string.rep(" ", math.max(0, 15 - #result_set_label))

    local header = padded_label
    local has_content = false  -- Track if we've added anything after the label

    -- Add row count to header if this is a table result (BEFORE elapsed time)
    if statement.result_table and statement.rows then
      header = header .. string.format("| Rows: %d", statement.rows)
      has_content = true
    end

    -- Add elapsed time if available (de-batched statements only) (AFTER rows)
    if statement.elapsed and statement.elapsed > 0 then
      -- Use " | " if we already have content (for separation), otherwise "| " (for alignment)
      local separator = has_content and " | " or "| "
      header = header .. string.format("%s%.2fms", separator, statement.elapsed)
    end

    table.insert(lines, header)
    table.insert(lines, "")
  end

  -- Format based on statement type
  if statement.result_table then
    -- SELECT: format table
    local table_lines, table_rows = M.format(
      { headers = statement.result_table.headers, rows = statement.result_table.rows,
        column_types = statement.result_table.column_types, metadata = statement.result_table.metadata },
      user_config
    )
    for line_num, line in ipairs(table_lines) do
      table.insert(lines, line)
      if table_rows and table_rows[line_num] then
        row_map[#lines] = table_rows[line_num]
      end
    end
  elseif statement.message then
    -- INSERT/UPDATE/DELETE/CREATE/DROP/ALTER/ERROR: show message
    -- Split by newlines to handle multi-line messages (e.g., SQL Server errors)
    local message_lines = vim.split(statement.message, "\n", { plain = true, trimempty = false })
    for _, line in ipairs(message_lines) do
      table.insert(lines, line)
    end
  end

  -- No status line at the bottom for multiple statements
  -- (global status line will be added by results.display)

  return lines, row_map
end

---Format multiple statement results
---@param statements table[] Array of Statement Result Objects
---@param user_config FormatterConfig? User configuration overrides
---@return string[] Formatted lines
---@return number Total row count from all table results
---@return table<number, table> Data rows by formatted line number
function M.format_multiple_statements(statements, user_config)
  local all_lines = {}
  local total_rows = 0
  local row_map = {}

  for i, statement in ipairs(statements) do
    local statement_lines, statement_rows = format_single_statement(statement, i, #statements, user_config)

    -- Add statement lines
    for line_num, line in ipairs(statement_lines) do
      table.insert(all_lines, line)
      if statement_rows[line_num] then
        row_map[#all_lines] = statement_rows[line_num]
      end
    end

    -- Count rows from both table results (SELECT) and DML statements (INSERT/UPDATE/DELETE)
    if statement.rows then
      total_rows = total_rows + statement.rows
    end

    -- Add blank line separator between statements (except after last)
    if i < #statements then
      table.insert(all_lines, "")
    end
  end

  return all_lines, total_rows, row_map
end

-- Expose internal functions for testing
M._calculate_column_widths = calculate_column_widths
M._truncate_value = truncate_value
M._pad_value = pad_value
M._format_row = format_row
M._generate_separator = generate_separator
M._format_single_statement = format_single_statement

return M
