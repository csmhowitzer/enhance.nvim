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

  -- the whole script runs in one sqlite3 process (db/sqlite.lua run_script_async)
  local function with_fake_sqlite(fn)
    local saved = { vim.system, vim.fn.filereadable, vim.notify, require('enhance.results').display }
    local calls, displayed = {}, {}
    vim.fn.filereadable = function() return 1 end
    vim.notify = function() end
    require('enhance.results').display = function(lines, _, bufnr, metadata)
      displayed[#displayed + 1] = { lines = lines, metadata = metadata, bufnr = bufnr }
    end
    vim.system = function(cmd, opts, on_exit)
      local call = { cmd = cmd, opts = opts, on_exit = on_exit, killed = false }
      call.kill = function() call.killed = true end
      calls[#calls + 1] = call
      return call
    end
    local ok, err = pcall(fn, calls, displayed)
    vim.system, vim.fn.filereadable, vim.notify, require('enhance.results').display = unpack(saved)
    if not ok then error(err) end
  end
  local function settle() vim.wait(50, function() return false end) end

  it('runs the script in one sqlite3 process on stdin, bounded by the four-minute deadline', function()
    with_fake_sqlite(function(calls, displayed)
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' }, '-- leading comment\nSELECT 1;')
      assert.equals(1, #calls)
      assert.same({ 'sqlite3', '-bail', ':memory:' }, calls[1].cmd)
      assert.equals(240000, calls[1].opts.timeout)
      assert.matches('-- leading comment', calls[1].opts.stdin, 1, true)
      calls[1].on_exit({ code = 124, signal = 0, stdout = '', stderr = '' })
      settle()
      assert.is_true(displayed[1].metadata.is_error)
      assert.matches('SQLite query timed out after 240 seconds', table.concat(displayed[1].lines, '\n'), 1, true)
    end)
  end)

  it('reports a missing SQLite executable rather than leaving results pending', function()
    with_fake_sqlite(function(_, displayed)
      vim.system = function() error('ENOENT: no such file or directory') end
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'SELECT 1;')
      settle()
      assert.is_true(displayed[1].metadata.is_error)
      assert.matches('Failed to start SQLite', table.concat(displayed[1].lines, '\n'), 1, true)
    end)
  end)

  it('shows the statements that ran and the error that stopped the script', function()
    with_fake_sqlite(function(calls, displayed)
      require('enhance.executor').execute_sqlite({ type = 'sqlite', path = ':memory:' },
        'UPDATE t SET x = 1; SELECT bad; UPDATE t SET x = 2;')
      local nonce = calls[1].opts.stdin:match('\1ENHANCE(%d+):1\1')
      local m = function(i) return '\1ENHANCE' .. nonce .. ':' .. i .. '\1\n' end
      calls[1].on_exit({ code = 1, signal = 0, stdout = m(1) .. 'changes: 3   total_changes: 3\n' .. m(2),
        stderr = 'Parse error near line 7: no such column: bad\n  SELECT bad;\n         ^--- error here\n' })
      settle()
      local metadata = displayed[1].metadata
      assert.is_true(metadata.is_error)
      assert.equals(2, #metadata.statement_results)
      assert.equals(3, metadata.statement_results[1].rows)
      assert.equals('ERROR: no such column: bad', metadata.statement_results[2].message)
    end)
  end)

  it('a new run from the same buffer stops the old process and ignores its late result', function()
    with_fake_sqlite(function(calls, displayed)
      local executor = require('enhance.executor')
      local buf = vim.api.nvim_create_buf(false, true)
      executor.execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'SELECT 1;', buf)
      executor.execute_sqlite({ type = 'sqlite', path = ':memory:' }, 'SELECT 2;', buf)
      assert.is_true(calls[1].killed)
      calls[1].on_exit({ code = 0, signal = 0, stdout = '', stderr = '' })
      settle()
      assert.equals(0, #displayed)
    end)
  end)
end)
