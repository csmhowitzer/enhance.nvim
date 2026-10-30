-- Highlight groups borrow the colour scheme, never italicise UI chrome, and user overrides always win
describe('enhance.highlights', function()
  local highlights = require('enhance.highlights')
  local enhance = require('enhance')

  local function get(name) return vim.api.nvim_get_hl(0, { name = name }) end

  after_each(function()
    vim.api.nvim_set_hl(0, 'Function', {})
    enhance.config.highlights = {}
    for name in pairs(highlights.defaults()) do vim.api.nvim_set_hl(0, name, {}) end
    enhance.setup_highlights()
  end)

  it('borrows the colour scheme’s colours', function()
    vim.api.nvim_set_hl(0, 'Function', { fg = 0x123456 })
    for name in pairs(highlights.defaults()) do vim.api.nvim_set_hl(0, name, {}) end
    highlights.setup()
    assert.equals(0x123456, get('EnhanceStatusConnection').fg)
    assert.equals(0x123456, get('EnhanceExplorerFolder').fg)
  end)

  it('never italicises UI chrome; only NULL and JSON cells are italic', function()
    highlights.setup()
    local italic = {}
    for name, spec in pairs(highlights.defaults()) do
      if spec.italic then italic[#italic + 1] = name end
    end
    table.sort(italic)
    assert.same({ 'EnhanceJsonCell', 'EnhanceNull' }, italic)
  end)

  it('lets the highlights option replace any group, also after a colour scheme change', function()
    enhance.config.highlights = { EnhanceNull = { fg = 0x00ff00 } }
    enhance.setup_highlights()
    assert.equals(0x00ff00, get('EnhanceNull').fg)
    vim.api.nvim_exec_autocmds('ColorScheme', {})
    assert.equals(0x00ff00, get('EnhanceNull').fg)
  end)

  it('starting the explorer keeps user overrides', function()
    vim.api.nvim_set_hl(0, 'EnhanceExplorerFolder', { fg = 0xabcdef })
    vim.api.nvim_set_hl(0, 'EnhanceConnected', { fg = 0xabcdef })
    local old_notify = vim.notify
    vim.notify = function() end
    local explorer = require('enhance.explorer')
    pcall(explorer.start)
    vim.notify = old_notify
    assert.equals(0xabcdef, get('EnhanceExplorerFolder').fg)
    assert.equals(0xabcdef, get('EnhanceConnected').fg)
    pcall(explorer.stop)
  end)

  it('rejects a malformed highlights option', function()
    local config = require('enhance.config')
    assert.is_false((config.validate_config({ highlights = { EnhanceNull = '#fff' } })))
    assert.is_true((config.validate_config({ highlights = { EnhanceNull = { fg = '#ffffff' } } })))
  end)
end)
