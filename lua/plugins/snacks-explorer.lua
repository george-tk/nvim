local orig_cwds = {}

local function open_explorer_search(picker)
  if not picker or picker.closed then
    return
  end
  local cur_cwd = picker:cwd()
  if not orig_cwds[picker] then
    orig_cwds[picker] = cur_cwd
  end

  local item = picker:current()
  local target_dir = cur_cwd
  if item and item.file then
    target_dir = item.dir and item.file or vim.fn.fnamemodify(item.file, ':h')
  end
  if target_dir and target_dir ~= '' and target_dir ~= cur_cwd and vim.fn.isdirectory(target_dir) == 1 then
    picker:set_cwd(target_dir)
  end

  local label = vim.fn.fnamemodify(picker:cwd(), ':t')
  if picker.input and picker.input.win and picker.input.win.win and vim.api.nvim_win_is_valid(picker.input.win.win) then
    pcall(vim.api.nvim_win_set_config, picker.input.win.win, {
      title = (' Search: %s '):format(label ~= '' and label or '/'),
      title_pos = 'left',
    })
  end

  if picker.layout and picker.layout:is_hidden('input') then
    picker:toggle('input', { enable = true, focus = true })
  else
    picker:focus('input')
  end
  vim.schedule(function()
    if picker and not picker.closed then
      if picker.input and picker.input.win and picker.input.win.win and vim.api.nvim_win_is_valid(picker.input.win.win) then
        pcall(vim.api.nvim_win_set_config, picker.input.win.win, {
          title = (' Search: %s '):format(label ~= '' and label or '/'),
          title_pos = 'left',
        })
      end
      vim.cmd 'startinsert!'
    end
  end)
end

local function close_explorer_search(picker)
  if not picker or picker.closed then
    return
  end
  pcall(vim.cmd, 'stopinsert')
  if picker.input and picker.input.set then
    pcall(function()
      picker.input:set('', '')
    end)
  end
  local orig = orig_cwds[picker]
  orig_cwds[picker] = nil
  if orig and orig ~= picker:cwd() then
    picker:set_cwd(orig)
  end
  if picker.layout and not picker.layout:is_hidden('input') then
    picker:toggle('input', { enable = false })
  end
  picker:focus('list')
end

return {
  'folke/snacks.nvim',
  opts = {
    explorer = {
      replace_netrw = false,
    },
    picker = {
      sources = {
        explorer = {
          hidden = true,
          ignored = true,
          jump = { close = false },
          auto_close = false,
          transform = function(item, ctx)
            if item.file == ctx.filter.cwd then
              return false
            end
            if item.parent and item.parent.file == ctx.filter.cwd then
              item.parent = nil
            end
          end,
          layout = {
            hidden = { 'input' },
            preview = false,
            layout = {
              backdrop = false,
              width = 35,
              min_width = 28,
              height = 0,
              position = 'right',
              border = 'none',
              box = 'vertical',
              { win = 'list', border = 'none' },
              { win = 'input', height = 1, border = 'top', title = ' Search ', title_pos = 'left' },
            },
          },
          on_close = function(picker)
            orig_cwds[picker] = nil
          end,
          actions = {
            explorer_open_search = function(picker)
              open_explorer_search(picker)
            end,
            explorer_close_search = function(picker)
              close_explorer_search(picker)
            end,
          },
          win = {
            input = {
              keys = {
                ['<Esc>'] = { 'explorer_close_search', mode = { 'i', 'n' } },
                ['<M-j>'] = { 'list_down', mode = { 'i', 'n' } },
                ['<M-k>'] = { 'list_up', mode = { 'i', 'n' } },
                ['<M-l>'] = { 'confirm', mode = { 'i', 'n' } },
                ['<M-h>'] = { 'explorer_close', mode = { 'i', 'n' } },
                ['<C-j>'] = {
                  function()
                    vim.cmd 'stopinsert'
                    if _G.BottomPanel and _G.BottomPanel.toggle_active then
                      _G.BottomPanel.toggle_active()
                    end
                  end,
                  mode = { 'i', 'n' },
                  desc = 'Bottom Output',
                },
                ['<M-H>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(-3)
                    end
                  end,
                  mode = { 'i', 'n' },
                  desc = 'Expand Explorer',
                },
                ['<M-L>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(3)
                    end
                  end,
                  mode = { 'i', 'n' },
                  desc = 'Shrink Explorer',
                },
              },
            },
            list = {
              keys = {
                ['/'] = 'explorer_open_search',
                ['i'] = 'explorer_open_search',
                ['<M-j>'] = 'list_down',
                ['<M-k>'] = 'list_up',
                ['<M-l>'] = 'confirm',
                ['<M-h>'] = 'explorer_close',
                ['<C-j>'] = {
                  function()
                    if _G.BottomPanel and _G.BottomPanel.toggle_active then
                      _G.BottomPanel.toggle_active()
                    end
                  end,
                  mode = { 'n' },
                  desc = 'Bottom Output',
                },
                ['<M-H>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(-3)
                    end
                  end,
                  mode = { 'n' },
                  desc = 'Expand Explorer',
                },
                ['<M-L>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(3)
                    end
                  end,
                  mode = { 'n' },
                  desc = 'Shrink Explorer',
                },
              },
            },
          },
        },
      },
    },
  },
  keys = {
    {
      '<leader>e',
      function()
        if _G.RightPanel then
          _G.RightPanel.open_explorer()
        else
          Snacks.explorer {
            hidden = true,
            ignored = true,
            layout = { layout = { position = 'right', width = 35 } },
          }
        end
      end,
      desc = 'File Explorer',
    },
  },
}
