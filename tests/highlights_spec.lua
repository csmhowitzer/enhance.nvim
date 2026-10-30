-- Highlight groups borrow the colour scheme, never italicise UI chrome, and user overrides always win
describe('enhance.highlights', function()
  local highlights = require('enhance.highlights')
  local enhance = require('enhance')

  local function get(name) return vim.api.nvim_get_hl(0, { name = name }) end

  after_each(function()
    enhance.config.highlights = {}
    for name in pairs(highlights.defaults()) do vim.api.nvim_set_hl(0, name, {}) end
    enhance.setup_highlights()
  end)

  it('keeps trunk’s original results colours', function()
    local d = highlights.defaults()
    assert.equals(0x89b4fa, d.EnhanceStatusLabel.fg)
    assert.equals(0xa6d189, d.EnhanceStatusValue.fg)
    assert.equals(0xf9e2af, d.EnhanceNull.fg)
    assert.equals(0x313244, d.EnhanceCursorLine.bg)
    assert.equals(0xf9e2af, d.EnhanceJsonBorder.fg)
  end)

  it('borrows the colour scheme for data colours', function()
    vim.api.nvim_set_hl(0, 'Comment', { fg = 0x654321 })
    for name in pairs(highlights.defaults()) do vim.api.nvim_set_hl(0, name, {}) end
    highlights.setup()
    assert.equals(0x654321, get('EnhanceCount').fg)
    vim.api.nvim_set_hl(0, 'Comment', {})
  end)

  it('italicises only data cues and footer-style hints (as scratch-manager), never explorer rows', function()
    highlights.setup()
    local italic = {}
    for name, spec in pairs(highlights.defaults()) do
      if spec.italic then italic[#italic + 1] = name end
    end
    table.sort(italic)
    assert.same({ 'EnhanceCount', 'EnhanceDashboardHint', 'EnhanceExplorerHint', 'EnhanceJsonCell',
      'EnhanceJsonFooter', 'EnhanceNull' }, italic)
    for _, row in ipairs({ 'EnhanceTypeTable', 'EnhanceExplorerFolder', 'EnhanceExplorerTitle',
      'EnhanceDisconnected' }) do
      assert.is_falsy(highlights.defaults()[row].italic, row)
    end
  end)

  it('uses scratch-manager’s palette for the explorer and dashboards', function()
    local d = highlights.defaults()
    assert.equals(0xa6d189, d.EnhanceExplorerBorder.fg) -- DB pad border green
    assert.equals(0x74c7ec, d.EnhanceExplorerHint.fg) -- key hints sapphire
    assert.equals(0x89b4fa, d.EnhanceExplorerFolder.fg) -- folders blue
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
