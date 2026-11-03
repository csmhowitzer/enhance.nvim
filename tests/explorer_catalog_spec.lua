-- The explorer tree's lists from enhance.catalog (explorer_source = "catalog"): no sqlcmd/mysql/psql.
describe('explorer lists from enhance.catalog', function()
  local explorer, catalog, cli, saved

  local function set(rows) return { headers = {}, rows = rows } end
  local function build(db, conn)
    return catalog._build({
      set({ { 'dbo', 'Artists', 'BASE TABLE' }, { 'archive', 'Artists', 'BASE TABLE' }, { 'dbo', 'ArtistView', 'VIEW' } }),
      set({}), set({}), set({}),
      set({ { 'dbo', 'GetArtists', 'PROCEDURE' }, { 'dbo', 'ArtistCount', 'FUNCTION' } }),
    }, db, conn)
  end

  before_each(function()
    package.loaded['enhance.explorer'] = nil
    explorer = require('enhance.explorer')
    catalog = require('enhance.catalog')
    cli = require('enhance.db.cli_credentials')
    saved = { catalog.get, catalog.error, cli.system, vim.system, vim.notify }
    cli.system = function() error('the catalog path must not run a CLI') end
    vim.system = function(cmd) error('the catalog path must not run ' .. tostring(cmd[1])) end
  end)
  after_each(function()
    catalog.get, catalog.error, cli.system, vim.system, vim.notify = unpack(saved)
  end)

  it('SQL Server: tables, views, procedures and functions with [schema].[name] labels', function()
    local conn = { name = 'cat-mssql', type = 'sqlserver', server = 'h', database = 'd' }
    local cat = build('sqlserver', conn)
    catalog.get = function() return cat end
    assert.same({ '[dbo].[Artists]', '[archive].[Artists]' }, explorer._fetch_tables(conn, true, true))
    assert.same({ '[dbo].[ArtistView]' }, explorer._fetch_views(conn, true, true))
    assert.same({ '[dbo].[GetArtists]' }, explorer._fetch_procedures(conn, true, true))
    assert.same({ '[dbo].[ArtistCount]' }, explorer._fetch_functions(conn, true, true))
  end)

  it('PostgreSQL "schema"."name"; MySQL names without a schema (one database), views and routines too', function()
    local pg = { name = 'cat-pg', type = 'postgres', host = 'h', database = 'd', user = 'u' }
    local cat_pg = build('postgresql', pg)
    catalog.get = function() return cat_pg end
    assert.same({ '"dbo"."Artists"', '"archive"."Artists"' }, explorer._fetch_tables(pg, true, true))
    local my = { name = 'cat-my', type = 'mysql', host = 'h', database = 'd', user = 'u' }
    local cat_my = build('mysql', my)
    catalog.get = function() return cat_my end
    assert.same({ '`Artists`', '`Artists`' }, explorer._fetch_tables(my, true, true))
    assert.same({ '`ArtistView`' }, explorer._fetch_views(my, true, true))
    assert.same({ '`GetArtists`' }, explorer._fetch_procedures(my, true, true))
  end)

  it('shows nothing while the catalog loads, then fills in when it is ready', function()
    local conn = { name = 'cat-wait', type = 'sqlserver', server = 'h', database = 'd' }
    local cat
    catalog.get = function() return cat end
    catalog.error = function() return nil end
    local done = 0
    assert.same({}, explorer._fetch_tables(conn, false, true, function() done = done + 1 end))
    cat = build('sqlserver', conn)
    vim.api.nvim_exec_autocmds('User', { pattern = 'EnhanceCatalogReady', data = { connection = conn.name } })
    assert.equals(1, done)
    assert.equals(2, #explorer._fetch_tables(conn, false, true))
  end)

  it('says once why the lists are empty when the catalog fails', function()
    local conn = { name = 'cat-fail', type = 'sqlserver', server = 'h', database = 'd' }
    catalog.get = function() return nil end
    catalog.error = function() return 'Login failed for user' end
    local notes = {}
    vim.notify = function(msg) notes[#notes + 1] = msg end
    explorer._fetch_tables(conn, true, true)
    explorer._fetch_views(conn, true, true)
    assert.equals(1, #notes)
    assert.matches("couldn't load cat%-fail's tables: Login failed", notes[1])
  end)

  it('lists SQL Server global temp tables through the helper', function()
    local conn = { name = 'cat-temp', type = 'sqlserver', server = 'h', database = 'd' }
    local runner_mod, saved_new = require('enhance.helper_runner'), nil
    saved_new = runner_mod.new
    local query, callback
    runner_mod.new = function()
      return { run = function(_, _, q, cb) query, callback = q, cb end, cancel = function() end }
    end
    assert.same({}, explorer._fetch_temp_tables(conn, true, true))
    callback({ ok = true, parsed_result = { rows = { { '##work' }, { '##stage' } } } })
    runner_mod.new = saved_new
    assert.matches('tempdb.sys.tables', query, 1, true)
    assert.same({ '##work', '##stage' }, explorer._fetch_temp_tables(conn, false, true))
  end)

  it('SQLite still lists through sqlite3', function()
    local ran
    vim.system = function(cmd) ran = cmd[1]; return { kill = function() end } end
    explorer._fetch_tables({ name = 'cat-lite', type = 'sqlite', path = '/tmp/x.db' }, true, true)
    assert.equals('sqlite3', ran)
  end)
end)
