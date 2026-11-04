describe('enhance.json_viewer result rows', function()
  local function popup_title(win)
    local title = vim.api.nvim_win_get_config(win).title
    return type(title) == 'table' and title[1][1] or title
  end

  it('opens the original JSON cell in a mixed result set even when display is truncated', function()
    local previous_buf = vim.api.nvim_get_current_buf()
    local buf = vim.api.nvim_create_buf(false, true)
    local viewer = require('enhance.json_viewer')
    local formatter = require('enhance.formatter')
    local json = '{"value":"' .. string.rep('a|b', 30) .. '"}'
    local lines, _, row_map = formatter.format_multiple_statements({
      { message = '✓ Updated 1 row' },
      { result_table = {
        headers = { 'ID', 'metadata' }, rows = { { '1', json }, { '2', 'NULL' } },
        column_types = { 'int', 'nvarchar(max)' },
      }, rows = 2 },
    })

    vim.api.nvim_win_set_buf(0, buf)
    vim.bo[buf].filetype = 'enhance-results'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    require('enhance.result_state').set(buf, 'enhance_result_rows', row_map)
    local data_line
    for line_num, row in pairs(row_map) do
      if row.row_idx == 1 then data_line = line_num end
    end
    vim.api.nvim_win_set_cursor(0, { data_line, 8 })

    local _, value, row_idx, col_idx = viewer._get_current_cell_info()
    assert.equals(json, value)
    assert.equals(1, row_idx)
    assert.equals(2, col_idx)

    viewer.show()
    assert.equals(' JSON View - metadata (nvarchar(max)) (Row 1/2) ', popup_title(0))
    local mappings = {}
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(0, 'n')) do
      mappings[map.lhs:lower()] = true
    end
    for _, lhs in ipairs({ 'n', 'p', 'gh', 'gl' }) do
      assert.is_true(mappings[lhs:lower()], lhs .. ' should work in the JSON viewer')
    end
    local content = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
    assert.is_truthy(content:find(string.rep('a|b', 30), 1, true))

    viewer.close()
    vim.api.nvim_win_set_buf(0, previous_buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('updates the column name and type when navigating JSON rows and columns', function()
    local previous_buf = vim.api.nvim_get_current_buf()
    local buf = vim.api.nvim_create_buf(false, true)
    local viewer = require('enhance.json_viewer')
    local lines, row_map = require('enhance.formatter').format({
      headers = { 'metadata', 'details' },
      rows = {
        { '{"row":1}', '{"other":1}' },
        { '{"row":2}', '{"other":2}' },
      },
      column_types = { 'nvarchar(max)', 'varchar(255)' },
    })
    vim.api.nvim_win_set_buf(0, buf)
    vim.bo[buf].filetype = 'enhance-results'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    require('enhance.result_state').set(buf, 'enhance_result_rows', row_map)
    vim.api.nvim_win_set_cursor(0, { 3, 2 })

    viewer.show()
    assert.equals(' JSON View - metadata (nvarchar(max)) (Row 1/2) ', popup_title(0))
    viewer.navigate_next()
    assert.equals(' JSON View - metadata (nvarchar(max)) (Row 2/2) ', popup_title(0))
    viewer.navigate_next_column()
    assert.equals(' JSON View - details (varchar(255)) (Row 2/2) ', popup_title(0))
    viewer.navigate_prev_column()
    assert.equals(' JSON View - metadata (nvarchar(max)) (Row 2/2) ', popup_title(0))

    viewer.close()
    vim.api.nvim_win_set_buf(0, previous_buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('json viewer navigation lands only on JSON', function()
  local function title()
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local cfg = vim.api.nvim_win_get_config(win)
      if cfg.relative ~= '' and cfg.title then
        return table.concat(vim.tbl_map(function(chunk) return chunk[1] end, cfg.title))
      end
    end
  end

  it('n/p skip NULL, empty and plain-text rows; gl/gh skip columns without JSON in this row', function()
    local previous_buf = vim.api.nvim_get_current_buf()
    local buf = vim.api.nvim_create_buf(false, true)
    local viewer = require('enhance.json_viewer')
    local lines, row_map = require('enhance.formatter').format({
      headers = { 'payload', 'note', 'extra' },
      rows = {
        { '{"row":1}', 'plain', vim.NIL },
        { vim.NIL, 'x', '{"e":2}' },
        { '', 'y', vim.NIL },
        { 'not json', 'z', vim.NIL },
        { '{"row":5}', '{"n":5}', '{"e":5}' },
      },
      column_types = { 'nvarchar(max)', 'nvarchar(50)', 'nvarchar(max)' },
    })
    vim.api.nvim_win_set_buf(0, buf)
    vim.bo[buf].filetype = 'enhance-results'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    require('enhance.result_state').set(buf, 'enhance_result_rows', row_map)
    vim.api.nvim_win_set_cursor(0, { 3, 2 })
    local saved_echo, notes = vim.api.nvim_echo, {}
    vim.api.nvim_echo = function(chunks) notes[#notes + 1] = chunks[1][1] end

    viewer.show()
    assert.matches('payload .*Row 1/5', title())
    viewer.navigate_next()
    assert.matches('payload .*Row 5/5', title(), 'rows 2-4 hold no JSON in this column')
    viewer.navigate_next()
    assert.matches('payload .*Row 1/5', title(), 'wraps around')
    viewer.navigate_prev()
    assert.matches('payload .*Row 5/5', title())
    viewer.navigate_next_column()
    assert.matches('note .*Row 5/5', title())
    viewer.navigate_next_column()
    assert.matches('extra .*Row 5/5', title())
    viewer.navigate_next()
    viewer.navigate_next()
    assert.matches('extra .*Row 5/5', title(), 'row 2 then back to row 5')
    viewer.navigate_prev_column()
    viewer.navigate_prev_column()
    viewer.navigate_next()
    assert.matches('payload .*Row 1/5', title())
    viewer.navigate_next_column()
    assert.matches('payload .*Row 1/5', title(), 'row 1 has JSON only in payload: stays')
    assert.equals('No other JSON in this row', notes[#notes])
    assert.is_nil(table.concat(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(vim.fn.win_getid()), 0, -1, false)):find('Not valid JSON'))

    vim.api.nvim_echo = saved_echo
    viewer.close()
    vim.api.nvim_win_set_buf(0, previous_buf)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('json viewer size', function()
  it('fits small JSON instead of always opening 80x40', function()
    local viewer = require('enhance.json_viewer')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(0, buf)
    vim.bo[buf].filetype = 'enhance-results'
    require('enhance.result_state').set(buf, 'enhance_result_rows', {
      [1] = { values = { '{"a":1}' }, widths = { 10 }, byte_widths = { 10 }, json_columns = { [1] = true },
        rows = { { '{"a":1}' } }, headers = { 'payload' }, row_idx = 1 },
    })
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { '| {"a":1}    |' })
    vim.api.nvim_win_set_cursor(0, { 1, 3 })
    viewer.show()
    local win
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative ~= '' then win = w end
    end
    assert.is_truthy(win, 'viewer opened')
    local cfg = vim.api.nvim_win_get_config(win)
    assert.is_true(cfg.height <= 5, 'height ' .. cfg.height)
    assert.is_true(cfg.width <= 40, 'width ' .. cfg.width)
    viewer.close()
  end)
end)
