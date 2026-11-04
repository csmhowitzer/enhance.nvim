-- R-B4: a run that returns rows and then fails shows the error first and paints only the error lines.
describe('partial failure display', function()
  local executor = require('enhance.executor')
  local saved

  before_each(function()
    saved = { package.loaded['enhance.helper_runner'], package.loaded['enhance.explorer'], vim.notify }
    vim.notify = function() end
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return nil end, associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      set_results_window = function() end, refresh_explorer = function() end,
      is_open = function() return false end,
    }
  end)
  after_each(function()
    package.loaded['enhance.helper_runner'], package.loaded['enhance.explorer'], vim.notify = saved[1], saved[2], saved[3]
    executor._forget_query()
  end)

  local function painted(buf)
    local ns = vim.api.nvim_create_namespace('enhance_error_highlight')
    local out = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buf, ns, 0, -1, {})) do out[mark[2] + 1] = true end
    return out
  end

  it('errors come first, only they are red, and the rows below still map to their cells', function()
    local callback
    package.loaded['enhance.helper_runner'] = { new = function()
      return { run = function(_, _, _, cb) callback = cb end, cancel = function() end }
    end }
    local query = vim.api.nvim_create_buf(false, true)
    executor.execute({ name = 'Dev', type = 'sqlserver', server = 'h', database = 'd' }, 'SELECT …; RAISERROR', query)
    callback({ ok = false, duration_ms = 1, affected_rows = vim.NIL, messages = {},
      errors = { { kind = 'sql_error', message = 'Divide by zero error encountered.', number = 8134 } },
      parsed_result = { headers = { 'id' }, rows = { { '1' }, { '2' } } } })
    local buf = require('enhance.pairing').results_for(query)
    vim.wait(100, function() return next(painted(buf)) ~= nil end, 5)
    local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    local error_line, row_line
    for i, line in ipairs(lines) do
      if line:find('Divide by zero', 1, true) then error_line = i end
      if line:match('^|%s*2%s*|') then row_line = i end
    end
    assert.is_truthy(error_line and row_line and error_line < row_line, 'the error is above the rows')
    local red = painted(buf)
    assert.is_true(red[error_line])
    assert.is_nil(red[row_line], 'result rows are never painted red')
    local mapped = require('enhance.result_state').get(buf, 'enhance_result_rows')[row_line]
    assert.equals('2', mapped and mapped.values[1], 'cell lookups follow the shifted rows')
  end)

  it('a single failure is painted from the first line after the status line, wherever it is', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Query Execution Failed', 'boom', 'status', 'line' })
    require('enhance.results').apply_error_highlighting(buf, { status_line = { enabled = true, position = 'bottom' } },
      { statement_results = { { error = true } } })
    local red = painted(buf)
    assert.is_true(red[1] and red[2])
    assert.is_nil(red[3], 'the bottom status line keeps its colours')
  end)

  it('a message buffer is painted from its first line', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'Connection failed', 'reason' })
    require('enhance.results').apply_error_highlighting(buf, { status_line = { enabled = true, position = 'top' } },
      { message = true })
    assert.is_true(painted(buf)[1])
  end)
end)
