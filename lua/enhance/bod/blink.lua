-- enhance.bod as a blink.cmp source (registered by enhance.bod.register; nothing to configure)
local M = {}

function M.new()
  return setmetatable({}, { __index = M })
end

function M:enabled()
  return vim.b.enhance_bod == true -- set by enhance.completion.setup (completion = "bod")
end

function M:get_trigger_characters()
  return { '.', '[', '"', '`' }
end

function M:get_completions(ctx, callback)
  local bod = require('enhance.bod')
  local connection = bod.connection(ctx.bufnr)
  local items = connection and bod.items(connection, vim.api.nvim_buf_get_lines(ctx.bufnr, 0, -1, false),
    ctx.cursor[1], ctx.cursor[2])
  -- still loading the catalog: ask again on the next keystroke
  callback({ items = items or {}, is_incomplete_forward = items == nil, is_incomplete_backward = items == nil })
  return function() end
end

return M
