-- Resize the explorer by dragging its drawn right border (the frame's │) with the mouse. The real window
-- divider is hidden for the drawer look, so without this the visible edge is just text and dragging it
-- scrolls the frame sideways. Mouse mappings follow the current window, not the one under the mouse, so these
-- are global: anywhere else the click passes through untouched (to a mapping another plugin had, else Vim's own).

local M = {}

local getters = {} -- functions returning a panel window to watch
local dragging -- the window being resized

---The watched panel whose right border the mouse is on
---@return integer? win
local function border_under_mouse()
  local pos = vim.fn.getmousepos()
  for _, get in ipairs(getters) do
    local win = get()
    if win and win == pos.winid and vim.api.nvim_win_is_valid(win) and pos.wincol >= vim.api.nvim_win_get_width(win) then
      return win
    end
  end
end

---Hand a key to whatever was mapped before (another plugin's border drag, say), else to Vim
---@param key string
---@param previous table? maparg() of the earlier mapping
---@return string
local function pass(key, previous)
  if previous and previous.callback then
    local out = previous.callback()
    return previous.expr == 1 and (out or "") or ""
  end
  if previous and previous.rhs and previous.rhs ~= "" then
    return previous.rhs -- key notation: the expr mapping turns it into keys (replace_keycodes)
  end
  return key
end

local installed = false

---Watch a panel: dragging its right border resizes it
---@param get_win fun(): integer?
function M.watch(get_win)
  table.insert(getters, get_win)
  if installed then return end
  installed = true
  local before = {}
  for _, key in ipairs({ "<LeftMouse>", "<LeftDrag>", "<LeftRelease>" }) do
    local map = vim.fn.maparg(key, "n", false, true)
    before[key] = (map and map.lhs) and map or nil
  end
  vim.keymap.set("n", "<LeftMouse>", function()
    dragging = border_under_mouse()
    if dragging then return "" end
    return pass("<LeftMouse>", before["<LeftMouse>"])
  end, { expr = true, desc = "enhance: drag the explorer's border to resize it" })
  vim.keymap.set("n", "<LeftDrag>", function()
    if dragging and vim.api.nvim_win_is_valid(dragging) then
      local left = vim.fn.win_screenpos(dragging)[2]
      local width = vim.fn.getmousepos().screencol - left + 1
      vim.api.nvim_win_set_width(dragging, math.max(width, 15))
      return ""
    end
    return pass("<LeftDrag>", before["<LeftDrag>"])
  end, { expr = true, desc = "enhance: drag the explorer's border to resize it" })
  vim.keymap.set("n", "<LeftRelease>", function()
    if dragging then
      dragging = nil
      return ""
    end
    return pass("<LeftRelease>", before["<LeftRelease>"])
  end, { expr = true, desc = "enhance: drag the explorer's border to resize it" })
end

M._border_under_mouse = border_under_mouse
return M
