-- Dashboards and object scripts through the helper (explorer_source = "catalog"): no sqlcmd/mysql/psql.
describe('metadata through the helper', function()
  local helper_rows = require('enhance.db.helper_rows')
  local saved, queries, reply
  local mssql = { name = 'hr-mssql', type = 'sqlserver', server = 'h', database = 'd' }

  local function sets(...) return { ok = true, parsed_result = { multiple_results = true, result_sets = { ... } } } end
  local function set(rows) return { headers = {}, rows = rows } end

  before_each(function()
    saved = { helper_rows._new_runner, vim.fn.jobstart, vim.system }
    queries = {}
    reply = sets(set({}))
    helper_rows._new_runner = function()
      return { run = function(_, _, query, callback)
        queries[#queries + 1] = query
        vim.schedule(function() callback(reply) end)
      end, cancel = function() end }
    end
    vim.fn.jobstart = function() error('the helper path must not start sqlcmd') end
    vim.system = function(cmd) error('the helper path must not run ' .. tostring(cmd[1])) end
  end)
  after_each(function()
    helper_rows._new_runner, vim.fn.jobstart, vim.system = saved[1], saved[2], saved[3]
  end)

  local function await(start)
    local done, value = false, nil
    start(function(v) done, value = true, v end)
    assert.is_true(vim.wait(1000, function() return done end, 5))
    return value
  end

  it('rows as a|b lines, NULL as NULL, multi-line cells split into lines', function()
    reply = sets(set({ { 'dbo.Artists', '42' }, { 'x', vim.NIL } }), set({ { 'line 1\n\nline 3' } }))
    assert.same({ 'dbo.Artists|42', 'x|NULL', 'line 1', '', 'line 3' },
      await(function(cb) helper_rows.lines(mssql, 'SELECT 1', cb) end))
  end)

  it('text joined like each CLI printed it, and a blocking form', function()
    reply = sets(set({ { 'orders', 'CREATE TABLE orders (id int)' } }))
    assert.equals('orders\tCREATE TABLE orders (id int)',
      await(function(cb) helper_rows.text({ type = 'mysql', host = 'h', database = 'd' }, 'SHOW CREATE TABLE orders', cb) end))
    assert.equals('orders|CREATE TABLE orders (id int)', helper_rows.text({ type = 'postgres', host = 'h', database = 'd' }, 'x'))
  end)

  it('failures come back as nil', function()
    reply = { ok = false, errors = { { kind = 'sql_error', message = 'nope' } } }
    assert.is_nil(await(function(cb) helper_rows.lines(mssql, 'SELECT 1', cb) end))
  end)

  it('the connected dashboard parses its row estimates from the helper', function()
    reply = sets(set({ { 'dbo.Artists|42' }, { 'dbo.Albums|7' } }))
    local rows = await(function(cb) require('enhance.dashboard_data').fetch_sqlserver_rows(mssql, cb) end)
    assert.same({ { name = 'dbo.Artists', count = 42 }, { name = 'dbo.Albums', count = 7 } }, rows)
    assert.matches('sys.partitions', queries[1], 1, true)
  end)

  it('a table dashboard opens an object definition, keeping its blank lines', function()
    reply = sets(set({ { 'CREATE VIEW v AS\n\nSELECT 1' } }))
    local text = await(function(cb) require('enhance.table_dashboard_data').fetch_definition(mssql, 'dbo.v', cb) end)
    assert.equals('CREATE VIEW v AS\n\nSELECT 1', text)
  end)

  it('the explorer builds an ALTER script from a definition fetched through the helper', function()
    reply = sets(set({ { 'CREATE PROCEDURE [dbo].[GetArtists] AS SELECT 1' } }))
    local explorer = require('enhance.explorer')
    local script = await(function(cb) explorer._fetch_definition_script(mssql, '[dbo].[GetArtists]', 'proc_alter', cb) end)
    assert.equals('ALTER PROCEDURE [dbo].[GetArtists] AS SELECT 1', script)
    assert.matches('sys.sql_modules', queries[1], 1, true)
  end)
end)
