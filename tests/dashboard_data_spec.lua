describe('enhance dashboard SQL Server estimates', function()

  -- metadata goes through the helper (enhance.db.helper_rows); answer with the lines the parsers read
  local data = require('enhance.dashboard_data')
  local helper_rows = require('enhance.db.helper_rows')
  local saved_lines, saved_jobstart, calls
  before_each(function()
    saved_lines, saved_jobstart, calls = helper_rows.lines, vim.fn.jobstart, {}
    vim.fn.jobstart = function() error('dashboards must not start a CLI') end
  end)
  after_each(function() helper_rows.lines, vim.fn.jobstart = saved_lines, saved_jobstart end)
  ---@param answer fun(query: string): string[]? lines for the query (nil: the query failed)
  local function helper(answer)
    helper_rows.lines = function(connection, query, callback)
      calls[#calls + 1] = { connection = connection, query = query }
      local lines = answer(query)
      vim.schedule(function() callback(lines) end)
    end
  end

  it('parses catalog rows without treating sqlcmd footers as data', function()
    assert.same({
      { name = 'dbo.Artists', count = 1234 },
      { name = 'archive.Albums', count = 0 },
    }, data.parse_sqlserver_rows({ 'dbo.Artists|1234', 'archive.Albums | 0', '(2 rows affected)' }))
  end)

  it('fetches only top-eight metadata asynchronously and returns parsed counts', function()
    local received
    helper(function(query)
      assert.is_not_nil(query:find('TOP (8)', 1, true))
      assert.is_not_nil(query:find('sys.partitions', 1, true))
      return { 'dbo.Artists|1200', 'dbo.Albums|350', '(2 rows affected)' }
    end)
    data.fetch_sqlserver_rows({ type = 'sqlserver', server = 'local', database = 'demo' },
      function(rows) received = rows end)
    assert.is_true(vim.wait(200, function() return received ~= nil end, 10))
    assert.same({ { name = 'dbo.Artists', count = 1200 }, { name = 'dbo.Albums', count = 350 } }, received)
  end)

  it('hands the whole connection (password included) to the helper, never to a command line', function()
    helper(function() return {} end)
    local conn = { server = 'local', database = 'demo', user = 'sa', password = 'first-private' }
    data.fetch_sqlserver_rows(conn, function() end)
    assert.equals(conn, calls[1].connection)
    assert.is_nil(calls[1].query:find('private', 1, true))
  end)

  it('keeps the dashboard usable when metadata cannot be retrieved', function()
    local called = false
    helper(function() return nil end)
    data.fetch_sqlserver_rows({ type = 'sqlserver', server = 'local', database = 'demo' },
      function(rows)
        assert.is_nil(rows)
        called = true
      end)
    assert.is_true(vim.wait(200, function() return called end, 10))
  end)

  it('fetches used space from all database data files without counting log files', function()
    assert.equals(1536, data.parse_database_size({ '1536', '(1 row affected)' }))
    assert.is_nil(data.parse_database_size({ 'NULL', '(1 row affected)' }))
    local received
    helper(function(query)
      assert.is_not_nil(query:find("FILEPROPERTY(name, 'SpaceUsed')", 1, true))
      assert.is_not_nil(query:find('sys.database_files', 1, true))
      assert.is_not_nil(query:find('WHERE type = 0', 1, true))
      assert.is_not_nil(query:find(' * 8 AS data_kb', 1, true))
      return { '2048', '(1 row affected)' }
    end)
    data.fetch_database_size({ type = 'sqlserver', server = 'local', database = 'demo' },
      function(size) received = size end)
    assert.is_true(vim.wait(200, function() return received ~= nil end, 10))
    assert.equals(2048, received)
  end)

  it('fetches pinned tables outside the top eight, handling bare and qualified names', function()
    local received
    helper(function(query)
      assert.is_not_nil(query:find("t.name IN (N'Artists')", 1, true))
      assert.is_not_nil(query:find("SCHEMA_NAME(t.schema_id) = N'dbo' AND t.name = N'O''Brien'", 1, true))
      assert.is_nil(query:find('TOP (8)', 1, true))
      return { 'dbo.Artists|210', "dbo.O'Brien|75" }
    end)
    data.fetch_pinned_rows({ type = 'sqlserver', server = 'local', database = 'demo' },
      { 'Artists', "dbo.O'Brien" }, function(rows) received = rows end)
    assert.is_true(vim.wait(200, function() return received ~= nil end, 10))
    assert.same({ { name = 'dbo.Artists', count = 210 }, { name = "dbo.O'Brien", count = 75 } }, received)
  end)

  it('matches pinned quoted schema and table components without confusing dots or apostrophes', function()
    local received
    helper(function(query)
      assert.is_not_nil(query:find("SCHEMA_NAME(t.schema_id) = N'a.b' AND t.name = N'O''Brien'", 1, true))
      assert.is_not_nil(query:find("SCHEMA_NAME(t.schema_id) = N'a' AND t.name = N'b.O''Brien'", 1, true))
      return {}
    end)
    data.fetch_pinned_rows({ type = 'sqlserver', server = 'local', database = 'demo' },
      { "[a.b].[O'Brien]", "[a].[b.O'Brien]" }, function(rows) received = rows end)
    assert.is_true(vim.wait(200, function() return received ~= nil end, 10))
  end)

  it('fetches columns, real indexes, and allocated data size for pinned tables in one query', function()
    local received
    helper(function(query)
      assert.is_not_nil(query:find('sys.columns', 1, true))
      assert.is_not_nil(query:find('sys.indexes', 1, true))
      assert.is_not_nil(query:find('i.index_id > 0', 1, true))
      assert.is_not_nil(query:find('sys.allocation_units', 1, true))
      assert.is_not_nil(query:find('p.index_id IN (0, 1)', 1, true))
      assert.is_not_nil(query:find("t.name IN (N'Artists')", 1, true))
      assert.is_not_nil(query:find("SCHEMA_NAME(t.schema_id) = N'dbo' AND t.name = N'O''Brien'", 1, true))
      return { 'dbo.Artists|12|3|2048', "dbo.O'Brien|0|0|0", '(2 rows affected)' }
    end)
    data.fetch_pinned_details({ type = 'sqlserver', server = 'local', database = 'demo' },
      { 'Artists', "dbo.O'Brien" }, function(details) received = details end)
    assert.is_true(vim.wait(200, function() return received ~= nil end, 10))
    assert.same({
      { name = 'dbo.Artists', columns = 12, indexes = 3, data_kb = 2048 },
      { name = "dbo.O'Brien", columns = 0, indexes = 0, data_kb = 0 },
    }, received)
  end)
end)
