-- MySQL and PostgreSQL discovery and scripts go through the helper with the connection itself (host, port, user,
-- password over stdin): no mysql/psql command line, no password in argv or the environment.
describe('explorer connection parity (helper)', function()
  local explorer, catalog, helper_rows, saved, seen

  before_each(function()
    package.loaded['enhance.explorer'] = nil
    explorer = require('enhance.explorer')
    catalog = require('enhance.catalog')
    helper_rows = require('enhance.db.helper_rows')
    local cli = require('enhance.db.cli_credentials')
    saved = { catalog.get, helper_rows.text, cli.system, cli.system_async }
    seen = {}
    catalog.get = function(connection)
      seen.catalog = connection
      return nil -- still loading: the tree shows nothing yet
    end
    helper_rows.text = function(connection, query, callback)
      seen.script = { connection = connection, query = query }
      if callback then vim.schedule(function() callback(nil) end) end
    end
    cli.system = function() error('no mysql/psql command line') end
    cli.system_async = function() error('no mysql/psql command line') end
  end)

  after_each(function()
    local cli = require('enhance.db.cli_credentials')
    catalog.get, helper_rows.text, cli.system, cli.system_async = saved[1], saved[2], saved[3], saved[4]
  end)

  for _, case in ipairs({
    { type = 'mariadb', port = 3307 },
    { type = 'postgres', port = 5544 },
  }) do
    it('hands ' .. case.type .. "'s connection to the catalog and the helper", function()
      local conn = { name = 'Parity ' .. case.type, type = case.type, host = 'db.local', port = case.port,
        database = 'app', user = 'reader', password = 'secret-pw' }
      assert.same({}, explorer._fetch_tables(conn, true, true))
      assert.equals(conn, seen.catalog)
      local label = case.type == 'mariadb' and '`Artists`' or '"public"."Artists"'
      explorer._generate_table_script(conn, label, 'table_update', function() end)
      assert.equals(conn, seen.script.connection)
      assert.is_nil(seen.script.query:find('secret-pw', 1, true))
    end)
  end
end)
