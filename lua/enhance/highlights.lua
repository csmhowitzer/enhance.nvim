-- Every highlight group enhance.nvim uses, defined in one place.
-- Defaults borrow the colour scheme's colours (the hex values are only fallbacks for themes without
-- them), are set with `default = true` so a `:highlight` in the user's config wins, and are re-applied
-- on ColorScheme. `highlights = { Group = { ... } }` in setup() replaces any group outright.
-- Chrome follows scratch-manager's palette (DB green borders and headers, sky titles, blue separators),
-- so database UI looks the same in both plugins; data colours (cell types, NULL, line numbers,
-- diagnostics, muted text) follow the theme. Panel rows are never italic; italic marks NULL/JSON cells,
-- counts and footer-style hints, as in scratch-manager.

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
  local yellow = fg('Type') or 0xf9e2af
  local peach = fg('Number') or 0xfab387
  local muted = fg('Comment') or 0x6c7086
  local ok = fg('DiagnosticOk') or green
  local warn = fg('DiagnosticWarn') or yellow
  local err = fg('DiagnosticError') or 0xf38ba8
  local special = fg('Special') or 0xf5c2e7
  local cursor = bg('CursorLine') or 0x313244

  local text = fg('Normal')
  -- scratch-manager's palette (its default highlights), so database UI looks the same in both plugins:
  -- DB green borders and headers, sky titles and footers, blue separators and folders
  local scratch = {
    db = 0xa6d189, sky = 0x74c7ec, blue = 0x89b4fa, gold = 0xF7DC6F, yellow = 0xf9e2af, peach = 0xfab387,
    selected = 0x45475a,
  }
  -- object-type colours, after the code-syntax tiers (table ~ class yellow, view ~ interface flamingo,
  -- procedure ~ method peach, function ~ extension method sapphire); never the reserved kind colours
  -- (purple = code, green = database identity, red = review)
  local types = {
    table = 0xf9e2af, temp_table = 0xf5e0dc, view = 0xf2cdcd, procedure = 0xfab387, func = 0x74c7ec,
    query = 0x89dceb, saved_query = 0x94e2d5, result = 0xF7DC6F,
  }
  local counter = fg('Comment') or 0x6c7086

  return {
    -- results status bar (window bar) and the Running… bar
    EnhanceStatusLabel = { fg = muted, italic = false },
    EnhanceStatusValue = { fg = text, bold = true },
    EnhanceStatusConnection = { fg = scratch.sky, bold = true },
    EnhanceStatusDBType = { fg = muted, italic = false },
    EnhanceStatusTimestamp = { fg = muted, italic = false },
    EnhanceStatusSeparator = { fg = scratch.blue, bold = true },
    -- results rows
    EnhanceLineNumber = { fg = fg('LineNr') or muted },
    EnhanceLineNumberAccent = { fg = scratch.sky },
    EnhanceCursorLine = { bg = scratch.selected },
    EnhanceCursorLineAccent = { bg = mix(scratch.db, scratch.selected, 0.15) },
    EnhanceNull = { fg = muted, italic = true }, -- italic marks a real NULL, not the text 'NULL'
    EnhanceJsonCell = { fg = sky, italic = true },
    EnhanceNumberCell = { fg = peach },
    EnhanceDateCell = { fg = yellow }, -- purple is reserved for code, not databases
    EnhanceError = { fg = err, bold = true, italic = false },
    -- JSON viewer (a float, like scratch-manager's DB pads)
    EnhanceJsonBorder = { fg = scratch.db, bold = true },
    EnhanceJsonTitle = { fg = scratch.sky, bold = true },
    EnhanceJsonFooter = { fg = scratch.sky, bold = true, italic = true },
    -- explorer (a list panel, like scratch-manager's picker)
    EnhanceExplorerBorder = { fg = scratch.db, bold = true },
    EnhanceExplorerTitle = { fg = scratch.db, bold = true },
    EnhanceExplorerHint = { fg = scratch.sky, bold = true, italic = true },
    EnhanceExplorerFolder = { fg = scratch.blue }, -- top-level folders (Tables, Views, Saved Queries…)
    EnhanceExplorerPin = { fg = scratch.gold },
    -- database icons per engine, like brand colours
    EnhanceEngineSqlServer = { fg = scratch.peach },
    EnhanceEnginePostgres = { fg = scratch.sky },
    EnhanceEngineMySQL = { fg = scratch.yellow },
    EnhanceEngineSQLite = { fg = 0x89dceb },
    EnhanceEngineOther = { fg = scratch.gold },
    -- object types (explorer from the second level down, table-dashboard references)
    EnhanceTypeTable = { fg = types.table },
    EnhanceTypeTempTable = { fg = types.temp_table },
    EnhanceTypeView = { fg = types.view },
    EnhanceTypeProcedure = { fg = types.procedure },
    EnhanceTypeFunction = { fg = types.func },
    EnhanceTypeQuery = { fg = types.query }, -- query buffers
    EnhanceTypeSavedQuery = { fg = types.saved_query },
    EnhanceTypeResult = { fg = types.result },
    -- actions, by what they do
    EnhanceActionInspect = { fg = 0x89dceb }, -- Columns, List, Keys, Indexes, Parameters, Dashboard
    EnhanceActionScript = { fg = scratch.peach }, -- CREATE, ALTER, UPDATE template, EXECUTE
    EnhanceActionDestructive = { fg = 0xeba0ac }, -- DROP, DELETE Records
    EnhanceConnected = { fg = ok, bold = true, italic = false },
    EnhanceDisconnected = { fg = muted, italic = false }, -- not connected isn't an error
    EnhanceCount = { fg = counter, italic = true },
    -- delete confirmation
    EnhanceDeleteBorder = { fg = warn, bold = true, italic = false },
    EnhanceDeleteTitle = { fg = err, bold = true, italic = false },
    -- landing page and dashboards
    EnhanceLandingTitle = { fg = scratch.sky, bold = true },
    EnhanceLandingSubtitle = { fg = muted, italic = false },
    EnhanceLandingBar = { fg = scratch.db },
    EnhanceLandingIcon = { fg = scratch.sky },
    EnhanceDashboardBorder = { fg = scratch.db, bold = true },
    EnhanceDashboardTableBorder = { fg = scratch.db, bold = true },
    EnhanceDashboardCategory = { fg = scratch.peach, bold = true }, -- section headers
    EnhanceDashboardLabel = { fg = scratch.gold }, -- card titles
    EnhanceDashboardHint = { fg = scratch.sky, italic = true },
    EnhanceDashboardMetaDescription = { fg = muted, italic = false },
    EnhanceDashboardReferenceSelected = { bg = scratch.selected },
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
