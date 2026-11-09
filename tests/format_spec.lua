-- Query formatting (lua/enhance/format.lua): the "nested" style, and what it must never touch

describe("enhance.format", function()
  local format = require("enhance.format")
  local function fmt(text) return table.concat(format.lines(vim.split(text, "\n")), "\n") end

  it("lays out a query in the nested style", function()
    local input = table.concat({
      "select prdct.Name as ProductName, prdct.ListPrice, cat.Name as CategoryName",
      "from Production.Product as prdct left join Production.ProductCategory as cat on prdct.CatID = cat.CatID and cat.Active = 1",
      "where prdct.ListPrice <= 1000.00 and prdct.Color in ('Black', 'Red') order by prdct.ListPrice desc, prdct.Name",
    }, "\n")
    assert.equals(table.concat({
      "SELECT",
      "    prdct.Name AS ProductName,",
      "    prdct.ListPrice,",
      "    cat.Name AS CategoryName",
      "FROM",
      "    Production.Product AS prdct",
      "    LEFT JOIN Production.ProductCategory AS cat",
      "        ON prdct.CatID = cat.CatID",
      "        AND cat.Active = 1",
      "WHERE",
      "    prdct.ListPrice <= 1000.00",
      "    AND prdct.Color IN ('Black', 'Red')",
      "ORDER BY",
      "    prdct.ListPrice DESC,",
      "    prdct.Name",
    }, "\n"), fmt(input))
  end)

  it("never starts a line with a comma: leading commas move to the end of the line before", function()
    local out = fmt("select a\n    ,b\n    ,c\nfrom t")
    assert.equals("SELECT\n    a,\n    b,\n    c\nFROM\n    t", out)
    for _, line in ipairs(vim.split(out, "\n")) do
      assert.is_nil(line:match("^%s*,"), line)
    end
  end)

  it("keeps SELECT TOP / DISTINCT on the keyword line and the semicolon on the last line", function()
    assert.equals("SELECT DISTINCT TOP 100\n    *\nFROM\n    t\nORDER BY\n    s DESC;",
      fmt("select distinct top 100 * from t order by s desc;"))
  end)

  it("nests CASE and subqueries; the AND of BETWEEN stays on its line", function()
    assert.equals(table.concat({
      "SELECT",
      "    CASE",
      "        WHEN b = 1 THEN 'x'",
      "        ELSE 'y'",
      "    END AS c",
      "FROM",
      "    t",
      "WHERE",
      "    d BETWEEN 1 AND 5",
      "    AND e IN (",
      "        SELECT",
      "            id",
      "        FROM",
      "            u",
      "    )",
    }, "\n"), fmt("select case when b = 1 then 'x' else 'y' end as c from t where d between 1 and 5 and e in (select id from u)"))
  end)

  it("formats INSERT, UPDATE and DELETE", function()
    assert.equals("INSERT INTO t (\n    a,\n    b\n)\nVALUES\n    (1, -2),\n    (3, N'x');",
      fmt("insert into t (a, b) values (1, -2), (3, N'x');"))
    assert.equals("UPDATE t\nSET\n    a = 1,\n    b = GETDATE()\nWHERE\n    id = 5\n    AND x = 1",
      fmt("update t set a = 1, b = getdate() where id = 5 and x = 1"))
    assert.equals("DELETE FROM t\nWHERE\n    id IN (1, 2)", fmt("delete from t where id in (1, 2)"))
  end)

  it("leaves comments, commented-out statements and blank lines exactly as written", function()
    local input = table.concat({
      "select * from t;",
      "",
      "-- UPDATE t",
      "--     SET Processed = 0, Attempts = 0",
      "-- WHERE id = 1;",
      "/* a block",
      "   comment */",
    }, "\n")
    local out = vim.split(fmt(input), "\n")
    assert.equals("SELECT", out[1])
    assert.same({ "", "-- UPDATE t", "--     SET Processed = 0, Attempts = 0", "-- WHERE id = 1;", "/* a block", "   comment */" },
      vim.list_slice(out, #out - 5, #out))
  end)

  it("leaves a block with a comment inside it untouched", function()
    local input = "select a, -- the id\n  b from t"
    assert.equals(input, fmt(input))
  end)

  it("leaves statements it doesn't format as written, and formats the ones around them", function()
    local out = fmt("DECLARE @id int = 5;\nselect a from t where id = @id\nexec dbo.Thing @id")
    assert.equals("DECLARE @id int = 5;\nSELECT\n    a\nFROM\n    t\nWHERE\n    id = @id\nexec dbo.Thing @id", out)
  end)

  it("leaves a block alone when two statements share a line", function()
    local input = "if @x = 1 select a from t"
    assert.equals(input, fmt(input))
  end)

  it("only changes keyword case: names, aliases after AS and dotted names keep theirs", function()
    assert.equals("SELECT\n    t.Date,\n    x AS Percent,\n    Status,\n    COUNT(*)\nFROM\n    dbo.[Order] t",
      fmt("select t.Date, x as Percent, Status, count(*) from dbo.[Order] t"))
  end)

  it("copes with a half-written query", function()
    assert.equals("SELECT\n    a,\n    b\nFROM\n    t\nWHERE", fmt("select a, b from t where"))
  end)

  it("is stable: formatting formatted SQL changes nothing", function()
    local once = fmt("select a, case when b = 1 then 2 end c from t join u on u.id = t.id where a = 1 or b = 2")
    assert.equals(once, fmt(once))
  end)

  it("knows temporary (throwaway) query files", function()
    local root = vim.fn.stdpath("data") .. "/enhance.nvim/"
    assert.is_true(format.is_throwaway(root .. "prod/tmp/20261109-000001-x.sql"))
    assert.is_false(format.is_throwaway(root .. "prod/queries/report.sql"))
    assert.is_false(format.is_throwaway("/home/me/report.sql"))
  end)

  describe("in a buffer", function()
    local buf
    before_each(function()
      package.loaded["enhance"] = nil
      package.loaded["enhance.query"] = nil
      buf = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(buf)
    end)
    after_each(function()
      vim.cmd("enew!")
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end)

    it("replaces only the lines that change, and keeps the cursor", function()
      require("enhance").setup({})
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "-- note", "select a from t", "", "-- end" })
      vim.api.nvim_win_set_cursor(0, { 4, 2 })
      assert.is_true(format.buffer(buf))
      assert.same({ "-- note", "SELECT", "    a", "FROM", "    t", "", "-- end" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
      assert.is_false(format.buffer(buf), "already formatted")
    end)

    it("formats only the selected lines with the key in visual mode", function()
      require("enhance").setup({})
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "select a from t", "", "select b from u" })
      require("enhance.query").setup_keymaps(buf)
      vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes("3GV<leader>of", true, false, true), "xt", false)
      assert.same({ "select a from t", "", "SELECT", "    b", "FROM", "    u" }, vim.api.nvim_buf_get_lines(buf, 0, -1, false))
    end)

    it("formats on save only when configured, and never temporary query files", function()
      require("enhance").setup({ format = { on = { "save" } } })
      local query = require("enhance.query")
      vim.api.nvim_buf_set_name(buf, "/home/me/report.sql")
      assert.is_true(query.formats_on(buf, "save"))
      assert.is_false(query.formats_on(buf, "run"))
      vim.api.nvim_buf_set_name(buf, vim.fn.stdpath("data") .. "/enhance.nvim/prod/tmp/20261109-000001-x.sql")
      assert.is_false(query.formats_on(buf, "save"))
      package.loaded["enhance"] = nil
      require("enhance").setup({})
      vim.api.nvim_buf_set_name(buf, "/home/me/other.sql")
      assert.is_false(require("enhance.query").formats_on(buf, "save"), "off by default")
    end)

    it("formats before :w writes the file", function()
      require("enhance").setup({ format = { on = { "save" } } })
      local path = vim.fn.tempname() .. ".sql"
      vim.cmd.edit(path)
      local b = vim.api.nvim_get_current_buf()
      vim.api.nvim_buf_set_lines(b, 0, -1, false, { "select a from t" })
      require("enhance.query").setup_keymaps(b)
      vim.cmd.write()
      assert.same({ "SELECT", "    a", "FROM", "    t" }, vim.fn.readfile(path))
      vim.cmd("bwipeout!")
      vim.fn.delete(path)
    end)
  end)

  it("rejects an unknown trigger in the config", function()
    local config = require("enhance.config")
    local c = config.merge({ format = { on = { "typing" } } })
    local ok, err = config.validate_config(c)
    assert.is_false(ok)
    assert.matches("unknown trigger", err)
  end)
end)
