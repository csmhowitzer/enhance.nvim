-- enhance.nvim - Database UI enhancement for Neovim
-- Main module entry point

local M = {}

---@class EnhanceConfig
---@field enabled boolean Enable the plugin
---@field connections_file string Path to connections JSON file (vim-dadbod-ui format)
---@field keymaps table Keymap configuration
---@field ui table UI configuration
---@field ui.dashboard table? Dashboard appearance (card_border: highlight group)
---@field status_line table Status line configuration

---@type EnhanceConfig
local default_config = require('enhance.config').defaults()

---@type EnhanceConfig
M.config = {}

---Define every highlight group (theme-borrowed defaults, `highlights` overrides); re-run on ColorScheme
function M.setup_highlights()
  require('enhance.highlights').setup(M.config and M.config.highlights)
end

---Setup enhance.nvim with user configuration
---@param opts EnhanceConfig? User configuration options
function M.setup(opts)
  -- Merge user config with defaults
  if opts ~= nil and type(opts) ~= 'table' then error('Enhance setup options must be a table', 2) end
  local config = require('enhance.config')
  local unknown = config.unknown_keys(opts)
  if #unknown > 0 then
    vim.notify('Enhance: ignored setup options:\n  ' .. table.concat(unknown, '\n  '), vim.log.levels.WARN)
  end
  local candidate = config.merge(opts)
  local valid, err = config.validate_config(candidate)
  if not valid then error('Invalid Enhance configuration: ' .. err, 2) end
  M.config = candidate
  require('enhance.query_window').remember_defaults() -- your line-number settings, for query windows

  if not M.config.enabled then
    return
  end

  -- Setup highlights
  M.setup_highlights()

  -- Re-apply highlights on colorscheme change (following scratch-manager pattern)
  vim.api.nvim_create_autocmd("ColorScheme", {
    group = vim.api.nvim_create_augroup("EnhanceHighlights", { clear = true }),
    callback = function()
      M.setup_highlights()
    end,
  })

  -- Initialize modules - load connections from file
  -- an inline `connections` list wins over connections_file
  local inline = M.config.connections
  require("enhance.connections").setup(type(inline) == "table" and #inline > 0 and inline or M.config.connections_file)
  require("enhance.syntax").setup()

  -- Create user commands
  vim.api.nvim_create_user_command("EnhanceToggle", function()
    M.toggle()
  end, { desc = "Start or stop the enhance workspace" })

  vim.api.nvim_create_user_command("EnhanceStart", function()
    require("enhance.explorer").start()
  end, { desc = "Start enhance workspace" })

  vim.api.nvim_create_user_command("EnhanceExplorer", function()
    require("enhance.explorer").toggle()
  end, { desc = "Toggle database explorer" })

  vim.api.nvim_create_user_command("EnhanceResults", function()
    require("enhance.explorer").toggle_results()
  end, { desc = "Toggle results window" })

  vim.api.nvim_create_user_command("EnhanceRefresh", function()
    require("enhance.explorer").refresh()
  end, { desc = "Refresh explorer (clear cache and redraw)" })

  vim.api.nvim_create_user_command("EnhanceQuery", function()
    require("enhance.explorer").new_query()
  end, { desc = "Create new query" })

  vim.api.nvim_create_user_command("EnhanceDeleteFile", function(opts)
    require("enhance.explorer").delete_file(opts.args)
  end, { nargs = "?", desc = "Delete file (current buffer or specified filename)" })

  vim.api.nvim_create_user_command("EnhanceStop", function()
    require("enhance.explorer").stop()
  end, { desc = "Stop enhance workspace" })

  vim.api.nvim_create_user_command("EnhanceToggleFormatting", function()
    require("enhance.config").toggle_formatting()
  end, { desc = "Toggle result formatting (parser + formatter)" })

  vim.api.nvim_create_user_command("EnhanceCancel", function()
    -- from a results buffer, cancel the query that fills it; else the current query buffer's
    local buf = vim.api.nvim_get_current_buf()
    local query_bufnr = require("enhance.result_state").get(buf, "enhance_query_bufnr") or buf
    require("enhance.executor").cancel_query(query_bufnr)
  end, { desc = "Cancel the running query" })

  vim.api.nvim_create_user_command("EnhanceDisconnect", function()
    require("enhance.connections").disconnect()
  end, { desc = "Disconnect from current database" })

  M.setup_keymaps()
end

---Key under the configured prefix (keymaps.prefix, default <leader>o), or nil when prefixed keys are off
---@param suffix string
---@return string|nil
function M.prefixed(suffix)
  -- Before setup() (e.g. modules used directly), fall back to the default prefix
  local keymaps = M.config.keymaps or require("enhance.config").defaults().keymaps
  local prefix = keymaps.prefix
  if not prefix or prefix == "" then
    return nil
  end
  return prefix .. suffix
end

---Delete the current query file after one yes/no prompt that names it. Only Enhance query files (tmp or
---saved, in Enhance's storage) can be deleted; any other buffer is refused.
function M.confirm_delete_file()
  local explorer = require("enhance.explorer")
  local path = explorer.current_query_file()
  if not path then
    vim.notify("Not an Enhance query file", vim.log.levels.WARN)
    return
  end
  if vim.fn.confirm("Delete " .. vim.fn.fnamemodify(path, ":t") .. "?", "&Yes\n&No", 2) == 1 then
    explorer.delete_confirmed(path)
  end
end

---Global keys under keymaps.prefix (default <leader>o)
function M.setup_keymaps()
  local function map(suffix, fn, desc)
    local lhs = M.prefixed(suffix)
    if lhs then
      vim.keymap.set("n", lhs, fn, { desc = desc })
    end
  end
  local prefix = M.prefixed("")
  if prefix then
    local ok, wk = pcall(require, "which-key")
    if ok and wk.add then
      wk.add({ { prefix, group = "enhance (database)" } })
    end
  end

  -- Smart key: starts the workspace if not initialized, otherwise toggles the explorer
  local function explorer_key()
    local explorer = require("enhance.explorer")
    if explorer.is_initialized() then
      explorer.toggle()
    else
      explorer.start()
    end
  end
  map("e", explorer_key, "Database [E]xplorer")
  -- keymaps.toggle: the same, on one key of your choosing (e.g. <leader>a)
  local toggle = M.config and M.config.keymaps and M.config.keymaps.toggle
  if type(toggle) == "string" and toggle ~= "" then
    vim.keymap.set("n", toggle, explorer_key, { desc = "Database explorer (show/hide)" })
  end
  map("q", function()
    require("enhance.explorer").new_query()
  end, "New [Q]uery")
  map("r", function()
    require("enhance.explorer").toggle_results()
  end, "Toggle [R]esults")
  -- <prefix>j (JSON field) and <prefix>h (type headers) only make sense in results: set there, per buffer
  map("x", function()
    require("enhance.connections").disconnect()
  end, "Disconnect (e[X]it)")
  map("d", M.confirm_delete_file, "[D]elete query file (asks first)")
end

---Toggle plugin enabled state
---Start the workspace, or stop it if it's running (:EnhanceToggle). It used to flip `enabled`, which only
---matters at setup, so it did nothing.
function M.toggle()
  local explorer = require("enhance.explorer")
  if explorer.is_initialized() then explorer.stop() else explorer.start() end
end

---Get current configuration
---@return EnhanceConfig
function M.get_config()
  return M.config
end

-- Expose for testing
M._default_config = default_config

return M
