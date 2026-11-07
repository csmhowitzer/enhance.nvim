-- Dragging the explorer's border narrower must not leave the frame scrolled off its left edge.
describe('explorer resize', function()
  it('shows the redrawn frame from its left edge after the window gets narrower', function()
    local explorer = require('enhance.explorer')
    require('enhance.connections').setup({ { name = 'Lite', type = 'sqlite', path = ':memory:' } })
    explorer.start()
    local win = explorer.get_explorer_window()
    vim.api.nvim_set_current_win(win)
    vim.api.nvim_win_set_width(win, 45)
    explorer.refresh_explorer()
    vim.api.nvim_win_set_cursor(win, { 3, 40 })
    vim.api.nvim_win_set_width(win, 25)
    vim.cmd('redraw')
    explorer.refresh_explorer() -- what WinResized triggers
    vim.cmd('redraw')
    local view = vim.api.nvim_win_call(win, vim.fn.winsaveview)
    local width = vim.fn.strdisplaywidth(vim.api.nvim_buf_get_lines(vim.api.nvim_win_get_buf(win), 0, 1, false)[1])
    explorer.stop()
    assert.equals(0, view.leftcol)
    assert.equals(25, width)
  end)

  it("a press on the drawn right border starts a resize; anywhere else passes through", function()
    local drag = require('enhance.border_drag')
    local win = vim.api.nvim_get_current_win()
    drag.watch(function() return win end)
    local saved = vim.fn.getmousepos
    local width = vim.api.nvim_win_get_width(win)
    vim.fn.getmousepos = function() return { winid = win, wincol = width, screencol = width } end
    assert.equals(win, drag._border_under_mouse())
    local press = vim.fn.maparg('<LeftMouse>', 'n', false, true)
    assert.equals('', press.callback(), 'the press is taken by the resize')
    vim.fn.getmousepos = function() return { winid = win, wincol = 3, screencol = 3 } end
    assert.is_nil(drag._border_under_mouse())
    vim.fn.maparg('<LeftRelease>', 'n', false, true).callback()
    assert.equals('<LeftMouse>', press.callback(), 'an ordinary click goes on to Vim')
    vim.fn.getmousepos = saved
  end)
end)
