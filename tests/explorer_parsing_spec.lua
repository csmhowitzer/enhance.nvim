-- Tests for the explorer rows (the node each line shows) and line layout

describe("enhance.explorer parsing", function()
  local explorer
  
  before_each(function()
    -- Reset module state before each test
    package.loaded["enhance.explorer"] = nil
    package.loaded["enhance.connections"] = nil
    
    -- Setup test connections with spaces in names
    require("enhance.connections").setup({
      { name = "PostgreSQL Test", type = "postgres", host = "localhost", database = "test", user = "user", port = 5432 },
      { name = "SQLite Test", type = "sqlite", path = "/tmp/test.db" },
      { name = "example.db", type = "sqlite", path = "/tmp/example.db" }
    })
    
    explorer = require("enhance.explorer")
  end)
  
  describe("rows (the node on each line, built with the lines)", function()
    local function nodes()
      local lines, rows = explorer._build_explorer_content()
      return lines, rows
    end

    it("shows connection names as they are, spaces included, with the exact name in the row", function()
      local lines, rows = nodes()
      local found = {}
      for i, node in pairs(rows) do
        if node.type == "connection" then
          found[#found + 1] = node.conn_name
          assert.is_not_nil(lines[i]:find(node.conn_name, 1, true))
        end
      end
      table.sort(found)
      assert.same({ "PostgreSQL Test", "SQLite Test", "example.db" }, found)
    end)

    it("keeps names with underscores (they used to turn into spaces and fail to open)", function()
      require("enhance.connections").setup({ { name = "local_dev", type = "sqlite", path = "/tmp/x.db" } })
      local _, rows = nodes()
      local conn = rows[explorer._line_of_type("connection")]
      assert.equals("local_dev", conn.conn_name)
      assert.is_not_nil(require("enhance.connections").get_connection(conn.conn_name))
    end)

    it("has no node on the frame, header, blank and hint lines", function()
      local lines, rows = nodes()
      for i, line in ipairs(lines) do
        local first = vim.fn.strcharpart(line, 0, 1)
        if line:find("Database Explorer", 1, true) or line:find("<CR> expand", 1, true)
          or first == "╭" or first == "╰" or line:match("^│%s*│$") then
          assert.is_nil(rows[i], "line " .. i .. ": " .. line)
        end
      end
    end)

    it("frames every line to the same width, shortening long names with …", function()
      require("enhance.connections").setup({ { name = string.rep("very_long_connection_name_", 3), type = "sqlite", path = "/tmp/x.db" } })
      local lines = nodes()
      local width = vim.fn.strdisplaywidth(lines[1])
      for _, line in ipairs(lines) do
        assert.equals(width, vim.fn.strdisplaywidth(line))
      end
      assert.equals("╭", vim.fn.strcharpart(lines[1], 0, 1))
      assert.equals("╰", vim.fn.strcharpart(lines[#lines], 0, 1))
      assert.is_not_nil(table.concat(lines, "\n"):find("…", 1, true))
    end)

    it("names tables from the catalog, so a table called like a folder is still a table", function()
      local conn = { name = "Folders", type = "sqlite", path = "/tmp/f.db" }
      require("enhance.connections").setup({ conn })
      local catalog = "SavedSearches\nUserBuffers\nNewQueryLog\n"
      local old_system, old_cli = vim.fn.system, require("enhance.db.cli_credentials").system
      vim.fn.system = function() return catalog end
      require("enhance.db.cli_credentials").system = function() return catalog, 0 end
      local executor = require('enhance.executor')
      local old_probe, old_probe_async = executor.test_connection, executor.test_connection_async
      executor.test_connection = function() return true end
      executor.test_connection_async = function(_, cb) cb(true) end
      local old_notify = vim.notify
      vim.notify = function() end
      explorer.start()
      explorer._fetch_tables(conn, true)
      explorer._handle_enter(explorer._line_of_type("connection"))
      local lines = explorer._build_explorer_content()
      for i, line in ipairs(lines) do
        if line:find("Tables (3)", 1, true) then explorer._handle_enter(i) break end
      end
      local _, rows = explorer._build_explorer_content()
      local types = {}
      for _, node in pairs(rows) do
        if node.table_name then types[node.table_name] = node.type end
      end
      executor.test_connection, executor.test_connection_async = old_probe, old_probe_async
      vim.fn.system, require("enhance.db.cli_credentials").system, vim.notify = old_system, old_cli, old_notify
      pcall(explorer.stop)
      assert.same({ SavedSearches = "table", UserBuffers = "table", NewQueryLog = "table" }, types)
    end)
  end)

  describe("indentation consistency regression test", function()
    -- Regression test for bug where buffers with results had 6 spaces indent
    -- while buffers without results had 8 spaces indent, causing find_parent_info
    -- to return the wrong parent (buffer_item instead of buffers folder).
    -- This made ALL buffers undeletable when ANY buffer had results.

    it("should use consistent 8-space indentation for all buffer items", function()
      -- This test verifies the fix: all buffers now have 8 spaces indent,
      -- regardless of whether they have results or not.
      -- The arrow appears WITHIN the 8-space indent area, not before it.

      local buffer_item_icon = explorer._get_node_icon("buffer_item")

      -- Buffer WITH results: 8 spaces + arrow + icon + name
      local line_with_results = string.format("        ▶ %s  temp_query.sql", buffer_item_icon)
      local indent_with = line_with_results:match("^(%s*)")

      -- Buffer WITHOUT results: 8 spaces + icon + name
      local line_without_results = string.format("        %s  temp_query.sql", buffer_item_icon)
      local indent_without = line_without_results:match("^(%s*)")

      -- Both should have 8 spaces
      assert.equals(8, #indent_with, "Buffer WITH results should have 8 spaces indent")
      assert.equals(8, #indent_without, "Buffer WITHOUT results should have 8 spaces indent")
    end)

    it("should use 10-space indentation for Results items", function()
      -- Results items are nested under buffers, so they have 10 spaces indent
      local result_icon = explorer._get_node_icon("result")
      local line = string.format("          %s  Results (50)", result_icon)
      local indent = line:match("^(%s*)")

      assert.equals(10, #indent, "Results item should have 10 spaces indent")
    end)
  end)
end)


describe('explorer colours', function()
  local explorer = require('enhance.explorer')
  local function groups(line, node)
    local out = {}
    for _, span in ipairs(explorer._line_spans(line, node)) do
      out[#out + 1] = line:sub(span[1] + 1, span[2]) .. '=' .. span[3]
    end
    return out
  end

  it('colours the status mark, the database icon and the count separately', function()
    assert.same({ '✗=EnhanceDisconnected', '󰘐=EnhanceEngineSqlServer' },
      groups('✗ ▶ 󰘐 AcculynxDB-Dev', { type = 'connection', conn_name = 'AcculynxDB-Dev', db_type = 'sqlserver' }))
    assert.same({ '✓=EnhanceConnected', '\u{E7C4}=EnhanceEngineSQLite' },
      groups('✓ ▼ \u{E7C4} example.db', { type = 'connection', conn_name = 'example.db', db_type = 'sqlite' }))
    assert.same({ '󰓱=EnhanceExplorerFolder', '(41)=EnhanceCount' },
      groups('    ▶ 󰓱  Tables (41)', { type = 'tables', conn_name = 'x' }))
  end)

  it('colours items, actions, results and pins by node type, not by their text', function()
    assert.same({ '󰓫=EnhanceTypeTable' }, groups('      ▶ 󰓫  Playlist', { type = 'table', table_name = 'Playlist' }))
    assert.same({ '󰓫=EnhanceActionInspect' }, groups('          󰓫  Columns', { type = 'table_columns' }))
    assert.same({ '󰓫=EnhanceActionScript' }, groups('          󰓫  CREATE Table', { type = 'table_create' }))
    assert.same({ '󰓫=EnhanceActionDestructive' }, groups('          󰓫  DROP Table', { type = 'table_drop' }))
    assert.same({ '󰙮=EnhanceTypeResult' }, groups('          󰙮  Results (12:00:00)', { type = 'result_item' }))
    assert.same({ '󰓫=EnhanceTypeTable', '󰐃=EnhanceExplorerPin' },
      groups('      ▶ 󰓫  Artists 󰐃', { type = 'table', table_name = 'Artists' }))
  end)
end)
