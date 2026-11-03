describe('enhance.completion', function()
  local completion = require('enhance.completion')

  it('builds a Dadbod URL for the selected SQL Server database', function()
    assert.equals(
      'sqlserver://db.example:1433/Example%20DB;user=reader%40work;password=p%40ss%3Bword;TrustServerCertificate=true',
      completion.sqlserver_url({
        type = 'sqlserver', server = 'db.example,1433', database = 'Example DB',
        user = 'reader@work', password = 'p@ss;word', trust_server_certificate = true,
      })
    )
    assert.equals('sqlserver://db.example/sample;user=reader', completion.sqlserver_url({
      type = 'mssql', host = 'db.example', database = 'sample', user = 'reader',
      trust_server_certificate = false,
    }))
    assert.is_nil(completion.sqlserver_url({ type = 'sqlite', path = '/tmp/sample.db' }))
  end)

  local function with_mode(how, fn)
    local enhance = require('enhance')
    local saved = enhance.get_config
    enhance.get_config = function() return { completion = how } end
    local ok, err = pcall(fn)
    enhance.get_config = saved
    if not ok then error(err) end
  end

  it('enhance.bod by default: no password in b:db, the [EB] omnifunc, the catalog starts loading', function()
    local catalog = require('enhance.catalog')
    catalog._reset()
    local saved_runner, fetched = catalog._new_runner, 0
    catalog._new_runner = function() return { run = function() fetched = fetched + 1 end } end
    local sql, sqlite = vim.api.nvim_create_buf(false, true), vim.api.nvim_create_buf(false, true)
    vim.bo[sql].filetype, vim.bo[sqlite].filetype = 'sql', 'sql'
    with_mode('bod', function()
      completion.setup(sql, { name = 'Dev', type = 'sqlserver', server = 'localhost', database = 'sample',
        user = 'reader', password = 'secret' })
      completion.setup(sqlite, { type = 'sqlite', path = '/tmp/sample.db' })
    end)
    catalog._new_runner = saved_runner
    assert.is_nil(vim.b[sql].db)
    assert.is_true(vim.b[sql].enhance_bod)
    assert.equals("v:lua.require'enhance.bod'.omnifunc", vim.bo[sql].omnifunc)
    assert.equals(1, fetched)
    assert.is_nil(vim.b[sqlite].enhance_bod)
    assert.not_equals("v:lua.require'enhance.bod'.omnifunc", vim.bo[sqlite].omnifunc)
    vim.api.nvim_buf_delete(sql, { force = true })
    vim.api.nvim_buf_delete(sqlite, { force = true })
  end)

  it('switching to dadbod and back leaves no trace of the other', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.bo[buf].filetype = 'sql'
    local conn = { name = 'Dev', type = 'sqlserver', server = 'localhost', database = 'sample', user = 'r', password = 'p' }
    with_mode('dadbod', function() completion.setup(buf, conn) end)
    assert.is_string(vim.b[buf].db)
    with_mode(false, function() completion.setup(buf, conn) end)
    assert.is_nil(vim.b[buf].db)
    assert.equals('', vim.bo[buf].omnifunc)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('completion = "dadbod": sets completion only in SQL Server query buffers', function()
    local sql = vim.api.nvim_create_buf(false, true)
    local other_sql = vim.api.nvim_create_buf(false, true)
    local sqlite = vim.api.nvim_create_buf(false, true)
    vim.bo[sql].filetype = 'sql'
    vim.bo[other_sql].filetype = 'sql'
    vim.bo[sqlite].filetype = 'sql'

    with_mode('dadbod', function()
      completion.setup(sql, {
        type = 'sqlserver', server = 'localhost', database = 'sample',
        user = 'reader', password = 'secret', trust_server_certificate = true,
      })
      completion.setup(other_sql, {
        type = 'sqlserver', host = 'other.example', database = 'other_db',
      })
      completion.setup(sqlite, { type = 'sqlite', path = '/tmp/sample.db' })
    end)

    assert.equals('sqlserver://localhost/sample;user=reader;password=secret;TrustServerCertificate=true', vim.b[sql].db)
    assert.equals('sqlserver://other.example/other_db', vim.b[other_sql].db, 'certificate validated by default')
    assert.equals('vim_dadbod_completion#omni', vim.bo[sql].omnifunc)
    assert.is_nil(vim.b[sqlite].db)
    assert.not_equals('vim_dadbod_completion#omni', vim.bo[sqlite].omnifunc)
    vim.api.nvim_buf_delete(sql, { force = true })
    vim.api.nvim_buf_delete(other_sql, { force = true })
    vim.api.nvim_buf_delete(sqlite, { force = true })
  end)
end)
