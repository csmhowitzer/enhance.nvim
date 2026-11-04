-- max_rows: big results keep their first rows, the status line says how many there were, R shows them all.
describe('max_rows', function()
  local adapter = require('enhance.db.sqlserver_helper')
  local conn = { name = 'Dev', type = 'sqlserver', server = 'h', database = 'd' }

  it('is sent as maxRows only when asked, and validated', function()
    assert.equals(500, vim.json.decode(adapter.encode_request(conn, 'SELECT 1', { max_rows = 500 })).maxRows)
    assert.is_nil(vim.json.decode(adapter.encode_request(conn, 'SELECT 1')).maxRows)
    assert.is_nil((adapter.encode_request(conn, 'SELECT 1', { max_rows = 0 })))
  end)

  it('reads truncation and the real row count from the helper', function()
    local stdout = vim.json.encode({ protocol = 1, ok = true, messages = {}, errors = {}, affectedRows = vim.NIL,
      durationMs = 1, resultSets = { { columns = { { name = 'n', type = 'int' } }, rows = { { '1' }, { '2' } },
        truncated = true, rowCount = 1234567 } } })
    local response = adapter.decode_response(stdout, 0, 'sqlserver')
    assert.is_true(response.parsed_result.truncated)
    assert.equals(1234567, response.parsed_result.total_rows)
  end)

  describe('the runner', function()
    local spawned, completion
    local function runner(features)
      return require('enhance.helper_runner')._new({
        resolve = function() return '/helper' end,
        spawn = function(_, opts, cb) spawned, completion = opts, cb; return { kill = function() end } end,
        schedule = function(fn) fn() end,
        after = function() return function() end end,
        grace_ms = function() return 5000 end,
        features = function() return features end,
      })
    end
    local function reply(n)
      local rows = {}
      for i = 1, n do rows[i] = { tostring(i) } end
      completion({ code = 0, signal = 0, stdout = vim.json.encode({ protocol = 1, ok = true, messages = {}, errors = {},
        affectedRows = vim.NIL, durationMs = 1, resultSets = { { columns = { { name = 'n', type = 'int' } }, rows = rows } } }) })
    end

    it('sends maxRows to a helper that lists it', function()
      runner({ maxRows = true }):run(conn, 'SELECT 1', function() end, { max_rows = 3 })
      assert.equals(3, vim.json.decode(spawned.stdin).maxRows)
    end)

    it("keeps an older helper's request unchanged and cuts the rows after decoding", function()
      local got
      runner({}):run(conn, 'SELECT 1', function(response) got = response end, { max_rows = 3 })
      assert.is_nil(vim.json.decode(spawned.stdin).maxRows, 'an older helper rejects unknown fields')
      reply(5)
      assert.equals(3, #got.parsed_result.rows)
      assert.is_true(got.parsed_result.truncated)
      assert.equals(5, got.parsed_result.total_rows)
    end)
  end)

  it('the status line says how many rows there were and how to see them', function()
    local results = require('enhance.results')
    local saved = { package.loaded['enhance.explorer'], vim.schedule, vim.notify }
    package.loaded['enhance.explorer'] = {
      get_result_buffer_info = function() return nil end, associate_result_buffer = function() end,
      get_results_window = function() return vim.api.nvim_get_current_win() end,
      set_results_window = function() end, refresh_explorer = function() end,
    }
    vim.schedule, vim.notify = function() end, function() end
    local query = vim.api.nvim_create_buf(false, true)
    local ok, err = pcall(results.display, { '| n |', '| - |', '| 1 |' }, conn, query, {
      execution_time = 1, row_count = 10000, total_rows = 1234567, truncated = true, max_rows = 10000,
      connection_name = 'Dev', db_type = 'sqlserver', timestamp = '10:42:00' })
    package.loaded['enhance.explorer'], vim.schedule, vim.notify = saved[1], saved[2], saved[3]
    assert(ok, err)
    local first = vim.api.nvim_buf_get_lines(require('enhance.pairing').results_for(query), 0, 1, false)[1]
    assert.matches('Rows: 10,000 of 1,234,567 | capped at 10,000 · R: all rows |', first, 1, true)
  end)

  it('R in results re-runs the query with every row', function()
    local executor = require('enhance.executor')
    local saved_execute, call = executor.execute, nil
    executor.execute = function(c, q, b, opts) call = { c, q, b, opts } end
    local query = vim.api.nvim_create_buf(false, true)
    executor.last_run[query] = { connection = conn, query = 'SELECT * FROM big' }
    local res = vim.api.nvim_create_buf(false, true)
    require('enhance.result_state').set(res, 'enhance_query_bufnr', query)
    require('enhance.results').setup_keymaps(res)
    vim.api.nvim_buf_call(res, function() vim.fn.maparg('R', 'n', false, true).callback() end)
    executor.execute = saved_execute
    assert.same({ conn, 'SELECT * FROM big', query, { max_rows = false } }, call)
  end)

  it('max_rows option: a whole number or false', function()
    local config = require('enhance.config')
    assert.is_true((config.validate_config({ max_rows = 500 })))
    assert.is_true((config.validate_config({ max_rows = false })))
    assert.is_false((config.validate_config({ max_rows = 0 })))
    assert.is_false((config.validate_config({ max_rows = 1.5 })))
  end)
end)

describe('ui.show_query_time', function()
  it('false leaves the execution time out of the status line', function()
    local enhance = require('enhance')
    local saved = enhance.get_config
    local function line(show)
      enhance.get_config = function() return vim.tbl_deep_extend('force', saved() or {}, { ui = { show_query_time = show } }) end
      local text = require('enhance.results')._status_line({ execution_time = 12.5, row_count = 1,
        connection_name = 'Dev', db_type = 'sqlite', timestamp = '10:42:00' })[1]
      enhance.get_config = saved
      return text
    end
    assert.matches('12.50ms', line(true), 1, true)
    assert.is_nil(line(false):find('ms', 1, true))
  end)
end)

describe('result row numbers', function()
  it("don't restart on rows whose cells are all blank or dashes", function()
    local lines = require('enhance.formatter').format({
      headers = { 'a', 'b' },
      rows = { { 'x', 'y' }, { '', '' }, { '-', '-' }, { 'z', 'w' } },
    })
    local mapping = require('enhance.results')._line_numbers(lines, { status_line = { enabled = false } })
    local numbers = {}
    for line = 1, #lines do if mapping[line] then numbers[#numbers + 1] = mapping[line] end end
    assert.same({ 1, 2, 3, 4 }, numbers)
  end)
end)
