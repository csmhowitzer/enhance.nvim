-- Cancelling shows "Cancelling…" while the helper stops the query, then says how it went.
describe('cancelling a query', function()
  local executor = require('enhance.executor')
  local saved, call, cancels, rendered, notes, buf

  before_each(function()
    saved = { package.loaded['enhance.helper_runner'], package.loaded['enhance.results'], vim.notify }
    call, cancels, rendered, notes = nil, 0, nil, {}
    package.loaded['enhance.helper_runner'] = { new = function()
      return { run = function(_, _, _, callback) call = callback end,
        cancel = function() cancels = cancels + 1; return true end }
    end }
    package.loaded['enhance.results'] = { display = function(lines) rendered = lines end }
    vim.notify = function(msg, level) notes[#notes + 1] = { msg, level } end
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
  end)
  after_each(function()
    executor._forget_query(buf)
    require('enhance.progress').stop(buf)
    package.loaded['enhance.helper_runner'], package.loaded['enhance.results'], vim.notify = saved[1], saved[2], saved[3]
  end)

  local function run()
    executor.execute({ type = 'sqlserver', name = 'Dev', server = 'x', database = 'y' }, 'UPDATE t SET a = 1', buf)
  end

  it('keeps the query until the helper reports, then shows "Query Cancelled"', function()
    run()
    assert.is_true(executor.cancel_query(buf))
    assert.equals(1, cancels)
    assert.is_nil(rendered)
    call(nil, 'SQL Server helper cancelled')
    assert.equals('Query Cancelled', rendered[1])
    assert.same({ 'Query cancelled', vim.log.levels.WARN }, notes[#notes])
  end)

  it('warns when the cancel could not be confirmed', function()
    run()
    executor.cancel_query(buf)
    local err = 'SQL Server helper cancelled; cancel not confirmed: the helper was stopped and the statement may still finish on the server'
    call(nil, err)
    assert.equals('Query Cancelled', rendered[1])
    assert.same({ err, vim.log.levels.WARN }, notes[#notes])
  end)

  it('does nothing when no query is running', function()
    assert.is_false(executor.cancel_query(vim.api.nvim_create_buf(false, true)))
  end)
end)
