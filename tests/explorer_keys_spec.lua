-- Explorer keys: Enter opens or toggles, n/p siblings, b parent, x disconnect, cursor follows its node
describe('explorer keys', function()
  local explorer = require('enhance.explorer')
  local connections = require('enhance.connections')
  local executor = require('enhance.executor')
  local conn = { name = 'Keys DB', type = 'sqlite', path = '/tmp/keys.db' }
  local saved = {}

  before_each(function()
    saved = {
      system = vim.fn.system, cli = require('enhance.db.cli_credentials').system, notify = vim.notify,
      probe = executor.test_connection, probe_async = executor.test_connection_async,
    }
    local catalog = 'Albums\nArtists\nTracks\n'
    vim.fn.system = function() return catalog end
    require('enhance.db.cli_credentials').system = function() return catalog, 0 end
    vim.notify = function() end
    executor.test_connection = function() return true end
    executor.test_connection_async = function(_, cb) cb(true) end
    connections.setup({ conn })
    explorer.start()
    explorer._fetch_tables(conn, true)
    explorer._handle_enter(explorer._line_of_type('connection'))
    explorer._handle_enter(explorer._line_of_type('tables'))
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.bo[vim.api.nvim_win_get_buf(w)].filetype == 'enhance-explorer' then vim.api.nvim_set_current_win(w) end
    end
  end)

  after_each(function()
    pcall(explorer.stop)
    vim.fn.system, require('enhance.db.cli_credentials').system, vim.notify = saved.system, saved.cli, saved.notify
    executor.test_connection, executor.test_connection_async = saved.probe, saved.probe_async
    pcall(connections.disconnect)
  end)

  local function node() return explorer._node_at(vim.fn.line('.')) end
  local function press(keys) vim.api.nvim_feedkeys(vim.keycode(keys), 'x', false) end
  local function go(kind, name)
    local _, rows = explorer._build_explorer_content()
    for line, n in pairs(rows) do
      if n.type == kind and (not name or n.table_name == name) then
        vim.api.nvim_win_set_cursor(0, { line, 0 })
        return line
      end
    end
  end

  it('n / p move between items at the same level and stay inside the parent', function()
    go('table', 'Albums')
    press('n')
    assert.equals('Artists', node().table_name)
    press('n')
    assert.equals('Tracks', node().table_name)
    press('n') -- no next table: stays
    assert.equals('Tracks', node().table_name)
    press('p')
    assert.equals('Artists', node().table_name)
  end)

  it('b goes back to the parent folder and collapses it', function()
    go('table', 'Artists')
    press('b')
    assert.equals('tables', node().type)
    local _, rows = explorer._build_explorer_content()
    for _, n in pairs(rows) do assert.are_not.equals('table', n.type) end
  end)

  it('Enter opens leaves and toggles folders; on the connected connection it collapses, not disconnects', function()
    go('table', 'Artists')
    press('<CR>') -- expand the table
    assert.is_not_nil(explorer._line_of_type('table_columns'))
    go('connection')
    press('<CR>')
    assert.equals('Keys DB', connections.get_current().name, 'still connected')
    assert.is_nil(explorer._line_of_type('tables'), 'collapsed')
  end)

  it('o is the same key as Enter: it expands folders too, not only opens items', function()
    go('table', 'Artists')
    press('o')
    assert.is_not_nil(explorer._line_of_type('table_columns'), 'the table expanded')
    go('connection')
    press('o')
    assert.equals('Keys DB', connections.get_current().name, 'still connected')
    assert.is_nil(explorer._line_of_type('tables'), 'collapsed')
  end)

  it('x disconnects the connection under the cursor', function()
    go('connection')
    press('x')
    assert.is_nil(connections.get_current())
  end)

  it('keeps the cursor on its node when lines are added above it', function()
    go('table', 'Tracks')
    explorer._handle_enter(go('table', 'Albums')) -- expanding Albums adds its actions above Tracks
    go('table', 'Tracks')
    local before = vim.fn.line('.')
    explorer.refresh_explorer()
    assert.equals('Tracks', node().table_name)
    assert.equals(before, vim.fn.line('.'))
    -- now add lines above while the cursor is on Tracks
    explorer._handle_enter(explorer._line_of_type('saved'))
    explorer.refresh_explorer()
    assert.equals('Tracks', node().table_name)
  end)
end)
