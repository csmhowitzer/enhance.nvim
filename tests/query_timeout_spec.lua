describe('synchronous structured query timeout', function()
  it('gives each backend four minutes for the command plus connection/grace time', function()
    local installer = require('enhance.helper_install')
    local original_path, original_system = installer.path, vim.system
    local response = vim.json.encode({ protocol = 1, ok = true, resultSets = {},
      messages = {}, errors = {}, affectedRows = vim.NIL, durationMs = 1 })
    local requests = {}
    installer.path = function() return '/verified/helper' end
    vim.system = function(_, opts)
      requests[#requests + 1] = opts
      return { wait = function() return { code = 0, signal = 0, stdout = response } end }
    end
    local ok, err = pcall(function()
      for _, db in ipairs({ 'sqlserver', 'mysql', 'postgresql' }) do
        local parsed, query_error = require('enhance.db.helper_sync').execute(db,
          { server = 'local', database = 'sample', user = 'reader' }, 'SELECT 1;')
        assert.is_nil(query_error)
        assert.is_not_nil(parsed)
      end
      assert.equals(3, #requests)
      for _, request in ipairs(requests) do
        assert.equals(240, vim.json.decode(request.stdin).commandTimeoutSeconds)
        assert.equals(260000, request.timeout)
      end
    end)
    installer.path, vim.system = original_path, original_system
    if not ok then error(err) end
  end)
end)

describe('interactive connection probes', function()
  local executor = require('enhance.executor')
  local saved, runs, cancels

  before_each(function()
    saved, runs, cancels = executor._new_probe_runner, {}, 0
    executor._new_probe_runner = function()
      return { run = function(_, conn, query, callback, opts) runs[#runs + 1] = { conn, query, callback, opts } end,
        cancel = function() cancels = cancels + 1 end }
    end
  end)
  after_each(function() executor._new_probe_runner = saved end)

  it('probes SQL Server, MySQL and PostgreSQL through the helper, never a CLI', function()
    local cli = require('enhance.db.cli_credentials')
    local old_async = cli.system_async
    cli.system_async = function() error('network probes must not run sqlcmd/mysql/psql') end
    local results = {}
    for _, t in ipairs({ 'sqlserver', 'mysql', 'postgres' }) do
      executor.test_connection_async({ type = t, host = 'local', database = 'demo', password = 'pw' },
        function(success, message) results[#results + 1] = { success, message } end)
    end
    cli.system_async = old_async
    assert.equals(3, #runs)
    assert.equals('SELECT 1', runs[1][2])
    assert.equals('pw', runs[1][1].password, 'the password travels with the connection (helper stdin)')
    runs[1][3]({ ok = true, errors = {} }, nil)
    runs[2][3](nil, 'MySQL helper timed out')
    runs[3][3]({ ok = false, errors = { { kind = 'sql_error', message = 'password authentication failed' } } }, nil)
    assert.same({ true }, results[1])
    assert.same({ false, 'Failed to connect to MySQL: MySQL helper timed out' }, results[2])
    assert.same({ false, 'Failed to connect to PostgreSQL: password authentication failed' }, results[3])
  end)

  it('returns a handle that stops the probe', function()
    local handle = executor.test_connection_async({ type = 'sqlserver', server = 'h', database = 'd' }, function() end)
    handle:kill(9)
    assert.equals(1, cancels)
  end)
end)

describe('SQLite query timeout', function()
  it('bounds explicit synchronous SQLite statements to four minutes', function()
    local original_system = vim.system
    local deadline
    vim.system = function(_, opts)
      deadline = opts.timeout
      return { wait = function() return { code = 124, stdout = '', stderr = 'timed out' } end }
    end
    local ok, err = pcall(function()
      local _, query_error = require('enhance.db.sqlite').execute_single({ path = ':memory:' }, 'SELECT 1;')
      assert.equals(240000, deadline)
      assert.is_not_nil(query_error)
    end)
    vim.system = original_system
    if not ok then error(err) end
  end)

  it('stops an asynchronous SQLite batch only after the four-minute deadline', function()
    local original_readable, original_jobstart = vim.fn.filereadable, vim.fn.jobstart
    local original_jobstop, original_defer, original_notify = vim.fn.jobstop, vim.defer_fn, vim.notify
    local results = require('enhance.results')
    local original_display = results.display
    local deadline, fire, stopped, job_opts, displayed
    vim.fn.filereadable = function() return 1 end
    vim.fn.jobstart = function(_, opts) job_opts = opts; return 99 end
    vim.fn.jobstop = function(job)
      stopped = job
      job_opts.on_exit(nil, 0)
      return 1
    end
    vim.defer_fn = function(callback, ms)
      fire, deadline = callback, ms
      return { stop = function() end, close = function() end, is_closing = function() return false end }
    end
    vim.notify = function() end
    results.display = function(lines, _, _, metadata) displayed = { lines = lines, metadata = metadata } end
    local ok, err = pcall(function()
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'SELECT 1;')
      assert.equals(240000, deadline)
      assert.is_nil(stopped)
      fire()
      assert.equals(99, stopped)
      assert.is_true(displayed.metadata.is_error)
      assert.matches('SQLite query timed out after 240 seconds', table.concat(displayed.lines, '\n'), 1, true)
    end)
    vim.fn.filereadable, vim.fn.jobstart, vim.fn.jobstop = original_readable, original_jobstart, original_jobstop
    vim.defer_fn, vim.notify = original_defer, original_notify
    results.display = original_display
    if not ok then error(err) end
  end)

  it('reports a missing SQLite executable rather than leaving results pending', function()
    local old_readable, old_jobstart, old_notify = vim.fn.filereadable, vim.fn.jobstart, vim.notify
    local results = require('enhance.results')
    local old_display, displayed = results.display
    vim.fn.filereadable = function() return 1 end
    vim.fn.jobstart = function() return -1 end
    vim.notify = function() end
    results.display = function(lines, _, _, metadata) displayed = { lines = lines, metadata = metadata } end
    local ok, err = pcall(function()
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'SELECT 1;')
      assert.is_true(displayed.metadata.is_error)
      assert.matches('Failed to start SQLite', table.concat(displayed.lines, '\n'), 1, true)
    end)
    vim.fn.filereadable, vim.fn.jobstart, vim.notify = old_readable, old_jobstart, old_notify
    results.display = old_display
    if not ok then error(err) end
  end)

  it('starts SQLite de-batched work without blocking and preserves partial results', function()
    local sqlite = require('enhance.db.sqlite')
    local old_async, old_notify, old_readable = sqlite.execute_single_async, vim.notify, vim.fn.filereadable
    local results = require('enhance.results')
    local old_display, pending, queries, displayed = results.display, {}, {}, nil
    sqlite.execute_single_async = function(_, sql, callback)
      queries[#queries + 1] = sql
      pending[#pending + 1] = callback
    end
    vim.notify = function() end
    vim.fn.filereadable = function() return 1 end
    results.display = function(_, _, _, metadata) displayed = metadata end
    local ok, err = pcall(function()
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' },
        'UPDATE t SET x=1; UPDATE t SET x=2;')
      assert.equals(1, #pending)
      pending[1]({ headers = { 'x' }, rows = { { '1' } } }, nil, 1, 1)
      assert.equals(2, #pending)
      pending[2](nil, 'SQLite failure', 2, 0)
      assert.equals(2, #queries)
      assert.is_true(displayed.is_error)
      assert.equals(2, #displayed.statement_results)
      assert.equals(1, displayed.statement_results[1].rows)
    end)
    sqlite.execute_single_async, vim.notify, vim.fn.filereadable = old_async, old_notify, old_readable
    results.display = old_display
    if not ok then error(err) end
  end)

  it('cancels a superseded SQLite de-batch and ignores its late result', function()
    local sqlite = require('enhance.db.sqlite')
    local old_async, old_notify, old_readable = sqlite.execute_single_async, vim.notify, vim.fn.filereadable
    local results = require('enhance.results')
    local old_display, pending, cancelled, displays = results.display, {}, 0, 0
    vim.fn.filereadable = function() return 1 end
    vim.notify = function() end
    sqlite.execute_single_async = function(_, _, callback)
      pending[#pending + 1] = callback
      return { kill = function() cancelled = cancelled + 1 end }
    end
    results.display = function() displays = displays + 1 end
    local ok, err = pcall(function()
      local executor = require('enhance.executor')
      -- superseded = another run from the same buffer (runs without a buffer each get their own slot)
      local buf = vim.api.nvim_create_buf(false, true)
      executor.execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'UPDATE t SET x=1; UPDATE t SET x=2;', buf)
      executor.execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'UPDATE t SET x=3; UPDATE t SET x=4;', buf)
      assert.equals(1, cancelled)
      pending[1]({ rows = {} }, nil, 1, 0)
      assert.equals(2, #pending)
      pending[2](nil, 'failed', 1, 0)
      assert.equals(1, displays)
    end)
    sqlite.execute_single_async, vim.notify, vim.fn.filereadable = old_async, old_notify, old_readable
    results.display = old_display
    if not ok then error(err) end
  end)
end)
