-- Tests for enhance.nvim init module

describe("enhance.init", function()
  local enhance
  
  before_each(function()
    -- Reset module state before each test
    package.loaded["enhance"] = nil
    package.loaded["enhance.init"] = nil
    package.loaded["enhance.connections"] = nil
    enhance = require("enhance")
  end)
  
  describe("default_config", function()
    it("should have correct default values", function()
      local defaults = enhance._default_config
      assert.is_not_nil(defaults)
      assert.is_true(defaults.enabled)
      assert.is_table(defaults.connections)
      assert.equals(0, #defaults.connections)
      assert.is_table(defaults.keymaps)
      assert.equals("<F5>", defaults.keymaps.execute_query)
      assert.is_table(defaults.ui)
      assert.equals("split", defaults.ui.results_position)
      assert.is_true(defaults.ui.show_query_time)
    end)
  end)
  
  describe("setup", function()
    it('shares defaults with config and rejects invalid options before changing state', function()
      local config = require('enhance.config')
      assert.same(config.defaults(), enhance._default_config)
      enhance.setup({ enabled = false })
      local previous = enhance.get_config()
      assert.has_error(function() enhance.setup({ ui = { results_position = 'diagonal' } }) end)
      assert.equals(previous, enhance.get_config())
      assert.has_error(function() enhance.setup({ connections = 'invalid' }) end)
      assert.has_error(function() enhance.setup({ status_line = { position = 'middle' } }) end)
      assert.has_error(function() enhance.setup({ enabled = 'yes' }) end)
    end)
    it("should merge user config with defaults", function()
      enhance.setup({
        enabled = false,
        keymaps = {
          execute_query = "<leader>e",
        }
      })
      
      local config = enhance.get_config()
      assert.is_false(config.enabled)
      assert.equals("<leader>e", config.keymaps.execute_query)
      -- Should preserve defaults for unspecified options
      assert.is_table(config.ui)
      assert.equals("split", config.ui.results_position)
    end)
    
    it("should handle nil opts", function()
      enhance.setup(nil)
      local config = enhance.get_config()
      assert.is_not_nil(config)
      assert.is_true(config.enabled)
    end)
    
    it("should handle empty opts", function()
      enhance.setup({})
      local config = enhance.get_config()
      assert.is_not_nil(config)
      assert.is_true(config.enabled)
    end)
    
    it("should merge nested config correctly", function()
      enhance.setup({
        ui = {
          results_position = "vsplit",
        }
      })
      
      local config = enhance.get_config()
      assert.equals("vsplit", config.ui.results_position)
      -- Should preserve other ui defaults
      assert.is_true(config.ui.show_query_time)
    end)
    
    it("should merge connections config", function()
      local test_conns = {
        { name = "Test DB", type = "sqlite", path = "/tmp/test.db" }
      }
      enhance.setup({
        connections = test_conns
      })
      
      local config = enhance.get_config()
      assert.equals(1, #config.connections)
      assert.equals("Test DB", config.connections[1].name)
    end)
    
    it("should return early when enabled is false", function()
      enhance.setup({ enabled = false })
      local config = enhance.get_config()
      assert.is_false(config.enabled)
    end)
    
    it("should create user commands when enabled", function()
      enhance.setup({ enabled = true })
      
      -- Check that commands exist
      local commands = vim.api.nvim_get_commands({})
      assert.is_not_nil(commands.EnhanceToggle)
      assert.is_not_nil(commands.EnhanceStart)
      assert.is_not_nil(commands.EnhanceExplorer)
      assert.is_not_nil(commands.EnhanceResults)
      assert.is_not_nil(commands.EnhanceQuery)
      assert.is_not_nil(commands.EnhanceDeleteFile)
      assert.is_not_nil(commands.EnhanceStop)
    end)
  end)
  
  describe("connections option", function()
    it("an inline connections list is used (over connections_file)", function()
      enhance.setup({ enabled = true, connections = { { name = "Inline", type = "sqlite", path = ":memory:" } },
        connections_file = "/nonexistent/connections.json" })
      local names = vim.tbl_map(function(c) return c.name end, require("enhance.connections").get_connections())
      assert.same({ "Inline" }, names)
    end)
  end)

  describe("toggle", function()
    it("starts the workspace, or stops it when it's running", function()
      enhance.setup({ enabled = true })
      local explorer = require("enhance.explorer")
      local saved = { explorer.is_initialized, explorer.start, explorer.stop }
      local running, calls = false, {}
      explorer.is_initialized = function() return running end
      explorer.start = function() calls[#calls + 1] = "start"; running = true end
      explorer.stop = function() calls[#calls + 1] = "stop"; running = false end
      enhance.toggle()
      enhance.toggle()
      explorer.is_initialized, explorer.start, explorer.stop = saved[1], saved[2], saved[3]
      assert.same({ "start", "stop" }, calls)
      assert.is_true(enhance.get_config().enabled, "enabled is a setup option, left alone")
    end)
  end)

  describe("get_config", function()
    it("should return current config", function()
      enhance.setup({
        enabled = true,
        keymaps = {
          execute_query = "<leader>x",
        }
      })
      
      local config = enhance.get_config()
      assert.is_not_nil(config)
      assert.is_true(config.enabled)
      assert.equals("<leader>x", config.keymaps.execute_query)
    end)
    
    it("returns the config from the latest setup", function()
      enhance.setup({ enabled = true, max_rows = 500 })
      assert.equals(500, enhance.get_config().max_rows)
      enhance.setup({ enabled = true })
      assert.equals(10000, enhance.get_config().max_rows)
    end)
  end)
end)
