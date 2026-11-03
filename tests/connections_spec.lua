-- Tests for enhance.nvim connections module

describe("enhance.connections", function()
  local connections
  
  before_each(function()
    -- Reset module state before each test
    package.loaded["enhance.connections"] = nil
    connections = require("enhance.connections")
  end)
  
  describe("setup", function()
    it("has no connections when none are configured (no made-up default)", function()
      connections.setup({})
      assert.equals(0, #connections.get_connections())
      connections.setup(nil)
      assert.equals(0, #connections.get_connections())
    end)

    it("should use provided connections", function()
      local test_conns = {
        {
          name = "My DB",
          type = "sqlite",
          path = "/tmp/test.db",
        },
        {
          name = "Another DB",
          type = "postgres",
          host = "localhost",
        }
      }
      connections.setup(test_conns)
      local conns = connections.get_connections()
      assert.equals(2, #conns)
      assert.equals("My DB", conns[1].name)
      assert.equals("Another DB", conns[2].name)
    end)
  end)
  
  describe("get_connections", function()
    it("should return empty list initially", function()
      -- Don't call setup, just get connections
      local conns = connections.get_connections()
      assert.is_table(conns)
    end)
    
    it("should return configured connections", function()
      local test_conns = {
        { name = "DB1", type = "sqlite", path = "/tmp/db1.db" },
        { name = "DB2", type = "sqlite", path = "/tmp/db2.db" },
      }
      connections.setup(test_conns)
      local conns = connections.get_connections()
      assert.equals(2, #conns)
    end)
  end)
  
  describe("get_connection", function()
    before_each(function()
      local test_conns = {
        { name = "DB1", type = "sqlite", path = "/tmp/db1.db" },
        { name = "DB2", type = "postgres", host = "localhost" },
        { name = "DB3", type = "mysql", host = "localhost" },
      }
      connections.setup(test_conns)
    end)
    
    it("should find connection by name", function()
      local conn = connections.get_connection("DB2")
      assert.is_not_nil(conn)
      assert.equals("DB2", conn.name)
      assert.equals("postgres", conn.type)
    end)
    
    it("should return nil for non-existent connection", function()
      local conn = connections.get_connection("NonExistent")
      assert.is_nil(conn)
    end)
    
    it("should find first connection", function()
      local conn = connections.get_connection("DB1")
      assert.is_not_nil(conn)
      assert.equals("sqlite", conn.type)
    end)
    
    it("should find last connection", function()
      local conn = connections.get_connection("DB3")
      assert.is_not_nil(conn)
      assert.equals("mysql", conn.type)
    end)
  end)
  
  describe("set_current and get_current", function()
    local test_conn
    
    before_each(function()
      test_conn = {
        name = "Test DB",
        type = "sqlite",
        path = "/tmp/test.db",
      }
    end)
    
    it("should return nil initially", function()
      local current = connections.get_current()
      assert.is_nil(current)
    end)
    
    it("should set and get current connection", function()
      connections.set_current(test_conn)
      local current = connections.get_current()
      assert.is_not_nil(current)
      assert.equals("Test DB", current.name)
      assert.equals("sqlite", current.type)
    end)
    
    it("should update current connection", function()
      local conn1 = { name = "DB1", type = "sqlite", path = "/tmp/db1.db" }
      local conn2 = { name = "DB2", type = "postgres", host = "localhost" }
      
      connections.set_current(conn1)
      assert.equals("DB1", connections.get_current().name)
      
      connections.set_current(conn2)
      assert.equals("DB2", connections.get_current().name)
    end)
  end)

  it('connects asynchronously and ignores an older probe after a newer selection', function()
    local executor = require('enhance.executor')
    local old_probe, old_notify = executor.test_connection_async, vim.notify
    local callbacks, cancelled = {}, 0
    executor.test_connection_async = function(_, callback)
      callbacks[#callbacks + 1] = callback
      return { kill = function() cancelled = cancelled + 1 end }
    end
    vim.notify = function() end
    local ok, err = pcall(function()
      local first, second = { name = 'First' }, { name = 'Second' }
      connections.connect_async(first)
      connections.connect_async(second)
      assert.equals(1, cancelled)
      callbacks[1](true)
      assert.is_nil(connections.get_current())
      callbacks[2](true)
      assert.equals('Second', connections.get_current().name)
    end)
    executor.test_connection_async, vim.notify = old_probe, old_notify
    if not ok then error(err) end
  end)
end)

describe('buffer connections', function()
  local connections = require('enhance.connections')
  it('keep no password (or URL) in b:enhance_connection; for_buffer finds the full connection by name', function()
    local full = { name = 'Secret DB', type = 'sqlserver', server = 'h', database = 'd', user = 'u',
      password = 'hunter22', url = 'sqlserver://u:hunter22@h/d' }
    local saved = connections.get_connection
    connections.get_connection = function(name) return name == 'Secret DB' and full or nil end
    local buf = vim.api.nvim_create_buf(false, true)
    connections.set_buffer(buf, full)
    local stored = vim.b[buf].enhance_connection
    assert.is_nil(stored.password)
    assert.is_nil(stored.url)
    assert.equals('Secret DB', stored.name)
    assert.is_nil(vim.inspect(vim.b[buf].enhance_connection):find('hunter22', 1, true))
    assert.equals(full, connections.for_buffer(buf))
    connections.get_connection = saved
    vim.api.nvim_buf_delete(buf, { force = true })
  end)
end)

describe('connections file with a bad entry', function()
  it('loads the good connections and reports the bad ones once', function()
    local path = vim.fn.tempname() .. '.json'
    vim.fn.writefile({ vim.json.encode({
      { name = 'Good', url = 'sqlite:/tmp/good.db' },
      { name = 'No url' },
      { name = 'Bad port', url = 'mysql://u@h:99999/db' },
      { name = 'Also good', url = 'postgresql://u:pw@h/app' },
    }) }, path)
    vim.uv.fs_chmod(path, tonumber('600', 8)) -- (a readable file gets its own warning)
    local saved, notes = vim.notify, {}
    vim.notify = function(msg, level) notes[#notes + 1] = { msg, level } end
    local connections = require('enhance.connections')
    connections.setup(path)
    vim.notify = saved
    vim.fn.delete(path)
    local names = vim.tbl_map(function(c) return c.name end, connections.get_connections())
    assert.same({ 'Good', 'Also good' }, names)
    assert.equals(1, #notes)
    assert.matches("Connection #2: missing 'name' or 'url'", notes[1][1], 1, true)
    assert.matches('Connection #3 (Bad port)', notes[1][1], 1, true)
    assert.is_nil(notes[1][1]:find('pw', 1, true), 'URLs (passwords) never appear in the message')
  end)
end)
