-- Every query run ends with exactly one `User EnhanceQueryDone` event, however it ends:
--   ok / error       its results (or error) are shown
--   cancelled        <C-c> / :EnhanceCancel
--   superseded       another run from the same buffer replaced it
--   closed           its buffer was closed while it ran
-- data = { bufnr, result_bufnr, connection, row_count, execution_time, is_error, status, message }

local M = {}

local next_id = 0
---@type table<integer, table> query bufnr -> its run in flight
local current = {}

---@class EnhanceRun
---@field id integer
---@field bufnr integer?
---@field connection string?
---@field done boolean

---Start a run (a new run from the same buffer finishes the previous one as superseded)
---@param connection table
---@param bufnr integer?
---@return EnhanceRun
function M.start(connection, bufnr)
  next_id = next_id + 1
  local run = { id = next_id, bufnr = bufnr, connection = connection and connection.name, done = false }
  if bufnr then
    local previous = current[bufnr]
    if previous and not previous.done then M.finish(previous, { status = 'superseded' }) end
    current[bufnr] = run
  end
  return run
end

---The run whose results are being shown: the one in the metadata, else the buffer's run in flight
---@param bufnr integer?
---@param metadata table?
---@return EnhanceRun?
function M.for_display(bufnr, metadata)
  if metadata and metadata.run then return metadata.run end
  return bufnr and current[bufnr] or nil
end

---Fire EnhanceQueryDone for a run (once; a run already finished is ignored)
---@param run EnhanceRun?
---@param data table
function M.finish(run, data)
  if run then
    if run.done then return end
    run.done = true
    if run.bufnr and current[run.bufnr] == run then current[run.bufnr] = nil end
  end
  data.bufnr = data.bufnr or (run and run.bufnr)
  data.connection = data.connection or (run and run.connection)
  data.status = data.status or (data.is_error and 'error' or 'ok')
  data.is_error = data.status ~= 'ok'
  pcall(vim.api.nvim_exec_autocmds, 'User', { pattern = 'EnhanceQueryDone', modeline = false, data = data })
end

vim.api.nvim_create_autocmd('BufWipeout', {
  group = vim.api.nvim_create_augroup('EnhanceRuns', { clear = true }),
  callback = function(args)
    local run = current[args.buf]
    if run and not run.done then M.finish(run, { status = 'closed' }) end
  end,
})

return M
