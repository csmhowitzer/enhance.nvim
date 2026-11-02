-- enhance.bod: suggestions that fit the cursor position, from the catalog and the script.
describe('enhance.bod', function()
  local bod = require('enhance.bod')
  local catalog = require('enhance.catalog')
  local conn = { name = 'Dev', type = 'sqlserver', server = 'h', database = 'App' }
  local saved_get

  local function set(rows) return { headers = {}, rows = rows } end
  local CAT = catalog._build({
    set({ { 'dbo', 'Customers', 'BASE TABLE' }, { 'dbo', 'Orders', 'BASE TABLE' }, { 'sales', 'Region Totals', 'VIEW' },
      { 'dbo', 'Order', 'BASE TABLE' } }),
    set({ { 'dbo', 'Customers', 'Id', 'int', vim.NIL, 'NO' }, { 'dbo', 'Customers', 'Name', 'nvarchar', '100', 'YES' },
      { 'dbo', 'Orders', 'Id', 'int', vim.NIL, 'NO' }, { 'dbo', 'Orders', 'CustomerId', 'int', vim.NIL, 'NO' },
      { 'dbo', 'Orders', 'Total', 'decimal', vim.NIL, 'YES' }, { 'sales', 'Region Totals', 'Region', 'nvarchar', '50', 'NO' } }),
    set({ { 'dbo', 'Orders', 'Id' } }),
    set({ { 'dbo', 'Orders', 'CustomerId', 'dbo', 'Customers', 'Id' } }),
    set({ { 'dbo', 'GetOrders', 'PROCEDURE' }, { 'dbo', 'OrderCount', 'FUNCTION' } }),
  }, 'sqlserver', conn)

  before_each(function()
    saved_get = catalog.get
    catalog.get = function() return CAT end
  end)
  after_each(function() catalog.get = saved_get end)

  ---Items at the "|" in text
  local function at(text)
    local lines = vim.split(text, '\n', { plain = true })
    for row, line in ipairs(lines) do
      local col = line:find('|', 1, true)
      if col then
        lines[row] = line:sub(1, col - 1) .. line:sub(col + 1)
        return bod.items(conn, lines, row, col - 1)
      end
    end
  end
  local function labels(items, kind)
    local out = {}
    for _, item in ipairs(items) do
      if not kind or item.kind == kind then out[#out + 1] = item.label end
    end
    table.sort(out)
    return out
  end
  local function best(items)
    local top = -math.huge
    for _, item in ipairs(items) do top = math.max(top, item.score_offset) end
    local out = {}
    for _, item in ipairs(items) do if item.score_offset == top then out[#out + 1] = item.label end end
    table.sort(out)
    return out
  end
  local K = vim.lsp.protocol.CompletionItemKind

  it('after FROM / JOIN: tables first, keywords last', function()
    local items = at('SELECT * FROM |')
    assert.same({ 'Customers', 'Order', 'Orders', 'Region Totals' }, best(items))
    local keyword
    for _, item in ipairs(items) do if item.label == 'WHERE' then keyword = item end end
    assert.is_true(keyword.score_offset < 0)
    assert.same({ 'Customers', 'Order', 'Orders', 'Region Totals' }, best(at('SELECT * FROM Orders o JOIN |')))
  end)

  it("in SELECT / WHERE / ON: this statement's columns first, with types and keys", function()
    local items = at('SELECT | FROM Orders o')
    assert.same({ 'CustomerId', 'Id', 'Total' }, best(items))
    for _, item in ipairs(items) do
      if item.label == 'CustomerId' then assert.equals('int · not null · FK → dbo.Customers.Id', item.detail) end
      if item.label == 'Id' then assert.matches('PK', item.detail) end
    end
    assert.same({ 'CustomerId', 'Id', 'Id', 'Name', 'Total' },
      best(at('SELECT * FROM Orders o JOIN Customers c ON c.Id = o.CustomerId WHERE |')))
    assert.is_true(vim.tbl_contains(labels(at('SELECT * FROM Orders o WHERE |'), K.Variable), 'o'), 'aliases offered')
  end)

  it('after "alias." / "table." / "schema.": only that table\'s columns or schema\'s tables', function()
    assert.same({ 'CustomerId', 'Id', 'Total' }, labels(at('SELECT o.| FROM Orders AS o')))
    assert.same({ 'Id', 'Name' }, labels(at('SELECT * FROM Orders o JOIN Customers c ON c.|')))
    assert.same({ 'CustomerId', 'Id', 'Total' }, labels(at('SELECT Orders.| FROM Orders')))
    assert.same({ 'Region Totals' }, labels(at('SELECT * FROM sales.|')))
    assert.same({ 'Region' }, labels(at('SELECT * FROM [sales].[Region Totals] r WHERE r.|')))
    assert.same({}, labels(at('SELECT 1.|')))
  end)

  it('after EXEC: procedures first', function()
    assert.same({ 'GetOrders' }, best(at('EXEC |')))
  end)

  it('quotes names that need it, and qualifies tables outside the default schema', function()
    local items = at('SELECT * FROM |')
    for _, item in ipairs(items) do
      if item.label == 'Region Totals' then assert.equals('sales.[Region Totals]', item.insertText) end
      if item.label == 'Order' then assert.equals('[Order]', item.insertText) end
      if item.label == 'Orders' then assert.equals('Orders', item.insertText) end
    end
    assert.equals('"user"', bod._quote('user', 'postgresql'))
    assert.equals('`Order`', bod._quote('Order', 'mysql'))
  end)

  it('only looks at the statement around the cursor (; and GO separate them)', function()
    assert.same({ 'Id', 'Name' }, best(at('SELECT * FROM Orders;\nSELECT | FROM Customers')))
    assert.same({ 'Id', 'Name' }, best(at('SELECT * FROM Orders\nGO\nSELECT | FROM Customers')))
  end)

  it('ignores comments and strings when reading the statement', function()
    assert.same({ 'Id', 'Name' }, best(at("SELECT | -- FROM Orders\nFROM Customers WHERE Name = 'FROM Orders'")))
  end)

  it('labels every item [EB] and returns nil while the catalog loads', function()
    for _, item in ipairs(at('SELECT * FROM |')) do assert.equals('[EB]', item.labelDetails.description) end
    catalog.get = function() return nil end
    assert.is_nil(at('SELECT * FROM |'))
  end)

  it('omnifunc: <C-x><C-o> without blink', function()
    local buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_set_current_buf(buf)
    vim.b[buf].enhance_connection = { name = 'Not Configured', type = 'sqlserver' }
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'SELECT o.Cu FROM Orders o' })
    vim.api.nvim_win_set_cursor(0, { 1, 11 })
    assert.equals(9, bod.omnifunc(1, ''))
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'SELECT o. FROM Orders o' })
    vim.api.nvim_win_set_cursor(0, { 1, 9 })
    local words = vim.tbl_map(function(i) return i.word end, bod.omnifunc(0, 'Cu'))
    assert.same({ 'CustomerId' }, words)
    vim.api.nvim_buf_delete(buf, { force = true })
  end)

  it('registers itself with blink.cmp once, and copes without blink', function()
    local saved, added, filetypes = package.loaded['blink.cmp'], {}, {}
    package.loaded['blink.cmp'] = {
      add_source_provider = function(id, cfg) added[#added + 1] = { id, cfg } end,
      add_filetype_source = function(ft, id) filetypes[#filetypes + 1] = ft .. ':' .. id end,
    }
    assert.is_true(bod.register())
    assert.is_true(bod.register())
    package.loaded['blink.cmp'] = saved
    assert.equals(1, #added)
    assert.same({ 'enhance.bod', { name = 'EB', module = 'enhance.bod.blink' } }, added[1])
    assert.same({ 'sql:enhance.bod', 'mysql:enhance.bod', 'plsql:enhance.bod' }, filetypes)
  end)
end)
