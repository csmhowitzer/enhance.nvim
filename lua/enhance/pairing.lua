-- Which results buffer holds which query buffer's last run: one entry per query buffer, for every query
-- that runs (explorer buffers, attached buffers, scratch pads). Re-running a query reuses its results buffer.
-- A scratch pad's run is also copied into a temp query buffer, which shares the pad's results.

local M = {}

---@type table<integer, integer> query bufnr -> results bufnr
local results_of = {}

---@type table<integer, integer> source bufnr (a scratch pad) -> its run's temp query buffer
local copies = {}

---The results buffer of a query buffer's last run
---@param query_bufnr integer?
---@return integer?
function M.results_for(query_bufnr)
  local results = query_bufnr and results_of[query_bufnr]
  if results and vim.api.nvim_buf_is_valid(results) then return results end
  if query_bufnr then results_of[query_bufnr] = nil end
  return nil
end

---The query buffer a results buffer belongs to
---@param results_bufnr integer
---@return integer?
function M.query_for(results_bufnr)
  for _, copy in pairs(copies) do -- a pad's run: its temp buffer is the query Enhance shows
    if results_of[copy] == results_bufnr and vim.api.nvim_buf_is_valid(copy) then return copy end
  end
  for query, results in pairs(results_of) do
    if results == results_bufnr and vim.api.nvim_buf_is_valid(query) then return query end
  end
  return nil
end

---@param query_bufnr integer
---@param results_bufnr integer
function M.set(query_bufnr, results_bufnr)
  results_of[query_bufnr] = results_bufnr
  local copy = M.copy_of(query_bufnr)
  if copy then results_of[copy] = results_bufnr end
end

---Record the temp query buffer a source's run was copied into (it shares the source's results)
---@param source_bufnr integer
---@param copy_bufnr integer
function M.set_copy(source_bufnr, copy_bufnr)
  copies[source_bufnr] = copy_bufnr
end

---@param source_bufnr integer?
---@return integer?
function M.copy_of(source_bufnr)
  local copy = source_bufnr and copies[source_bufnr]
  if copy and vim.api.nvim_buf_is_valid(copy) then return copy end
  return nil
end

---Forget a query buffer (it was deleted); its results buffer is left to the caller
---@param query_bufnr integer
---@return integer? results_bufnr
function M.forget(query_bufnr)
  local results = M.results_for(query_bufnr)
  results_of[query_bufnr] = nil
  return results
end

---Rename a buffer, wiping the unlisted buffer Neovim keeps under the old name
---@param buf integer
---@param name string
function M.rename(buf, name)
  local old = vim.api.nvim_buf_get_name(buf)
  if not pcall(vim.api.nvim_buf_set_name, buf, name) then
    pcall(vim.api.nvim_buf_set_name, buf, name .. ' #' .. buf) -- another buffer has the name
  end
  if old == '' or old == vim.api.nvim_buf_get_name(buf) then return end
  for _, other in ipairs(vim.api.nvim_list_bufs()) do
    if other ~= buf and vim.api.nvim_buf_get_name(other) == old and not vim.api.nvim_buf_is_loaded(other)
      and not vim.bo[other].buflisted then
      pcall(vim.api.nvim_buf_delete, other, { force = true })
    end
  end
end

vim.api.nvim_create_autocmd('BufWipeout', {
  group = vim.api.nvim_create_augroup('EnhancePairing', { clear = true }),
  callback = function(args)
    results_of[args.buf] = nil
    copies[args.buf] = nil
    for query, results in pairs(results_of) do
      if results == args.buf then results_of[query] = nil end
    end
  end,
})

return M
