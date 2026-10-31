-- Every query that runs keeps one results buffer: re-runs reuse it and rename it after the run.
describe('query/results pairing', function()
  local results = require('enhance.results')
  local pairing = require('enhance.pairing')
  local saved

  before_each(function()
    saved = { package.loaded['enhance.explorer'], vim.schedule, vim.notify }
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return nil end, -- not an explorer buffer (e.g. a scratch pad)
      associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      set_results_window = function() end,
      refresh_explorer = function() end,
    }
    vim.schedule = function() end
    vim.notify = function() end
  end)
  after_each(function()
    package.loaded['enhance.explorer'], vim.schedule, vim.notify = saved[1], saved[2], saved[3]
  end)

  it('reuses the results buffer of an untracked query buffer and renames it each run', function()
    local query = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(query, '/tmp/pad-orders.sql')
    local connection = { type = 'sqlite', name = 'Dev' }
    local before = #vim.api.nvim_list_bufs()
    results.display({ 'one' }, connection, query, nil)
    local first = pairing.results_for(query)
    local first_name = vim.api.nvim_buf_get_name(first)
    vim.wait(1100) -- next second, so the name changes
    results.display({ 'two' }, connection, query, nil)
    local second = pairing.results_for(query)
    assert.equals(first, second)
    assert.same({ 'two' }, vim.api.nvim_buf_get_lines(second, 0, -1, false))
    assert.matches('pad%-orders · Dev', vim.api.nvim_buf_get_name(second))
    assert.are_not.equal(first_name, vim.api.nvim_buf_get_name(second))
    assert.equals(before + 1, #vim.api.nvim_list_bufs(), 'one results buffer, no leftover renamed buffers')
    assert.equals(query, pairing.query_for(second))
  end)

  it('forgets a pairing when either buffer is wiped', function()
    local query = vim.api.nvim_create_buf(false, true)
    results.display({ 'x' }, { type = 'sqlite', name = 'Dev' }, query, nil)
    local res = pairing.results_for(query)
    vim.api.nvim_buf_delete(res, { force = true })
    assert.is_nil(pairing.results_for(query))
    results.display({ 'y' }, { type = 'sqlite', name = 'Dev' }, query, nil)
    vim.api.nvim_buf_delete(query, { force = true })
    assert.is_nil(pairing.query_for(pairing.results_for(query) or -1))
  end)
end)
