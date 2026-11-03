-- EnhanceQueryDone fires exactly once per run, however it ends; runs without a buffer don't stop each other.
describe('EnhanceQueryDone for every run', function()
  local executor = require('enhance.executor')
  local runs = require('enhance.runs')
  local events, id, saved

  before_each(function()
    events = {}
    id = vim.api.nvim_create_autocmd('User', { pattern = 'EnhanceQueryDone',
      callback = function(ev) events[#events + 1] = ev.data end })
    saved = { package.loaded['enhance.helper_runner'], package.loaded['enhance.results'], vim.notify }
    vim.notify = function() end
  end)
  after_each(function()
    vim.api.nvim_del_autocmd(id)
    package.loaded['enhance.helper_runner'], package.loaded['enhance.results'], vim.notify = saved[1], saved[2], saved[3]
    executor._forget_query()
  end)

  local function fake_runner()
    local calls = {}
    package.loaded['enhance.helper_runner'] = { new = function()
      return { run = function(_, _, q, cb) calls[#calls + 1] = { q = q, cb = cb } end, cancel = function() return true end }
    end }
    return calls
  end
  local function fake_display()
    package.loaded['enhance.results'] = { display = function(_, _, bufnr, metadata)
      runs.finish(runs.for_display(bufnr, metadata), { bufnr = bufnr, status = metadata.status, is_error = metadata.is_error })
    end }
  end
  local conn = { name = 'Dev', type = 'sqlserver', server = 'h', database = 'd' }
  local ok_response = { ok = true, parsed_result = { headers = {}, rows = {} }, messages = {}, errors = {},
    duration_ms = 1, affected_rows = vim.NIL }

  it('two runs without a buffer both finish (they no longer share a slot)', function()
    local calls = fake_runner(); fake_display()
    executor.execute(conn, 'SELECT 1')
    executor.execute(conn, 'SELECT 2')
    calls[1].cb(ok_response); calls[2].cb(ok_response)
    assert.equals(2, #events)
    assert.same({ 'ok', 'ok' }, { events[1].status, events[2].status })
  end)

  it('a new run from the same buffer finishes the old one as superseded, once', function()
    local calls = fake_runner(); fake_display()
    local buf = vim.api.nvim_create_buf(false, true)
    executor.execute(conn, 'SELECT 1', buf)
    executor.execute(conn, 'SELECT 2', buf)
    calls[2].cb(ok_response)
    calls[1].cb(ok_response) -- late: ignored
    assert.same({ 'superseded', 'ok' }, vim.tbl_map(function(e) return e.status end, events))
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('closing the buffer finishes its run as closed', function()
    fake_runner(); fake_display()
    local buf = vim.api.nvim_create_buf(false, true)
    executor.execute(conn, 'SELECT 1', buf)
    vim.api.nvim_buf_delete(buf, { force = true })
    assert.equals(1, #events)
    assert.equals('closed', events[1].status)
    assert.is_true(events[1].is_error)
  end)

  it('cancelled runs say so', function()
    local calls = fake_runner(); fake_display()
    local buf = vim.api.nvim_create_buf(false, true)
    executor.execute(conn, 'SELECT 1', buf)
    calls[1].cb(nil, 'SQL Server helper cancelled')
    assert.equals('cancelled', events[1].status)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it("runs that can't start return false and still fire the event", function()
    local ok, err = executor.execute({ name = 'Lite', type = 'sqlite', path = '/nonexistent/x.db' }, 'SELECT 1')
    assert.is_false(ok)
    assert.matches('Database file not found', err)
    assert.equals('error', events[1].status)
    local ok2 = executor.execute({ name = 'X', type = 'oracle' }, 'SELECT 1')
    assert.is_false(ok2)
    assert.equals(2, #events)
    local api_ok, api_err = require('enhance.api').execute('SELECT 1', { connection = { name = 'Lite', type = 'sqlite', path = '/nonexistent/x.db' } })
    assert.is_false(api_ok)
    assert.matches('not found', api_err)
  end)
end)
