-- Every highlight group enhance.nvim uses, defined in one place.
-- Defaults borrow the colour scheme's colours (the hex values are only fallbacks for themes without
-- them), are set with `default = true` so a `:highlight` in the user's config wins, and are re-applied
-- on ColorScheme. `highlights = { Group = { ... } }` in setup() replaces any group outright.
-- UI chrome is never italic (themes often italicise Comment/Diagnostic*); italic is kept only where it
-- marks data: NULL and JSON cells.

local M = {}

---@param name string
---@return integer? fg
local function fg(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false }).fg
end

---@param name string
---@return integer? bg
local function bg(name)
  return vim.api.nvim_get_hl(0, { name = name, link = false }).bg
end

---Mix two 0xRRGGBB colours: `amount` of `a` over `b`
---@param a integer
---@param b integer
---@param amount number 0..1
---@return integer
local function mix(a, b, amount)
  local out = 0
  for _, shift in ipairs({ 16, 8, 0 }) do
    local ca, cb = bit.band(bit.rshift(a, shift), 0xff), bit.band(bit.rshift(b, shift), 0xff)
    out = out + bit.lshift(math.floor(ca * amount + cb * (1 - amount) + 0.5), shift)
  end
  return out
end

---The default spec of every group, from the current colour scheme
---@return table<string, vim.api.keyset.highlight>
function M.defaults()
  -- theme colours with the old Catppuccin Mocha values as fallbacks
  local blue = fg('Function') or 0x89b4fa
  local green = fg('String') or 0xa6e3a1
  local sky = fg('Operator') or 0x74c7ec
  local mauve = fg('Statement') or 0xcba6f7
  local yellow = fg('Type') or 0xf9e2af
  local peach = fg('Number') or 0xfab387
  local muted = fg('Comment') or 0x6c7086
  local ok = fg('DiagnosticOk') or green
  local warn = fg('DiagnosticWarn') or yellow
  local err = fg('DiagnosticError') or 0xf38ba8
  local special = fg('Special') or 0xf5c2e7
  local cursor = bg('CursorLine') or 0x313244

  local text = fg('Normal')
  local border = fg('FloatBorder') or blue
  local title = fg('Title') or blue

  -- Calm by default: blue for structure, peach for things you can act on, muted grey for everything
  -- secondary. Strong colours only where they mean something (status, warnings, data types).
  return {
    -- results status bar (window bar) and the Running… bar
    EnhanceStatusLabel = { fg = muted, italic = false },
    EnhanceStatusValue = { fg = text, bold = true },
    EnhanceStatusConnection = { fg = blue, bold = true },
    EnhanceStatusDBType = { fg = muted, italic = false },
    EnhanceStatusTimestamp = { fg = muted, italic = false },
    EnhanceStatusSeparator = { fg = muted, italic = false },
    -- results rows
    EnhanceLineNumber = { fg = fg('LineNr') or muted },
    EnhanceLineNumberAccent = { fg = blue },
    EnhanceCursorLine = { bg = cursor },
    EnhanceCursorLineAccent = { bg = mix(blue, cursor, 0.10) },
    EnhanceNull = { fg = muted, italic = true }, -- italic marks a real NULL, not the text 'NULL'
    EnhanceJsonCell = { fg = sky, italic = true },
    EnhanceNumberCell = { fg = peach },
    EnhanceDateCell = { fg = mauve },
    EnhanceError = { fg = err, bold = true, italic = false },
    -- JSON viewer
    EnhanceJsonBorder = { fg = border },
    EnhanceJsonTitle = { fg = title, bold = true },
    EnhanceJsonFooter = { fg = muted, italic = false },
    -- explorer
    EnhanceExplorerBorder = { fg = border },
    EnhanceExplorerTitle = { fg = title, bold = true },
    EnhanceExplorerConnection = { fg = blue }, -- database icon
    EnhanceExplorerFolder = { fg = blue },
    EnhanceExplorerItem = { fg = muted, italic = false }, -- a table, view, saved query…
    EnhanceExplorerAction = { fg = peach }, -- Columns, CREATE, DROP…, buffers with results
    EnhanceExplorerResult = { fg = mauve },
    EnhanceExplorerPin = { fg = yellow },
    EnhanceConnected = { fg = ok, bold = true, italic = false },
    EnhanceDisconnected = { fg = muted, italic = false }, -- not connected isn't an error
    EnhanceCount = { fg = muted, italic = false },
    -- delete confirmation
    EnhanceDeleteBorder = { fg = warn, bold = true, italic = false },
    EnhanceDeleteTitle = { fg = err, bold = true, italic = false },
    -- landing page and dashboards
    EnhanceLandingTitle = { fg = title, bold = true },
    EnhanceLandingSubtitle = { fg = muted, italic = false },
    EnhanceLandingBar = { fg = green },
    EnhanceLandingIcon = { fg = blue },
    EnhanceDashboardBorder = { fg = border },
    EnhanceDashboardTableBorder = { fg = border },
    EnhanceDashboardCategory = { fg = title, bold = true },
    EnhanceDashboardLabel = { fg = blue },
    EnhanceDashboardHint = { fg = muted, italic = false },
    EnhanceDashboardMetaDescription = { fg = muted, italic = false },
    EnhanceDashboardReferenceSelected = { bg = cursor },
  }
end

---Define every group: the user's override when given, else the theme-borrowed default
---@param overrides table<string, vim.api.keyset.highlight>?
function M.setup(overrides)
  overrides = overrides or {}
  for name, spec in pairs(M.defaults()) do
    if overrides[name] then
      vim.api.nvim_set_hl(0, name, overrides[name])
    else
      spec.default = true
      vim.api.nvim_set_hl(0, name, spec)
    end
  end
  -- groups users add that enhance doesn't define by default (e.g. status_line.highlights names)
  for name, spec in pairs(overrides) do
    if not vim.tbl_isempty(spec) and vim.fn.hlexists(name) == 0 then
      vim.api.nvim_set_hl(0, name, spec)
    end
  end
end

M._mix = mix
return M
