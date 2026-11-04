describe('result buffer render ownership', function()
  it('clears JSON metadata and ignores highlights scheduled by an older render', function()
    local results = require('enhance.results')
    local old_explorer, old_schedule, old_notify = package.loaded['enhance.explorer'], vim.schedule, vim.notify
    local old_error = results.apply_error_highlighting
    local previous_buf = vim.api.nvim_get_current_buf()
    local query = vim.api.nvim_create_buf(false, true)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'enhance-results'
    local queued, error_calls = {}, 0
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return buf end,
      associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      refresh_explorer = function() end,
    }
    vim.schedule = function(fn) queued[#queued + 1] = fn end
    vim.notify = function() end
    results.apply_error_highlighting = function() error_calls = error_calls + 1 end
    local connection = { type = 'sqlite', name = 'test' }
    local base = { execution_time = 1, row_count = 1, connection_name = 'test',
      db_type = 'sqlite', timestamp = '12:00:00' }
    local ok, err = pcall(function()
      local first = vim.tbl_extend('force', base, { is_error = true,
        parsed_result = { headers = { 'payload' }, rows = { { '{"a":1}' } } } })
      results.display({ '| payload |', '| ------- |', '| {"a":1} |' }, connection, query, first)
      local old_callbacks = vim.list_extend({}, queued)
      assert.is_true((require('enhance.result_state').get(buf, 'enhance_parsed_result') ~= nil))
      results.display({ 'Query Execution Failed' }, connection, query, base)
      assert.is_false((require('enhance.result_state').get(buf, 'enhance_parsed_result') ~= nil))
      assert.is_false((require('enhance.result_state').get(buf, 'enhance_json_columns') ~= nil))
      for _, callback in ipairs(old_callbacks) do callback() end
      assert.equals(0, error_calls)
    end)
    results.apply_error_highlighting = old_error
    package.loaded['enhance.explorer'], vim.schedule, vim.notify = old_explorer, old_schedule, old_notify
    vim.api.nvim_win_set_buf(0, previous_buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.api.nvim_buf_delete(query, { force = true })
    if not ok then error(err) end
  end)
end)

describe('result set header colors', function()
  it('colors rendered headers for one statement and clears them on buffer reuse', function()
    local results = require('enhance.results')
    local old_explorer, old_enhance = package.loaded['enhance.explorer'], package.loaded['enhance']
    local old_schedule, old_notify = vim.schedule, vim.notify
    local previous_buf = vim.api.nvim_get_current_buf()
    local query = vim.api.nvim_create_buf(false, true)
    local buf = vim.api.nvim_create_buf(false, true)
    local queued = {}
    local config = { status_line = { enabled = true, position = 'top', highlights = {
      label = 'EnhanceStatusLabel', value = 'EnhanceStatusValue', separator = 'EnhanceStatusSeparator',
    } }, ui = { results_position = 'split' } }
    package.loaded['enhance'] = { get_config = function() return config end, setup_highlights = function() end }
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return buf end,
      associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      refresh_explorer = function() end,
    }
    vim.schedule = function(fn) queued[#queued + 1] = fn end
    vim.notify = function() end
    local metadata = { execution_time = 1, row_count = 0, statement_count = 1,
      connection_name = 'test', db_type = 'sqlite', timestamp = '12:00:00' }
    local ns = vim.api.nvim_create_namespace('enhance_result_set_headers')
    local function marks()
      return vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, { details = true })
    end
    local ok, err = pcall(function()
      results.display({ 'Result Set 1/2', '', 'Result Set 2/2' },
        { type = 'sqlite', name = 'test' }, query, metadata)
      for _, callback in ipairs(queued) do callback() end
      assert.is_true(#marks() >= 4, 'both result set headers should have label and value colors')
      queued = {}
      results.display({ 'No results' }, { type = 'sqlite', name = 'test' }, query, metadata)
      for _, callback in ipairs(queued) do callback() end
      assert.equals(0, #marks(), 'old result set header colors should not survive buffer reuse')
    end)
    package.loaded['enhance.explorer'], package.loaded['enhance'] = old_explorer, old_enhance
    vim.schedule, vim.notify = old_schedule, old_notify
    vim.api.nvim_win_set_buf(0, previous_buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    vim.api.nvim_buf_delete(query, { force = true })
    if not ok then error(err) end
  end)
end)

describe('message buffers', function()
  it('reuses one message buffer instead of leaking a new one per message', function()
    local results = require('enhance.results')
    local saved = { package.loaded['enhance.explorer'], vim.schedule }
    package.loaded['enhance.explorer'] = {
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      set_results_window = function() end,
    }
    vim.schedule = function() end
    local before = #vim.api.nvim_list_bufs()
    results.display_message({ 'first' }, false)
    local first = vim.api.nvim_get_current_buf()
    results.display_message({ 'second' }, true)
    local second = vim.api.nvim_get_current_buf()
    package.loaded['enhance.explorer'], vim.schedule = saved[1], saved[2]
    assert.equals(first, second)
    assert.same({ 'second' }, vim.api.nvim_buf_get_lines(second, 0, -1, false))
    assert.is_false(vim.bo[second].modifiable)
    assert.is_true(#vim.api.nvim_list_bufs() <= before + 1)
  end)
end)

describe(':w in a results buffer', function()
  it('saves the query buffer through BufWriteCmd, without a command-line abbreviation', function()
    local results = require('enhance.results')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, '[enhance-results] write-spec')
    results.setup_keymaps(buf)
    assert.equals('acwrite', vim.bo[buf].buftype)
    local saved, called = results._save_query_from_results, 0
    results._save_query_from_results = function() called = called + 1 end
    vim.api.nvim_buf_call(buf, function() vim.cmd('write') end)
    results._save_query_from_results = saved
    assert.equals(1, called)
    assert.equals('', vim.fn.maparg('w', 'c', true))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('results cursor line', function()
  it('accents every 5th data row and leaves winhighlight alone while the accent is unchanged', function()
    local results = require('enhance.results')
    local result_state = require('enhance.result_state')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'h', '1', '2', '3', '4', '5', '6' })
    local win = vim.api.nvim_open_win(buf, true, { relative = 'editor', row = 0, col = 0, width = 20, height = 7 })
    result_state.set(buf, 'enhance_line_numbers', { [2] = 1, [3] = 2, [4] = 3, [5] = 4, [6] = 5, [7] = 6 })
    results.setup_dynamic_cursorline(buf, win)
    -- count writes to 'winhighlight' (OptionSet doesn't fire inside the CursorMoved autocmd)
    local real_wo, sets = vim.wo, 0
    vim.wo = setmetatable({}, { __index = function(_, w)
      return setmetatable({}, {
        __index = function(_, k) return real_wo[w][k] end,
        __newindex = function(_, k, v) if k == 'winhighlight' then sets = sets + 1 end real_wo[w][k] = v end,
      })
    end })
    local function go(line)
      vim.api.nvim_win_set_cursor(win, { line, 0 })
      vim.api.nvim_exec_autocmds('CursorMoved', { buffer = buf })
    end
    go(2); go(3); go(4)
    assert.equals('CursorLine:EnhanceCursorLine', vim.wo[win].winhighlight)
    go(6)
    assert.equals('CursorLine:EnhanceCursorLineAccent', vim.wo[win].winhighlight)
    go(7)
    vim.wo = real_wo
    assert.equals('CursorLine:EnhanceCursorLine', vim.wo[win].winhighlight)
    assert.equals(2, sets)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('quitting with results open', function()
  it(':qa is not blocked by results buffers (they never hold unsaved changes)', function()
    local results = require('enhance.results')
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, '[enhance-results] quit-spec')
    vim.bo[buf].filetype = 'enhance-results'
    results.setup_keymaps(buf)
    assert.is_false(vim.bo[buf].modified)
    vim.bo[buf].modifiable = true
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'new rows' })
    vim.bo[buf].modifiable = false
    vim.api.nvim_exec_autocmds('QuitPre', {})
    assert.is_false(vim.bo[buf].modified)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)
