-- The results window only shows results: other buffers swapped into it open in the editor window instead.
describe('results window guard', function()
  local explorer = require('enhance.explorer')
  local results_window = require('enhance.results_window')
  local pairing = require('enhance.pairing')
  local editor, results_win

  local function results_buf(lines)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'enhance-results'
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    return buf
  end
  local function query_buf()
    local buf = vim.api.nvim_create_buf(true, true)
    return buf
  end
  local function settle(cond)
    vim.wait(200, cond or function() return false end, 10)
  end

  before_each(function()
    vim.cmd('silent! only')
    editor = vim.api.nvim_get_current_win()
    vim.cmd('belowright split')
    results_win = vim.api.nvim_get_current_win()
    explorer.set_results_window(results_win)
  end)
  after_each(function()
    explorer.set_results_window(nil)
    vim.cmd('silent! only')
  end)

  it('opens any other buffer in the editor window and keeps the results', function()
    local r1 = results_buf({ 'R1' })
    results_window.show(results_win, r1)
    local other = query_buf()
    vim.cmd('buffer ' .. other)
    settle(function() return vim.api.nvim_win_get_buf(results_win) == r1 end)
    assert.equals(r1, vim.api.nvim_win_get_buf(results_win))
    assert.equals(other, vim.api.nvim_win_get_buf(editor))
    assert.equals(editor, vim.api.nvim_get_current_win())
  end)

  it("a query buffer with results brings its own results", function()
    results_window.show(results_win, results_buf({ 'R1' }))
    local q2, r2 = query_buf(), results_buf({ 'R2' })
    pairing.set(q2, r2)
    vim.cmd('buffer ' .. q2)
    settle(function() return vim.api.nvim_win_get_buf(results_win) == r2 end)
    assert.equals(r2, vim.api.nvim_win_get_buf(results_win))
    assert.equals(q2, vim.api.nvim_win_get_buf(editor))
  end)

  it('swapping to other results brings their query to the editor window', function()
    results_window.show(results_win, results_buf({ 'R1' }))
    local q2, r2 = query_buf(), results_buf({ 'R2' })
    pairing.set(q2, r2)
    vim.cmd('buffer ' .. r2)
    settle(function() return vim.api.nvim_win_get_buf(editor) == q2 end)
    assert.equals(r2, vim.api.nvim_win_get_buf(results_win))
    assert.equals(q2, vim.api.nvim_win_get_buf(editor))
  end)

  it("Enhance's own changes don't move the query (a scratch pad's run stays in its pad)", function()
    local before = vim.api.nvim_win_get_buf(editor)
    local pad, r = query_buf(), results_buf({ 'pad results' })
    pairing.set(pad, r)
    results_window.show(results_win, r)
    settle()
    assert.equals(before, vim.api.nvim_win_get_buf(editor))
    assert.equals(r, vim.api.nvim_win_get_buf(results_win))
  end)

  describe('following the query', function()
    it("showing a query that has run brings its results; one that hasn't leaves them", function()
      local q1, r1 = query_buf(), results_buf({ 'R1' })
      local q2, r2 = query_buf(), results_buf({ 'R2' })
      local q3 = query_buf()
      pairing.set(q1, r1); pairing.set(q2, r2)
      results_window.show(results_win, r1)
      vim.api.nvim_set_current_win(editor)
      vim.cmd('buffer ' .. q2)
      assert.equals(r2, vim.api.nvim_win_get_buf(results_win))
      vim.cmd('buffer ' .. q3)
      assert.equals(r2, vim.api.nvim_win_get_buf(results_win), 'Q3 has not run: R2 stays')
      vim.cmd('buffer ' .. q1)
      assert.equals(r1, vim.api.nvim_win_get_buf(results_win))
      assert.equals(editor, vim.api.nvim_get_current_win())
    end)

    it('never opens the results window by itself', function()
      local q, r = query_buf(), results_buf({ 'R' })
      pairing.set(q, r)
      vim.api.nvim_win_close(results_win, true)
      vim.cmd('buffer ' .. q)
      assert.equals(1, #vim.api.nvim_tabpage_list_wins(0))
    end)

    it('names the query in the status line', function()
      local results = require('enhance.results')
      local saved = { package.loaded['enhance.explorer'], vim.schedule, vim.notify }
      package.loaded['enhance.explorer'] = {
        get_result_buffer_info = function() return nil end,
        associate_result_buffer = function() end,
        get_results_window = function() return results_win end,
        set_results_window = function() end,
        refresh_explorer = function() end,
      }
      vim.schedule, vim.notify = function() end, function() end
      local q = query_buf()
      vim.api.nvim_buf_set_name(q, vim.fn.tempname() .. '/orders-by-day.sql')
      local ok, err = pcall(results.display, { '| a |', '| - |', '| 1 |' }, { type = 'sqlite', name = 'Dev' }, q,
        { execution_time = 1, row_count = 1, connection_name = 'Dev', db_type = 'sqlite', timestamp = '10:42:00' })
      package.loaded['enhance.explorer'], vim.schedule, vim.notify = saved[1], saved[2], saved[3]
      assert(ok, err)
      local first = vim.api.nvim_buf_get_lines(pairing.results_for(q), 0, 1, false)[1]
      assert.matches('10:42:00 | orders%-by%-day$', first)
    end)
  end)
end)
