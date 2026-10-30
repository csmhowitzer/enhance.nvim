-- T-SQL colours for SQL Server buffers; other engines and plain .sql files keep treesitter by default
describe('enhance.syntax', function()
  local syntax = require('enhance.syntax')
  local api = require('enhance.api')
  local connections = require('enhance.connections')
  local enhance = require('enhance')
  local conns = {
    { name = 'Dev SQL', type = 'sqlserver', server = 'localhost', database = 'd', user = 'u', password = 'p' },
    { name = 'Local PG', type = 'postgresql', host = 'localhost', database = 'd', user = 'u' },
  }
  local old_get, old_list, old_syntax
  before_each(function()
    old_get, old_list = connections.get_connection, connections.get_connections
    old_syntax = enhance.config.syntax
    connections.get_connections = function() return conns end
    connections.get_connection = function(name)
      for _, c in ipairs(conns) do if c.name == name then return c end end
    end
  end)
  after_each(function()
    connections.get_connection, connections.get_connections = old_get, old_list
    enhance.config.syntax = old_syntax
  end)

  local function sql_buf()
    local buf = vim.api.nvim_create_buf(true, false)
    vim.bo[buf].filetype = 'sql'
    return buf
  end

  it('gives enhance query buffers on SQL Server the T-SQL syntax', function()
    local buf = sql_buf()
    vim.b[buf].enhance_connection = conns[1]
    syntax.apply(buf)
    assert.equals('enhance_tsql', vim.bo[buf].syntax)
  end)

  it('gives buffers attached to SQL Server (DB pads) the T-SQL syntax', function()
    local buf = sql_buf()
    assert.is_true(api.attach(buf, 'Dev SQL'))
    assert.equals('enhance_tsql', vim.bo[buf].syntax)
  end)

  it('leaves other engines and plain .sql files alone by default', function()
    local pg = sql_buf()
    vim.b[pg].enhance_connection = conns[2]
    syntax.apply(pg)
    assert.are_not.equals('enhance_tsql', vim.bo[pg].syntax)
    local plain = sql_buf()
    syntax.apply(plain)
    assert.are_not.equals('enhance_tsql', vim.bo[plain].syntax)
  end)

  it('with all_sql_files, plain .sql files get it too, but never buffers of another engine', function()
    enhance.config.syntax = { tsql = true, all_sql_files = true }
    local plain = sql_buf()
    syntax.apply(plain)
    assert.equals('enhance_tsql', vim.bo[plain].syntax)
    local pg = sql_buf()
    vim.b[pg].enhance_connection = conns[2]
    syntax.apply(pg)
    assert.are_not.equals('enhance_tsql', vim.bo[pg].syntax)
  end)

  it('can be turned off', function()
    enhance.config.syntax = { tsql = false, all_sql_files = true }
    local buf = sql_buf()
    vim.b[buf].enhance_connection = conns[1]
    syntax.apply(buf)
    assert.are_not.equals('enhance_tsql', vim.bo[buf].syntax)
  end)

  it('colours each T-SQL piece with its own group (linked to standard ones)', function()
    local buf = sql_buf()
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
      "DECLARE @Id INT = 1; -- note",
      "SELECT TOP (5) [Name] FROM #Recent WITH (NOLOCK) WHERE x = N'a''b'",
      "GO",
    })
    vim.api.nvim_set_current_buf(buf)
    vim.b[buf].enhance_connection = conns[1]
    syntax.apply(buf)
    local function group(row, col)
      return vim.fn.synIDattr(vim.fn.synID(row, col, 1), 'name')
    end
    assert.equals('enhanceTsqlStatement', group(1, 1)) -- DECLARE
    assert.equals('enhanceTsqlVariable', group(1, 10)) -- @Id
    assert.equals('enhanceTsqlType', group(1, 14)) -- INT
    assert.equals('enhanceTsqlComment', group(1, 22)) -- -- note
    assert.equals('enhanceTsqlTodo', group(1, 25)) -- NOTE inside a comment
    assert.equals('enhanceTsqlStatement', group(2, 8)) -- TOP
    assert.equals('enhanceTsqlQuoted', group(2, 16)) -- [Name]
    assert.equals('enhanceTsqlTemp', group(2, 28)) -- #Recent
    assert.equals('enhanceTsqlKeyword', group(2, 43)) -- NOLOCK
    assert.equals('enhanceTsqlString', group(2, 63)) -- N'a''b'
    assert.equals('enhanceTsqlBatch', group(3, 1)) -- GO
  end)
end)
