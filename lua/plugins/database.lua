local db = require 'utils.database'

return {

  -- UI component library required by sqmeow
  {
    'MunifTanjim/nui.nvim',
    lazy = true,
  },

  -- Modern Rust-powered Database Client with Schema, Views, Routines, and In-Grid Editing
  {
    '2giosangmitom/sqmeow.nvim',
    dependencies = { 'MunifTanjim/nui.nvim' },
    cmd = 'Sqmeow',
    build = function()
      require('sqmeow').install()
    end,
    init = function()
      local db_ui_group = vim.api.nvim_create_augroup('UserDatabaseUI', { clear = true })

      -- Database UI and result buffers inherit the global spell setting otherwise.
      vim.api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
        group = db_ui_group,
        callback = function(args)
          local buf = args.buf or vim.api.nvim_get_current_buf()
          if not buf or not vim.api.nvim_buf_is_valid(buf) then
            return
          end
          local ft = vim.bo[buf].filetype
          local name = vim.api.nvim_buf_get_name(buf)
          if ft == 'dbui' or ft == 'dbout' or ft == 'sqmeow-drawer' or ft == 'sqmeow-result' or ft == 'sqmeow-erd' or name:find 'sqmeow://' ~= nil then
            vim.opt_local.spell = false
            for _, win in ipairs(vim.fn.win_findbuf(buf)) do
              if vim.api.nvim_win_is_valid(win) then
                vim.wo[win].spell = false
              end
            end
            local cur_win = vim.api.nvim_get_current_win()
            if vim.api.nvim_win_is_valid(cur_win) and vim.api.nvim_win_get_buf(cur_win) == buf then
              vim.wo[cur_win].spell = false
            end
          end
        end,
      })

      -- Automatically bind per-buffer database, attach <CR> execution keymaps, and enable AI completion for SQL buffers
      vim.api.nvim_create_autocmd({ 'FileType', 'BufEnter', 'BufWinEnter' }, {
        group = db_ui_group,
        callback = function(args)
          if vim.g.SessionLoad == 1 then
            return
          end
          local buf = args.buf or vim.api.nvim_get_current_buf()
          if not buf or not vim.api.nvim_buf_is_valid(buf) then
            return
          end

          local ft = vim.bo[buf].filetype
          local buf_name = vim.api.nvim_buf_get_name(buf)
          if ft == '' and buf_name:find('/sqmeow/scratch/', 1, true) then
            vim.bo[buf].filetype = 'sql'
            ft = 'sql'
          end
          local is_sql = ft == 'sql'
            or ft == 'mysql'
            or ft == 'plsql'
            or ft == 'surql'
            or ft == 'cql'
            or vim.b[buf].sqmeow_editor == true
            or vim.b[buf].is_preview_buffer == true
          if not is_sql then
            return
          end

          vim.opt_local.spell = false

          -- Bind <CR> (normal & visual), <leader>br (whole buffer), and <C-c> (cancel) on every SQL buffer
          if not vim.b[buf].sql_exec_keymaps_bound then
            vim.b[buf].sql_exec_keymaps_bound = true
            vim.keymap.set('n', '<CR>', function()
              db.run_query(false)
            end, { buffer = buf, nowait = true, silent = true, desc = 'sqmeow: Run the statement under the cursor' })
            vim.keymap.set('x', '<CR>', function()
              db.run_query(false)
            end, { buffer = buf, nowait = true, silent = true, desc = 'sqmeow: Run the selection' })
            vim.keymap.set('n', '<leader>br', function()
              db.run_query(true)
            end, { buffer = buf, nowait = true, silent = true, desc = 'Run Whole Buffer' })
            vim.keymap.set('n', '<C-c>', function()
              pcall(function()
                require('sqmeow.api.query').cancel()
              end)
            end, { buffer = buf, nowait = true, silent = true, desc = 'sqmeow: Stop the running query' })
            if not vim.b[buf].sqmeow_editor then
              vim.keymap.set('n', ']r', function()
                pcall(function()
                  require('sqmeow.api.query').next_result()
                end)
              end, { buffer = buf, nowait = true, silent = true, desc = "sqmeow: Show the next statement's result" })
              vim.keymap.set('n', '[r', function()
                pcall(function()
                  require('sqmeow.api.query').prev_result()
                end)
              end, { buffer = buf, nowait = true, silent = true, desc = "sqmeow: Show the previous statement's result" })
            end
          end

          local db_url, db_name = db.get_active_db(buf)

          if db_name then
            vim.b[buf].db_name = db_name
            vim.b[buf].sqmeow_connection = db_name
            -- If this buffer is the focused buffer, sync active database & ensure sqmeow connection is open
            if buf == vim.api.nvim_get_current_buf() then
              db.current_db_name = db_name
              db.current_db = db_url or db.get_connection_url(db_name)
              vim.schedule(function()
                if vim.api.nvim_buf_is_valid(buf) then
                  db.setup_drawer_helpers()
                  db.ensure_sqmeow_connection(db_name, true)
                end
              end)
            end
          end

          if not vim.b[buf].sqmeow_table then
            local tbl = db.get_active_table(buf)
            if tbl then
              vim.b[buf].sqmeow_table = tbl
            end
          end

          local ok_lualine, lualine = pcall(require, 'lualine')
          if ok_lualine and lualine.refresh then
            lualine.refresh()
          end
        end,
      })

      -- Explorer-like navigation in sqmeow drawer: Tab/S-Tab, l/CR, h, q, <C-j>
      vim.api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
        group = db_ui_group,
        pattern = { 'sqmeow-drawer', 'sqmeow://drawer*' },
        callback = function(args)
          local buf = args.buf or vim.api.nvim_get_current_buf()
          if not buf or not vim.api.nvim_buf_is_valid(buf) then
            return
          end
          local ft = vim.bo[buf].filetype
          local name = vim.api.nvim_buf_get_name(buf)
          if ft ~= 'sqmeow-drawer' and not name:find 'drawer' then
            return
          end

          vim.b[buf].panel_zone = 'right'
          vim.b[buf].panel_type = 'dbui'
          db.setup_drawer_helpers()
          vim.keymap.set('n', 'l', '<CR>', { buffer = args.buf, remap = true, silent = true, desc = 'Open / Expand Node' })
          vim.keymap.set('n', 'h', function()
            local ok_dr, drawer = pcall(require, 'sqmeow.ui.drawer')
            local node = ok_dr and drawer and drawer.current_node and drawer.current_node() or nil
            if node and node.kind == 'connection' then
              if not node.conn_id then
                return
              end
              local is_open = drawer.is_expanded and drawer.is_expanded(node.conn_id, node.path or {})
              if is_open then
                if drawer.actions and drawer.actions.toggle then
                  drawer.actions.toggle()
                else
                  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'n', false)
                end
              else
                db.disconnect_connection(node.conn_id)
              end
              return
            end

            local cur_line = vim.api.nvim_get_current_line()
            if cur_line:match '^%s+' then
              vim.cmd 'normal! ^'
              local col = vim.fn.col '.'
              while vim.fn.line '.' > 1 and vim.fn.col '.' >= col do
                vim.cmd 'normal! k'
              end
            else
              vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<CR>', true, false, true), 'n', false)
            end
          end, { buffer = args.buf, silent = true, desc = 'Collapse / Parent / Disconnect' })
          vim.keymap.set('n', '<C-j>', function()
            _G.BottomPanel.toggle_active()
          end, { buffer = args.buf, silent = true, desc = 'Bottom Output' })
          vim.keymap.set('n', 'D', function()
            local ok_dr, drawer = pcall(require, 'sqmeow.ui.drawer')
            local node = ok_dr and drawer and drawer.current_node and drawer.current_node() or nil
            if node and node.conn_id then
              db.disconnect_connection(node.conn_id)
            else
              db.disconnect_connection()
            end
          end, { buffer = args.buf, silent = true, desc = 'Disconnect Database (keep saved)' })
          vim.keymap.set('n', 'q', function()
            if _G.RightPanel then
              _G.RightPanel.close_all()
            else
              pcall(function()
                require('sqmeow.api.view').close_drawer()
              end)
            end
          end, { buffer = args.buf, silent = true, desc = 'Close Database Drawer' })
        end,
      })

      -- Result window coordination: keymaps, navigation, sticky headers & winbar
      vim.api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
        group = db_ui_group,
        pattern = { 'sqmeow-result', 'sqmeow://result*' },
        callback = function(args)
          local buf_ft = vim.bo[args.buf].filetype
          local buf_name = vim.api.nvim_buf_get_name(args.buf)
          -- Guard: Never run on database drawer! sqmeow://drawer is the right sidebar, not query results!
          if buf_ft == 'sqmeow-drawer' or buf_name:find 'drawer' then
            return
          end
          if buf_ft ~= 'sqmeow-result' and buf_ft ~= 'dbout' and not buf_name:find 'sqmeow://result' then
            return
          end

          vim.b[args.buf].panel_zone = 'bottom'
          vim.b[args.buf].panel_type = 'dbout'
          vim.bo[args.buf].buflisted = false
          if _G.BottomPanel then
            _G.BottomPanel.last_dbout_buf = args.buf
            _G.BottomPanel.dbout_open = true
            _G.BottomPanel.active_mode = 'dbout'
          end

          -- First/Last column navigation (next/prev column are built-in upstream on <Tab>/<S-Tab> and ]c/[c)
          vim.keymap.set('n', 'g0', function()
            db.first_result_column()
          end, { buffer = args.buf, silent = true, desc = 'First Column' })
          vim.keymap.set('n', 'g$', function()
            db.last_result_column()
          end, { buffer = args.buf, silent = true, desc = 'Last Column' })
          vim.keymap.set('n', 'gi', function()
            require('utils.sql-cell-inspector').inspect_current_cell()
          end, { buffer = args.buf, nowait = true, silent = true, desc = 'Inspect Cell (JSON / XML / Text)' })

          vim.keymap.set('n', 'q', function()
            if _G.smart_close then
              _G.smart_close()
              return
            end
            if _G.BottomPanel and _G.BottomPanel.close_dbout then
              _G.BottomPanel.close_dbout(true)
            else
              pcall(function()
                require('sqmeow.api.view').close()
              end)
            end
            if _G.BottomPanel and _G.BottomPanel.ensure_precedence then
              _G.BottomPanel.ensure_precedence()
            end
            local ed = _G.RightPanel and _G.RightPanel.get_editor_win and _G.RightPanel.get_editor_win()
            if ed and vim.api.nvim_win_is_valid(ed) then
              vim.api.nvim_set_current_win(ed)
            end
          end, { buffer = args.buf, silent = true, desc = 'Close Query Results' })
        end,
      })
    end,
    config = function(_, opts)
      db.setup_drawer_helpers()
      require('sqmeow').setup(opts)
    end,
    opts = {
      ui = {
        winbar = false,
        drawer = {
          position = 'right',
          width = 35,
        },
        result = {
          page_size = 1000,
          column_icons = true,
        },
      },
      keymaps = {
        drawer = {
          toggle = { '<CR>', 'o', 'l' },
        },
      },
    },
    keys = {
      {
        '<leader>bb',
        function()
          if _G.RightPanel then
            _G.RightPanel.open_dbui()
          else
            db.open_drawer()
          end
        end,
        desc = 'Database Explorer',
      },
      {
        '<leader>bf',
        function()
          require('utils.sql-objects').pick_objects()
        end,
        desc = 'Find DB Tables & Columns',
      },
      {
        '<leader>be',
        function()
          require('utils.sql-explain').explain_current()
        end,
        desc = 'Visual Explain Plan (Postgres)',
        mode = { 'n', 'v' },
      },
      {
        '<leader>bt',
        function()
          require('utils.sql-objects').pick_template()
        end,
        desc = 'SQL Query Templates',
      },
      {
        '<leader>bn',
        function()
          db.open_query_scratchpad()
        end,
        desc = 'New Query Scratchpad',
      },
      {
        '<leader>bs',
        function()
          db.select_connection()
        end,
        desc = 'Switch / Bind Database',
      },
      {
        '<leader>bo',
        function()
          if _G.BottomPanel then
            _G.BottomPanel.open_dbout()
          else
            pcall(function()
              require('sqmeow.api.view').open()
            end)
          end
        end,
        desc = 'Query Output',
      },
      {
        '<leader>bO',
        function()
          pcall(function()
            require('sqmeow.api.view').toggle_float()
          end)
        end,
        desc = 'Toggle Float Output',
      },
      {
        '<leader>br',
        function()
          db.run_query(true)
        end,
        desc = 'Run Whole Buffer',
      },
      {
        '<leader>bw',
        function()
          db.save_query()
        end,
        desc = 'Save Query',
      },
      {
        '<leader>bl',
        function()
          db.select_saved_query()
        end,
        desc = 'Load Saved Query',
      },
      {
        '<leader>bv',
        function()
          pcall(function()
            require('sqmeow.api.view').review()
          end)
        end,
        desc = 'Review & Apply In-Grid Edits',
      },
      {
        '<leader>bx',
        function()
          vim.ui.input({ prompt = 'Export Format (csv, json, sql): ', default = 'csv' }, function(fmt)
            if not fmt or fmt == '' then
              return
            end
            pcall(function()
              require('sqmeow.api.export').export { format = vim.trim(fmt), clipboard = true }
            end)
          end)
        end,
        desc = 'Export Results',
      },
      {
        '<leader>bd',
        function()
          db.disconnect_connection()
        end,
        desc = 'Disconnect Database',
      },
      {
        '<leader>bA',
        function()
          db.add_connection()
        end,
        desc = 'Add Database',
      },
      {
        '<leader>bD',
        function()
          db.delete_connection()
        end,
        desc = 'Delete Database',
      },
    },
  },
}
