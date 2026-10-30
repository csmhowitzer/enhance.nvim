-- Results status in the window bar (default), and the "Running…" bar while a query runs
describe('results window bar', function()
  local results = require('enhance.results')
  local progress = require('enhance.progress')

  local function show(metadata)
    local buf = vim.api.nvim_create_buf(false, true)
    local saved = { package.loaded['enhance.explorer'], vim.schedule, vim.notify }
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return buf end,
      associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      set_results_window = function() end,
      refresh_explorer = function() end,
    }
    vim.schedule = function() end
    vim.notify = function() end
    local query = vim.api.nvim_create_buf(false, true)
    results.display({ '| n |', '| - |', '| 1 |' }, { name = 'Dev', type = 'sqlite' }, query, metadata)
    package.loaded['enhance.explorer'], vim.schedule, vim.notify = saved[1], saved[2], saved[3]
    return buf
  end

  it('with position = winbar, shows the status in the results window bar, not in the buffer', function()
    local config = require('enhance').config
    local saved_position = config.status_line and config.status_line.position
    config.status_line = config.status_line or { enabled = true, highlights = {} }
    config.status_line.position = 'winbar'
    local buf = show({ execution_time = 12.5, row_count = 1, connection_name = 'Dev', db_type = 'sqlite',
      timestamp = '12:00:00' })
    local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    assert.is_nil(text:find('Rows:', 1, true), 'no status lines in the buffer')
    local bar = vim.api.nvim_get_option_value('winbar', { scope = 'local', win = 0 })
    assert.is_truthy(bar:find('Rows: ', 1, true))
    assert.is_truthy(bar:find('12.50ms', 1, true))
    assert.is_truthy(bar:find('%#EnhanceStatusConnection#Dev', 1, true))
    -- nothing from the status is painted onto the result rows (it used to colour the last two)
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(buf, -1, 0, -1, { details = true })) do
      assert.is_falsy((m[4].hl_group or ''):match('^EnhanceStatus'), 'status colour on line ' .. (m[2] + 1))
    end
    -- another buffer in that window: the bar goes
    vim.api.nvim_win_set_buf(0, vim.api.nvim_create_buf(false, true))
    assert.equals('', vim.api.nvim_get_option_value('winbar', { scope = 'local', win = 0 }))
    config.status_line.position = saved_position
  end)

  it('shows Running on <connection> with the elapsed time, then restores the window bar', function()
    local query = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_win_set_buf(0, query)
    vim.api.nvim_set_option_value('winbar', 'mine', { scope = 'local', win = 0 })
    progress.start(query, 'Dev 50%')
    local bar = vim.api.nvim_get_option_value('winbar', { scope = 'local', win = 0 })
    assert.is_truthy(bar:find('Running', 1, true))
    assert.is_truthy(bar:find('Dev 50%%', 1, true), 'a % in the name is escaped')
    assert.is_truthy(bar:find('0.0s', 1, true))
    assert.is_true(progress.is_running(query))
    progress.stop(query)
    assert.is_false(progress.is_running(query))
    assert.equals('mine', vim.api.nvim_get_option_value('winbar', { scope = 'local', win = 0 }))
  end)
end)

describe('re-run and cancel', function()
  local results = require('enhance.results')
  local executor = require('enhance.executor')
  local state = require('enhance.result_state')

  it('r re-runs the same query from the same buffer; <C-c> cancels it', function()
    local query_buf = vim.api.nvim_create_buf(false, true)
    local result_buf = vim.api.nvim_create_buf(false, true)
    results.setup_keymaps(result_buf)
    state.set(result_buf, 'enhance_query_bufnr', query_buf)
    local conn = { name = 'Dev', type = 'sqlite' }
    local saved_execute, saved_cancel = executor.execute, executor.cancel_query
    local ran, cancelled
    executor.last_run[query_buf] = { connection = conn, query = 'SELECT 1 -- selection' }
    executor.execute = function(c, q, b) ran = { c, q, b } end
    executor.cancel_query = function(b) cancelled = b end
    local maps = {}
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(result_buf, 'n')) do maps[m.lhs] = m end
    maps['r'].callback()
    maps['<C-C>'].callback()
    executor.execute, executor.cancel_query = saved_execute, saved_cancel
    assert.same({ conn, 'SELECT 1 -- selection', query_buf }, ran)
    assert.equals(query_buf, cancelled)
  end)

  it('remembers the last query per buffer when executing', function()
    local buf = vim.api.nvim_create_buf(false, true)
    local saved = executor.execute_sqlite
    executor.execute_sqlite = function() end
    executor.execute({ name = 'L', type = 'sqlite', path = ':memory:' }, 'SELECT 2', buf)
    executor.execute_sqlite = saved
    require('enhance.progress').stop(buf)
    assert.equals('SELECT 2', executor.last_run[buf].query)
  end)
end)
