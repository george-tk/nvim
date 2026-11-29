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
          layout = { layout = { position = 'right', width = 35 } },
          jump = { close = false },
          auto_close = false,
          win = {
            input = {
              keys = {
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
                ['<M-h>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(-3)
                    end
                  end,
                  mode = { 'i', 'n' },
                  desc = 'Expand Explorer',
                },
                ['<M-l>'] = {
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
                ['<C-j>'] = {
                  function()
                    if _G.BottomPanel and _G.BottomPanel.toggle_active then
                      _G.BottomPanel.toggle_active()
                    end
                  end,
                  mode = { 'n' },
                  desc = 'Bottom Output',
                },
                ['<M-h>'] = {
                  function()
                    if _G.smart_resize_width then
                      _G.smart_resize_width(-3)
                    end
                  end,
                  mode = { 'n' },
                  desc = 'Expand Explorer',
                },
                ['<M-l>'] = {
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
