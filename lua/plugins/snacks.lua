return {
  'folke/snacks.nvim',
  priority = 1000,
  lazy = false,
  opts = {
    indent = {
      indent = {
        enabled = false, -- disable regular indent guides
      },
      scope = {
        cursor = false, -- use the line instead of cursor column (innermost scope on current line)
      },
    },
    input = { enabled = true },
    notifier = {
      filter = function(notif)
        local msg = type(notif) == 'table' and notif.msg or ''
        if type(msg) == 'string' and (msg:find('^sqmeow: disconnected from ') or msg:find('^sqmeow: lost connection to ')) then
          return false
        end
        return true
      end,
    },
    statuscolumn = { enabled = true, folds = { open = true } },
    terminal = {
      enabled = true,
      win = {
        position = 'bottom',
        relative = 'editor',
        height = 0.38,
        wo = {
          winbar = '',
          winfixheight = true,
          winfixbuf = true,
        },
      },
    },
    zen = {
      -- Keep defaults: centers text, wraps, hides status line, line numbers, etc.
    },
  },
  keys = {
    {
      '<leader>z',
      function()
        Snacks.zen()
      end,
      desc = 'Toggle Zen Mode',
    },
  },
}
