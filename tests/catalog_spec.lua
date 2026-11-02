-- enhance.catalog: fetched once per connection in the background, parsed into tables/columns/keys/routines.
describe('enhance.catalog', function()
  local catalog = require('enhance.catalog')
  local conn = { name = 'Dev', type = 'sqlserver', server = 'host', database = 'App', user = 'u', password = 'secretpw' }
  local runs, saved

  local function set(rows) return { headers = {}, rows = rows } end
  local SETS = {
    set({ { 'dbo', 'Customers', 'BASE TABLE' }, { 'dbo', 'Orders', 'BASE TABLE' }, { 'sales', 'Orders', 'BASE TABLE' },
      { 'dbo', 'OrderTotals', 'VIEW' } }),
    set({ { 'dbo', 'Customers', 'Id', 'int', vim.NIL, 'NO' }, { 'dbo', 'Customers', 'Name', 'nvarchar', '100', 'YES' },
      { 'dbo', 'Orders', 'Id', 'int', vim.NIL, 'NO' }, { 'dbo', 'Orders', 'CustomerId', 'int', vim.NIL, 'NO' },
      { 'dbo', 'Orders', 'Notes', 'nvarchar', '-1', 'YES' } }),
    set({ { 'dbo', 'Customers', 'Id' }, { 'dbo', 'Orders', 'Id' } }),
    set({ { 'dbo', 'Orders', 'CustomerId', 'dbo', 'Customers', 'Id' } }),
    set({ { 'dbo', 'GetOrders', 'PROCEDURE' }, { 'dbo', 'OrderCount', 'FUNCTION' } }),
  }

  before_each(function()
    catalog._reset()
    runs = {}
    saved = catalog._new_runner
    catalog._new_runner = function()
      return { run = function(_, connection, query, callback)
        runs[#runs + 1] = { connection = connection, query = query, callback = callback }
      end }
    end
  end)
  after_each(function() catalog._new_runner = saved end)

  local function respond(sets)
    runs[#runs].callback({ ok = true, parsed_result = { multiple_results = true, result_sets = sets } })
  end

  it('fetches once in the background through the helper, never blocking', function()
    assert.is_nil(catalog.get(conn))
    assert.is_nil(catalog.get(conn))
    assert.equals(1, #runs, 'one fetch while loading')
    assert.equals(conn, runs[1].connection, 'credentials stay in the connection (helper stdin)')
    assert.is_nil(runs[1].query:find('secretpw', 1, true))
    respond(SETS)
    assert.is_not_nil(catalog.get(conn))
    assert.equals(1, #runs)
  end)

  it('parses tables, views, columns with types and keys, and routines', function()
    catalog.get(conn); respond(SETS)
    local cat = catalog.get(conn)
    assert.equals(4, #cat.tables)
    assert.equals('view', catalog.find_table(cat, 'OrderTotals').kind)
    local orders = catalog.find_table(cat, 'orders')
    assert.equals('dbo', orders.schema, 'a bare name prefers the default schema')
    assert.equals('sales', catalog.find_table(cat, '[sales].[Orders]').schema)
    assert.same({ name = 'CustomerId', type = 'int', nullable = false, pk = false,
      fk = { schema = 'dbo', table = 'Customers', column = 'Id' } }, orders.columns[2])
    assert.is_true(orders.columns[1].pk)
    assert.equals('nvarchar(max)', orders.columns[3].type)
    assert.equals('nvarchar(100)', catalog.find_table(cat, 'Customers').columns[2].type)
    assert.equals(3, #cat.schemas.dbo)
    assert.same({ schema = 'dbo', name = 'OrderCount', kind = 'function' }, cat.routines[2])
  end)

  it('keeps serving the old catalog while a refresh loads, and after a failed refresh', function()
    catalog.get(conn); respond(SETS)
    catalog.refresh(conn)
    assert.is_not_nil(catalog.get(conn))
    runs[#runs].callback(nil, 'SQL Server helper timed out')
    assert.is_not_nil(catalog.get(conn))
  end)

  it('a failed first fetch is not retried on every keystroke', function()
    catalog.get(conn)
    runs[1].callback(nil, 'boom')
    assert.is_nil(catalog.get(conn))
    assert.equals(1, #runs)
  end)

  it('has queries for SQL Server, MySQL and PostgreSQL; none for SQLite', function()
    for _, t in ipairs({ 'sqlserver', 'mssql', 'mysql', 'mariadb', 'postgres', 'postgresql' }) do
      catalog._reset()
      catalog.get({ name = t, type = t, host = 'h', database = 'd' })
      assert.equals(1, #runs - (runs.base or 0), t)
      runs.base = #runs
    end
    catalog._reset()
    local before = #runs
    assert.is_nil(catalog.get({ name = 's', type = 'sqlite', path = '/tmp/x.db' }))
    assert.equals(before, #runs)
  end)
end)

describe('enhance.catalog schema changes', function()
  local catalog = require('enhance.catalog')
  it('spots DDL anywhere in a script, not in comments', function()
    for _, q in ipairs({ 'CREATE TABLE x (a int)', 'select 1;\ncreate view v as select 1', 'DROP PROCEDURE dbo.p',
      'CREATE OR ALTER FUNCTION f() RETURNS int AS BEGIN RETURN 1 END', 'create or replace view v as select 1',
      'ALTER TABLE t ADD c int', "EXEC sp_rename 'a', 'b'", 'CREATE SCHEMA sales', 'create temporary table t (a int)' }) do
      assert.is_true(catalog.changes_schema(q), q)
    end
    for _, q in ipairs({ 'SELECT * FROM t', 'UPDATE t SET created = 1', '-- DROP TABLE t\nSELECT 1',
      '/* CREATE TABLE x */ SELECT 1', 'SELECT dropTableCount FROM t', 'INSERT INTO t VALUES (1)' }) do
      assert.is_false(catalog.changes_schema(q), q)
    end
  end)
end)
