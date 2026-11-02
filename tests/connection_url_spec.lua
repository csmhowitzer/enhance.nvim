-- Connection URLs: every form splits into the right fields; the password never ends up in another field.
describe('connection URLs', function()
  local config = require('enhance.config')
  local parse = config._parse_connection_url

  local function ok(url)
    local conn, err = parse(url)
    assert(conn, err)
    return conn
  end

  it('SQL Server: user:password@host:port/db (the review case)', function()
    local c = ok('sqlserver://sa:pw@host:1433/db')
    assert.same({ type = 'sqlserver', user = 'sa', password = 'pw', server = 'host', port = 1433, database = 'db' }, c)
  end)

  it('SQL Server: the ;key=value form, host,port and host\\instance', function()
    local c = ok('sqlserver://db.example:1433/Example%20DB;user=reader%40work;password=p%40ss%3Bword;TrustServerCertificate=yes;')
    assert.same({ type = 'sqlserver', server = 'db.example', port = 1433, database = 'Example DB',
      user = 'reader@work', password = 'p@ss;word', trust_server_certificate = true }, c)
    assert.equals(1444, ok('sqlserver://host,1444/db').port)
    assert.equals('host\\SQLEXPRESS', ok('sqlserver://host\\SQLEXPRESS/db').server)
    assert.is_nil(ok('sqlserver://host/db').user, 'integrated security')
  end)

  it('the SQL Server port reaches the helper as host,port, never inside the server name', function()
    local body = require('enhance.db.sqlserver_helper').encode_request(ok('sqlserver://sa:pw@host:1433/db'), 'SELECT 1')
    local request = vim.json.decode(body)
    assert.equals('host,1433', request.connection.server)
    assert.equals('pw', request.connection.password)
    assert.is_nil(request.connection.server:find('pw', 1, true))
  end)

  it('passwords with @ : / and %-encoding', function()
    assert.equals('p@ss', ok('mysql://user:p@ss@host:3306/db').password)
    assert.equals('p@ss', ok('mysql://user:p%40ss@host/db').password)
    assert.equals('a:b/c', ok('postgresql://u:a:b%2Fc@h/db').password)
    assert.equals('host', ok('mysql://user:p@ss@host:3306/db').host)
  end)

  it('options are read as options, not glued to the database', function()
    local pg = ok('postgresql://user:pw@localhost:5544/app?sslmode=require&application_name=x')
    assert.equals('app', pg.database)
    assert.equals('require', pg.ssl_mode)
    assert.equals(5544, pg.port)
    local my = ok('mysql://user@db:3307/shop?ssl-mode=VERIFY_IDENTITY')
    assert.equals('shop', my.database)
    assert.equals('verify-full', my.ssl_mode)
    assert.equals('mysql', my.type)
  end)

  it('default ports and IPv6 hosts', function()
    assert.equals(3306, ok('mysql://u@h/db').port)
    assert.equals(5432, ok('postgres://u@h/db').port)
    local v6 = ok('postgres://u@[::1]:6543/db')
    assert.equals('::1', v6.host)
    assert.equals(6543, v6.port)
  end)

  it('rejects bad URLs without echoing them (they may hold a password)', function()
    for _, url in ipairs({ 'sqlserver://sa:secretpw@host:99999/db', 'mysql://secretpw@host', 'postgres://u:secretpw@/db',
      'mysql://h/db' }) do
      local conn, err = parse(url)
      assert.is_nil(conn, url)
      assert.is_string(err)
      assert.is_nil(err:find('secretpw', 1, true))
    end
  end)

  it('SQLite is unchanged', function()
    assert.same({ type = 'sqlite', path = '/tmp/x.db' }, ok('sqlite:///tmp/x.db'))
  end)
end)

describe('connections file permissions', function()
  local config = require('enhance.config')
  local saved_notify, notes, path

  before_each(function()
    config._reset_readable_warnings()
    saved_notify, notes = vim.notify, {}
    vim.notify = function(msg, level) notes[#notes + 1] = { msg, level } end
    path = vim.fn.tempname() .. '-connections.json'
    vim.fn.writefile({ '[]' }, path)
  end)
  after_each(function()
    vim.notify = saved_notify
    vim.fn.delete(path)
  end)

  it('warns once when other users can read it', function()
    vim.uv.fs_chmod(path, tonumber('644', 8))
    config.load_connections(path)
    config.load_connections(path)
    assert.equals(1, #notes)
    assert.equals(vim.log.levels.WARN, notes[1][2])
    assert.matches('chmod 600', notes[1][1])
  end)

  it('stays quiet for 600', function()
    vim.uv.fs_chmod(path, tonumber('600', 8))
    config.load_connections(path)
    assert.equals(0, #notes)
  end)
end)
