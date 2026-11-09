
describe("running a selection", function()
  local text = {
    "SELECT TOP 100 * FROM T;",
    "",
    "-- UPDATE T",
    "--     SET Processed = 0, Attempts = 0, Schedule = GETDATE()",
    "-- WHERE Id = 1;",
  }
  local buf, ran, saved_exec, saved_conn

  before_each(function()
    package.loaded["enhance"] = nil
    package.loaded["enhance.query"] = nil
    require("enhance").setup({})
    saved_exec, saved_conn = package.loaded["enhance.executor"], package.loaded["enhance.connections"]
    package.loaded["enhance.executor"] = { execute = function(_, q) ran = q end }
    package.loaded["enhance.connections"] = { for_buffer = function() return { type = "sqlserver", name = "t" } end }
    buf = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, text)
    vim.api.nvim_set_current_buf(buf)
    require("enhance.query").setup_keymaps(buf)
    ran = nil
  end)

  after_each(function()
    package.loaded["enhance.executor"], package.loaded["enhance.connections"] = saved_exec, saved_conn
    vim.cmd("enew!")
    pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end)

  local function press(keys)
    vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys .. "<F5>", true, false, true), "xt", false)
  end

  it("a block (Ctrl-V) past the '-- ' of a commented-out statement runs it without the comment marks", function()
    press("3G4|<C-v>5G$")
    assert.equals("UPDATE T\n    SET Processed = 0, Attempts = 0, Schedule = GETDATE()\nWHERE Id = 1;", ran)
    assert.equals("n", vim.fn.mode(), "visual mode ends")
  end)

  it("a block to a column takes that column on every line", function()
    press("3G4|<C-v>5G9|")
    assert.equals("UPDATE\n    SE\nWHERE ", ran)
  end)

  it("whole lines (V) and characters (v) run as selected", function()
    vim.api.nvim_buf_set_lines(buf, 2, 5, false, { "UPDATE T", "    SET Processed = 0", "WHERE Id = 1;" })
    press("3GV5G")
    assert.equals("UPDATE T\n    SET Processed = 0\nWHERE Id = 1;", ran)
    press("1G0vw")
    assert.equals("SELECT T", ran)
  end)
end)
