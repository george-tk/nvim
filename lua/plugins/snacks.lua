return {
  'folke/snacks.nvim',
  priority = 1000,
  lazy = false,
  init = function()
    -- Render LSP progress notifications via Snacks.notifier (replaces fidget.nvim)
    local progress = vim.defaulttable()
    vim.api.nvim_create_autocmd('LspProgress', {
      group = vim.api.nvim_create_augroup('UserSnacksLspProgress', { clear = true }),
      callback = function(ev)
        local client = vim.lsp.get_client_by_id(ev.data.client_id)
        local value = ev.data.params.value
        if not client or type(value) ~= 'table' then
          return
        end
        local p = progress[client.id]
        for i = 1, #p + 1 do
          if i == #p + 1 or p[i].token == ev.data.params.token then
            p[i] = {
              token = ev.data.params.token,
              msg = ('[%3d%%] %s%s'):format(
                value.kind == 'end' and 100 or value.percentage or 100,
                value.title or '',
                value.message and (' **%s**'):format(value.message) or ''
              ),
              done = value.kind == 'end',
            }
            break
          end
        end
        local msg = {}
        progress[client.id] = vim.tbl_filter(function(v)
          return table.insert(msg, v.msg) or not v.done
        end, p)
        local spinner = { '⠋', '⠙', '⠹', '⠸', '⠼', '⠴', '⠦', '⠧', '⠇', '⠏' }
        vim.notify(table.concat(msg, '\n'), 'info', {
          id = 'lsp_progress_' .. client.id,
          title = client.name,
          timeout = #progress[client.id] == 0 and 800 or 3000,
          opts = function(notif)
            notif.icon = #progress[client.id] == 0 and ' '
              or spinner[math.floor(vim.uv.hrtime() / (1e6 * 80)) % #spinner + 1]
          end,
        })
      end,
    })
  end,
  opts = function(_, opts)
    local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'
    local input_opts = { enabled = true }
    if use_alt_nav then
      input_opts.win = {
        keys = {
          i_confirm = { '<M-l>', { 'cmp_accept', 'confirm' }, mode = { 'i', 'n' } },
          i_cancel = { '<M-h>', 'cancel', mode = { 'i', 'n' } },
        },
      }
    end

    return vim.tbl_deep_extend('force', opts or {}, {
      indent = {
        indent = {
          enabled = false, -- disable regular indent guides
        },
        scope = {
          cursor = false, -- use the line instead of cursor column (innermost scope on current line)
        },
      },
      input = input_opts,
      notifier = {
        timeout = 1500,
        width = { min = 24, max = 0.55 },
        margin = { top = 0, right = 1, bottom = 1 },
        top_down = false,
        style = 'compact',
        filter = function(notif)
          local msg = type(notif) == 'table' and notif.msg or ''
          if type(msg) == 'string' and (msg:find('^sqmeow: disconnected from ') or msg:find('^sqmeow: lost connection to ')) then
            return false
          end
          if type(notif) == 'table' then
            if notif.level == 'error' or notif.level == vim.log.levels.ERROR then
              notif.timeout = math.max(notif.timeout or 0, 4000)
            elseif notif.level == 'warn' or notif.level == vim.log.levels.WARN then
              notif.timeout = math.max(notif.timeout or 0, 2500)
            end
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
      words = { enabled = true },
      zen = {
        -- Keep defaults: centers text, wraps, hides status line, line numbers, etc.
      },
    })
  end,
  keys = {
    {
      '<leader>fN',
      function()
        Snacks.notifier.hide()
      end,
      desc = 'Dismiss Notifications',
    },
    {
      '<leader>z',
      function()
        Snacks.zen()
      end,
      desc = 'Toggle Zen Mode',
    },
    {
      ']]',
      function()
        Snacks.words.jump(vim.v.count1)
      end,
      desc = 'Next Reference',
      mode = { 'n', 't' },
    },
    {
      '[[',
      function()
        Snacks.words.jump(-vim.v.count1)
      end,
      desc = 'Prev Reference',
      mode = { 'n', 't' },
    },
  },
}
