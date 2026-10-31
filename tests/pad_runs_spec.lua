-- A run from outside Enhance (a scratch pad) also lands in a titled temp query buffer that shares its results.
describe('scratch pad runs', function()
  local api = require('enhance.api')
  local executor = require('enhance.executor')
  local pairing = require('enhance.pairing')
  local connections = require('enhance.connections')
  local connection = { name = 'Pad Runs DB', type = 'sqlite', url = 'sqlite::memory:' }
  local root = vim.fn.stdpath('data') .. '/enhance.nvim/Pad Runs DB'
  local saved

  before_each(function()
    saved = { executor.execute, connections.get_connection }
    executor.execute = function() end
    connections.get_connection = function(name) return name == connection.name and connection or nil end
  end)
  after_each(function()
    executor.execute, connections.get_connection = saved[1], saved[2]
    vim.fn.delete(root, 'rf')
  end)

  local function pad(name)
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buf, vim.fn.tempname() .. '/' .. name)
    return buf
  end

  it('titles a pad after its file and branch', function()
    local buf = pad('1_%7C_%7CScratch Pad _%28Orders.cs_%29_%7C_%2Fmnt_%2Fc_%2Fproj_%7Cmain.sql')
    assert.equals('pad-Orders.cs-main', api._run_title(buf))
    assert.equals('report', api._run_title(pad('report.sql')))
  end)

  it('copies the run into one temp buffer, updated by later runs, still passing the pad along', function()
    local p = pad('1_%7C_%7CScratch Pad _%28Orders.cs_%29_%7C_%2Fproj_%7Cmain.sql')
    local ran = {}
    executor.execute = function(_, _, bufnr) ran[#ran + 1] = bufnr end
    assert.is_true(api.execute('SELECT 1', { connection = connection, bufnr = p }))
    local copy = pairing.copy_of(p)
    assert.is_not_nil(copy)
    assert.matches('/tmp/.*%-pad%-Orders%.cs%-main%.sql$', vim.api.nvim_buf_get_name(copy))
    assert.same({ 'SELECT 1' }, vim.fn.readfile(vim.api.nvim_buf_get_name(copy)))
    assert.is_true(api.execute('SELECT 2\nFROM t', { connection = connection, bufnr = p }))
    assert.equals(copy, pairing.copy_of(p))
    assert.same({ 'SELECT 2', 'FROM t' }, vim.api.nvim_buf_get_lines(copy, 0, -1, false))
    assert.is_false(vim.bo[copy].modified)
    assert.same({ p, p }, ran)
    assert.equals(1, #vim.fn.glob(root .. '/tmp/*.sql', false, true))
  end)

  it("uses a caller's title, and shares the pad's results with the copy", function()
    local p = pad('anything.sql')
    api.execute('SELECT 1', { connection = connection, bufnr = p, title = 'nightly check' })
    local copy = pairing.copy_of(p)
    assert.matches('nightly_check%.sql$', vim.api.nvim_buf_get_name(copy))
    local results = vim.api.nvim_create_buf(false, true)
    pairing.set(p, results)
    assert.equals(results, pairing.results_for(copy))
    assert.equals(copy, pairing.query_for(results))
  end)

  it("doesn't copy Enhance's own query buffers", function()
    local own = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(own, root .. '/queries/report.sql')
    api.execute('SELECT 1', { connection = connection, bufnr = own })
    assert.is_nil(pairing.copy_of(own))
  end)
end)
