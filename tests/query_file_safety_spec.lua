-- Delete and rename only ever touch Enhance's own query files (tmp or saved), never other files on disk.
describe('query file safety', function()
  local explorer = require('enhance.explorer')
  local root = vim.fn.stdpath('data') .. '/enhance.nvim'

  it('recognises only tmp and saved query files inside Enhance storage', function()
    assert.is_true(explorer._is_query_file(root .. '/Dev/tmp/1030121530-000003-new-query.sql'))
    assert.is_true(explorer._is_query_file(root .. '/Dev/queries/report.sql'))
    assert.is_false(explorer._is_query_file('/home/user/project/src/Program.cs'))
    assert.is_false(explorer._is_query_file('/home/user/project/schema.sql'))
    assert.is_false(explorer._is_query_file(root .. '/Dev/queries/../../../../etc/passwd.sql'))
    assert.is_false(explorer._is_query_file(root .. '/Dev/other/x.sql'))
    assert.is_false(explorer._is_query_file(root .. '/Dev/queries/sub/x.sql'))
    assert.is_false(explorer._is_query_file(root .. '/Dev/queries/notes.txt'))
    assert.is_false(explorer._is_query_file(''))
  end)

  it('<leader>od refuses a project file and deletes nothing', function()
    local dir = vim.fn.tempname()
    vim.fn.mkdir(dir, 'p')
    local file = dir .. '/keep.sql'
    vim.fn.writefile({ 'SELECT 1;' }, file)
    vim.cmd('edit ' .. vim.fn.fnameescape(file))
    local old_confirm, old_notify, asked = vim.fn.confirm, vim.notify, false
    vim.fn.confirm = function() asked = true; return 1 end
    vim.notify = function() end
    require('enhance').confirm_delete_file()
    vim.fn.confirm, vim.notify = old_confirm, old_notify
    assert.is_false(asked, 'no prompt for a file that will not be deleted')
    assert.equals(1, vim.fn.filereadable(file))
    vim.cmd('bwipeout!')
    vim.fn.delete(dir, 'rf')
  end)
end)

describe('delete confirmation', function()
  local explorer = require('enhance.explorer')

  local function float()
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_get_config(w).relative ~= '' then return w end
    end
  end

  it('shows the key hints in the bottom border and answers y once', function()
    local answers = {}
    explorer._confirm_delete("Delete saved query 'x'?", function(ok) answers[#answers + 1] = ok end)
    local win = float()
    assert.is_truthy(win)
    local footer = vim.api.nvim_win_get_config(win).footer
    assert.is_truthy(vim.inspect(footer):find('y yes', 1, true))
    vim.api.nvim_feedkeys('y', 'x', false)
    vim.wait(50)
    assert.same({ true }, answers)
    assert.is_nil(float())
  end)

  it('q cancels, and leaving the window cancels instead of leaving it open', function()
    local answers = {}
    explorer._confirm_delete('Delete?', function(ok) answers[#answers + 1] = ok end)
    vim.api.nvim_feedkeys('q', 'x', false)
    vim.wait(50)
    assert.same({ false }, answers)

    answers = {}
    local origin = vim.api.nvim_get_current_win()
    explorer._confirm_delete('Delete?', function(ok) answers[#answers + 1] = ok end)
    local win = float()
    vim.cmd('wincmd p') -- click away
    vim.wait(100, function() return #answers > 0 end)
    assert.same({ false }, answers)
    assert.is_false(vim.api.nvim_win_is_valid(win))
    assert.is_true(vim.api.nvim_win_is_valid(origin))
  end)
end)

describe('temporary query files', function()
  local explorer = require('enhance.explorer')
  local root = vim.fn.stdpath('data') .. '/enhance.nvim/Prune DB'

  local function file(dir, name, age_days)
    vim.fn.mkdir(root .. '/' .. dir, 'p')
    local path = root .. '/' .. dir .. '/' .. name
    vim.fn.writefile({ 'SELECT 1;' }, path)
    local t = os.time() - age_days * 86400
    vim.uv.fs_utime(path, t, t)
    return path
  end

  after_each(function() vim.fn.delete(root, 'rf') end)

  it('removes old tmp files that are not open, and never saved queries', function()
    local old = file('tmp', 'old-query.sql', 20)
    local recent = file('tmp', 'recent-query.sql', 2)
    local open = file('tmp', 'open-query.sql', 30)
    local saved = file('queries', 'report.sql', 400)
    vim.cmd('badd ' .. vim.fn.fnameescape(open))
    assert.equals(1, explorer._prune_tmp_files(14))
    assert.equals(0, vim.fn.filereadable(old))
    assert.equals(1, vim.fn.filereadable(recent))
    assert.equals(1, vim.fn.filereadable(open), 'open in a buffer')
    assert.equals(1, vim.fn.filereadable(saved), 'saved queries are never pruned')
    vim.cmd('bwipeout! ' .. vim.fn.bufnr(open))
  end)

  it('validates tmp_retention_days', function()
    local config = require('enhance.config')
    assert.is_true((config.validate_config({ tmp_retention_days = false })))
    assert.is_true((config.validate_config({ tmp_retention_days = 30 })))
    assert.is_false((config.validate_config({ tmp_retention_days = 0 })))
    assert.is_false((config.validate_config({ tmp_retention_days = '14' })))
  end)
end)

describe('explorer listings', function()
  local explorer = require('enhance.explorer')
  local connections = require('enhance.connections')
  local root = vim.fn.stdpath('data') .. '/enhance.nvim/Listing DB'
  local saved_get

  local function file(dir, name, age_days)
    vim.fn.mkdir(root .. '/' .. dir, 'p')
    local path = root .. '/' .. dir .. '/' .. name
    vim.fn.writefile({ 'SELECT 1;' }, path)
    local t = os.time() - age_days * 86400
    vim.uv.fs_utime(path, t, t)
    return path
  end

  before_each(function()
    saved_get = connections.get_connection
    connections.get_connection = function(name) return { name = name } end
  end)
  after_each(function()
    connections.get_connection = saved_get
    vim.fn.delete(root, 'rf')
  end)

  it('lists buffers newest first, reading each file time once', function()
    local paths = {}
    for i, age in ipairs({ 5, 1, 9, 3, 7, 2 }) do paths[i] = file('tmp', 'q' .. i .. '.sql', age) end
    local real, calls = vim.fn.getftime, 0
    vim.fn.getftime = function(p) calls = calls + 1; return real(p) end
    local buffers = explorer._get_buffers_for_connection('Listing DB')
    vim.fn.getftime = real
    local names = vim.tbl_map(function(b) return vim.fs.basename(b.filepath) end, buffers)
    assert.same({ 'q2.sql', 'q6.sql', 'q4.sql', 'q1.sql', 'q5.sql', 'q3.sql' }, names)
    assert.equals(6, calls)
  end)

  it('lists saved queries by name', function()
    file('queries', 'beta.sql', 1); file('queries', 'alpha.sql', 2); file('queries', 'gamma.sql', 3)
    local names = vim.tbl_map(function(q) return vim.fs.basename(q.filepath) end,
      explorer._get_saved_queries_for_connection('Listing DB'))
    assert.same({ 'alpha.sql', 'beta.sql', 'gamma.sql' }, names)
  end)
end)
