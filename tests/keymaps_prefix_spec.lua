-- Tests for the global key prefix (keymaps.prefix, default <leader>o)

describe("enhance keymaps.prefix", function()
  local enhance
  local suffixes = { "e", "q", "r", "x", "d" } -- j and h are set in results buffers only

  local function mapped(lhs)
    return vim.fn.maparg(lhs, "n") ~= ""
  end

  local function clear(prefix)
    for _, s in ipairs(suffixes) do
      pcall(vim.keymap.del, "n", prefix .. s)
    end
  end

  before_each(function()
    vim.g.mapleader = " "
    package.loaded["enhance"] = nil
    package.loaded["enhance.init"] = nil
    package.loaded["enhance.connections"] = nil
    enhance = require("enhance")
    clear("<leader>o")
    clear("<leader>d")
    clear("<leader>z")
  end)

  local function setup(keymaps)
    enhance.setup({ connections_file = {}, keymaps = keymaps })
  end

  it("maps the global keys under <leader>o by default", function()
    setup(nil)
    for _, s in ipairs(suffixes) do
      assert.is_true(mapped("<leader>o" .. s), "<leader>o" .. s)
      assert.is_false(mapped("<leader>d" .. s), "<leader>d" .. s)
    end
  end)

  it("sets <leader>oj and <leader>oh only in results buffers", function()
    setup(nil)
    assert.is_false(mapped("<leader>oj"))
    assert.is_false(mapped("<leader>oh"))
    local buf = vim.api.nvim_create_buf(false, true)
    require("enhance.results").setup_keymaps(buf)
    local local_maps = {}
    for _, map in ipairs(vim.api.nvim_buf_get_keymap(buf, "n")) do local_maps[map.lhs] = true end
    local leader = vim.g.mapleader or "\\"
    assert.is_true(local_maps[leader .. "oj"] or local_maps["<Space>oj"] or local_maps[" oj"] or false)
    assert.is_true(local_maps[leader .. "oh"] or local_maps["<Space>oh"] or local_maps[" oh"] or false)
  end)

  it("keeps the old <leader>d keys when asked", function()
    setup({ prefix = "<leader>d" })
    assert.is_true(mapped("<leader>de"))
    assert.is_true(mapped("<leader>dd"))
    assert.equals("<leader>dp", enhance.prefixed("p"))
  end)

  it("maps nothing when the prefix is false", function()
    setup({ prefix = false })
    assert.is_nil(enhance.prefixed("e"))
    for _, s in ipairs(suffixes) do
      assert.is_false(mapped("<leader>o" .. s))
    end
  end)

  it("rejects a prefix that isn't a string or false", function()
    assert.has_error(function()
      enhance.setup({ keymaps = { prefix = 1 } })
    end)
  end)
end)
