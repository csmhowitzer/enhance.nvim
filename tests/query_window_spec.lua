-- Query windows: your own line-number settings, and a top bar that's always there (no jump when a query runs).
describe('query windows', function()
  local query_window = require('enhance.query_window')
  local progress = require('enhance.progress')
  local saved

  before_each(function()
    saved = { vim.go.number, vim.go.relativenumber }
    vim.go.number, vim.go.relativenumber = true, true
    query_window.remember_defaults()
  end)
  after_each(function()
    vim.go.number, vim.go.relativenumber = saved[1], saved[2]
    query_window.remember_defaults()
    vim.cmd('silent! only')
  end)

  local function query_buffer()
    local buf = vim.api.nvim_create_buf(true, true)
    vim.b[buf].enhance_connection = { name = 'Dev' }
    query_window.attach(buf)
    return buf
  end

  it('a window copied from elsewhere (e.g. the results window) gets your number settings back', function()
    local buf = query_buffer()
    vim.cmd('split')
    local win = vim.api.nvim_get_current_win()
    vim.wo[win].relativenumber = false
    vim.wo[win].statuscolumn = '%l'
    vim.api.nvim_win_set_buf(win, buf)
    assert.is_true(vim.wo[win].number)
    assert.is_true(vim.wo[win].relativenumber)
    assert.equals('', vim.wo[win].statuscolumn)
  end)

  it('keeps its top bar before, during and after a run, so the text never moves', function()
    local buf = query_buffer()
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    local idle = vim.wo[win].winbar
    assert.matches('Dev', idle, 1, true)
    progress.start(buf, 'Dev')
    assert.matches('Running', vim.wo[win].winbar, 1, true)
    progress.stop(buf)
    assert.equals(idle, vim.wo[win].winbar)
  end)

  it('another buffer in that window loses the bar', function()
    local buf = query_buffer()
    local win = vim.api.nvim_get_current_win()
    vim.api.nvim_win_set_buf(win, buf)
    vim.api.nvim_win_set_buf(win, vim.api.nvim_create_buf(true, true))
    assert.equals('', vim.wo[win].winbar)
  end)

  it("a query opened over the dashboard keeps your numbers (the dashboard's restore doesn't undo them)", function()
    local win = vim.api.nvim_get_current_win()
    vim.wo[win].number, vim.wo[win].relativenumber = false, false -- the window Enhance started in (a start screen)
    require('enhance.landing').show_welcome(win)
    local buf = query_buffer()
    vim.api.nvim_win_set_buf(win, buf)
    vim.wait(100, function() return false end, 10) -- the dashboard puts its window back on the next tick
    assert.is_true(vim.wo[win].number)
    assert.is_true(vim.wo[win].relativenumber)
  end)
end)
