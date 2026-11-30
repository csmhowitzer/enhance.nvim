describe('result field fidelity', function()
  it('copies parsed blank positions rather than shifted values', function()
    -- a parsed row with an empty middle field (what the helper returns for '1', '', 'last-value')
    local result = { headers = { 'id', 'middle', 'last' }, rows = { { '1', '', 'last-value' } } }
    local lines, map = require('enhance.formatter').format(result)
    local buf = vim.api.nvim_create_buf(false, true)
    local previous = vim.api.nvim_get_current_buf()
    local register = vim.fn.getreg('"')
    local register_type = vim.fn.getregtype('"')
    local plus, plus_type = vim.fn.getreg('+'), vim.fn.getregtype('+')
    local ok, err = pcall(function()
      vim.api.nvim_set_current_buf(buf)
      vim.bo[buf].filetype = 'enhance-results'
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      require('enhance.result_state').set(buf, 'enhance_result_rows', map)
      vim.api.nvim_win_set_cursor(0, { 3, 2 })
      require('enhance.results').copy_row()
      assert.equals('1\t\tlast-value', vim.fn.getreg('"'))
    end)
    vim.fn.setreg('+', plus, plus_type)
    vim.fn.setreg('"', register, register_type)
    vim.api.nvim_set_current_buf(previous)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert.is_true(ok, tostring(err))
  end)

  for _, backend in ipairs({ 'mysql', 'postgres' }) do
    it('retains empty values from structured ' .. backend .. ' output', function()
      local original_runner = package.loaded['enhance.helper_runner']
      local original_config = package.loaded['enhance.config']
      local original_results = package.loaded['enhance.results']
      local received
      package.loaded['enhance.config'] = { get = function() return true end }
      package.loaded['enhance.results'] = { display = function(_, _, _, metadata) received = metadata.parsed_result end }
      package.loaded['enhance.helper_runner'] = { new = function()
        return { run = function(_, _, _, callback)
          callback({ ok = true, parsed_result = { headers = { 'value' }, rows = { { '' }, { 'hello' } },
            metadata = { transport = 'helper' } }, messages = {}, errors = {}, affected_rows = vim.NIL, duration_ms = 1 })
        end, cancel = function() return true end }
      end }
      local ok, err = pcall(function()
        require('enhance.executor')['execute_' .. backend]({ type = backend, name = 'Fidelity', database = 'unused' }, 'SELECT value FROM t;')
        assert.are.same({ { '' }, { 'hello' } }, received.rows)
      end)
      require('enhance.executor').cancel_query()
      package.loaded['enhance.helper_runner'] = original_runner
      package.loaded['enhance.config'] = original_config
      package.loaded['enhance.results'] = original_results
      assert.is_true(ok, tostring(err))
    end)
  end
end)
