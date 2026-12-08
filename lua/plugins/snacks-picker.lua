return {
  'folke/snacks.nvim',
  priority = 1000,
  lazy = false,
  init = function()
    -- Hook snacks.picker.actions.jump so opening files never fails on windows with 'winfixbuf'
    local function setup_picker_jump_protection()
      local ok_actions, actions = pcall(require, 'snacks.picker.actions')
      if not ok_actions or not actions.jump or actions._winfixbuf_hooked then
        return
      end
      actions._winfixbuf_hooked = true

      local orig_jump = actions.jump
      actions.jump = function(picker, item, action)
        local ok_layout, layout = pcall(require, 'utils.layout')
        local function is_editor_win(w)
          if not (w and vim.api.nvim_win_is_valid(w)) then
            return false
          end
          if vim.api.nvim_win_get_tabpage(w) ~= vim.api.nvim_get_current_tabpage() then
            return false
          end
          if vim.api.nvim_win_get_config(w).relative ~= '' then
            return false
          end
          if ok_layout and layout.get_win_info then
            return layout.get_win_info(w).is_editor == true
          end
          return vim.bo[vim.api.nvim_win_get_buf(w)].buftype == ''
        end

        local main_win = picker and picker.main
        local needs_redirect = not is_editor_win(main_win) or (vim.fn.exists '&winfixbuf' == 1 and vim.wo[main_win].winfixbuf)

        if needs_redirect then
          local target_win = ok_layout and layout.get_editor_win and layout.get_editor_win() or nil
          if not is_editor_win(target_win) then
            target_win = nil
            for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
              if is_editor_win(w) then
                target_win = w
                break
              end
            end
          end
          if not target_win then
            vim.cmd 'botright vnew'
            target_win = vim.api.nvim_get_current_win()
          end

          if target_win and vim.api.nvim_win_is_valid(target_win) then
            if vim.fn.exists '&winfixbuf' == 1 then
              vim.wo[target_win].winfixbuf = false
            end
            picker.main = target_win
          end
        end

        return orig_jump(picker, item, action)
      end
    end

    vim.api.nvim_create_autocmd('User', {
      pattern = 'VeryLazy',
      once = true,
      callback = setup_picker_jump_protection,
    })
  end,
  opts = function(_, opts)
    local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'

    local input_keys = {
      ['<M-o>'] = { 'opencode_send', mode = { 'i', 'n' }, desc = 'Send to OpenCode' },
      ['<c-u>'] = { 'preview_scroll_up', mode = { 'i', 'n' } },
      ['<c-d>'] = { 'preview_scroll_down', mode = { 'i', 'n' } },
      ['<c-j>'] = false,
      ['<c-k>'] = false,
    }
    local list_keys = {
      ['<M-o>'] = { 'opencode_send', mode = { 'n', 'x' }, desc = 'Send to OpenCode' },
      ['<c-u>'] = { 'preview_scroll_up', mode = { 'n', 'x' } },
      ['<c-d>'] = { 'preview_scroll_down', mode = { 'n', 'x' } },
      ['<c-j>'] = false,
      ['<c-k>'] = false,
    }

    if use_alt_nav then
      input_keys['<M-j>'] = { 'list_down', mode = { 'i', 'n' } }
      input_keys['<M-k>'] = { 'list_up', mode = { 'i', 'n' } }
      input_keys['<M-l>'] = { 'confirm', mode = { 'i', 'n' } }
      input_keys['<M-h>'] = { 'cancel', mode = { 'i', 'n' } }
      list_keys['<M-j>'] = { 'list_down', mode = { 'n', 'x' } }
      list_keys['<M-k>'] = { 'list_up', mode = { 'n', 'x' } }
      list_keys['<M-l>'] = { 'confirm', mode = { 'n', 'x' } }
      list_keys['<M-h>'] = { 'cancel', mode = { 'n', 'x' } }
    else
      input_keys['<Tab>'] = { 'list_down', mode = { 'i', 'n' } }
      input_keys['<S-Tab>'] = { 'list_up', mode = { 'i', 'n' } }
      input_keys['<C-x>'] = { 'select_and_next', mode = { 'i', 'n' } }
      list_keys['<Tab>'] = { 'list_down', mode = { 'n', 'x' } }
      list_keys['<S-Tab>'] = { 'list_up', mode = { 'n', 'x' } }
      list_keys['<C-x>'] = { 'select_and_next', mode = { 'n', 'x' } }
    end

    local resize_left = use_alt_nav and '<M-H>' or '<M-h>'
    local resize_right = use_alt_nav and '<M-L>' or '<M-l>'
    local expand_panel = function()
      if _G.smart_resize_width then
        _G.smart_resize_width(-3)
      end
    end
    local shrink_panel = function()
      if _G.smart_resize_width then
        _G.smart_resize_width(3)
      end
    end

    local aws_input_keys = {
      [resize_left] = { expand_panel, mode = { 'i', 'n' }, desc = 'Expand AWS Explorer' },
      [resize_right] = { shrink_panel, mode = { 'i', 'n' }, desc = 'Shrink AWS Explorer' },
    }
    local aws_list_keys = {
      [resize_left] = { expand_panel, mode = { 'n' }, desc = 'Expand AWS Explorer' },
      [resize_right] = { shrink_panel, mode = { 'n' }, desc = 'Shrink AWS Explorer' },
    }
    if not use_alt_nav then
      aws_input_keys['<M-j>'] = false
      aws_input_keys['<M-k>'] = false
      aws_list_keys['<M-j>'] = false
      aws_list_keys['<M-k>'] = false
    end

    return vim.tbl_deep_extend('force', opts or {}, {
      picker = {
        enabled = true,
        win = {
          input = { keys = input_keys },
          list = { keys = list_keys },
        },
        actions = {
          opencode_send = function(picker)
            local items = vim.tbl_map(function(item)
              return item.file and require('opencode').format { path = item.file, from = item.pos, to = item.end_pos } or item.text
            end, picker:selected { fallback = true })
            picker:close()
            if #items > 0 then
              require('opencode').prompt(table.concat(items, ', ') .. ' ')
            end
          end,
        },
        sources = {
          files = { hidden = true, ignored = false },
          grep = { hidden = true, ignored = false },
          aws_explorer = {
            win = {
              input = { keys = aws_input_keys },
              list = { keys = aws_list_keys },
            },
          },
        },
      },
    })
  end,
  keys = {
    -- Find Files
    {
      '<leader>ff',
      function()
        Snacks.picker.files()
      end,
      desc = 'Find Files',
    },

    -- Find Word (Normal mode: live grep prompt | Visual mode: grep visual selection)
    {
      '<leader>fw',
      function()
        Snacks.picker.grep {
          search = function(p)
            return p.visual and p.visual.text or ''
          end,
        }
      end,
      desc = 'Find Word',
      mode = { 'n', 'x' },
    },

    -- Undo History (Visual diff time-travel with <C-y>/<C-S-y> yanking)
    {
      '<leader>fu',
      function()
        Snacks.picker.undo()
      end,
      desc = 'Undo History',
    },

    -- Resume Last Picker
    {
      '<leader>fr',
      function()
        Snacks.picker.resume()
      end,
      desc = 'Resume Last Picker',
    },

    -- Switch Project Session (same clean transition as Dashboard project selection)
    {
      '<leader>fp',
      function()
        if _G.PickProjectSession then
          _G.PickProjectSession()
        else
          Snacks.picker.projects()
        end
      end,
      desc = 'Projects',
    },

    -- All Pickers (Meta escape hatch)
    {
      '<leader>fP',
      function()
        Snacks.picker.pickers()
      end,
      desc = 'All Pickers',
    },

    -- Notifications
    {
      '<leader>fn',
      function()
        Snacks.picker.notifications()
      end,
      desc = 'Notifications',
    },

    -- Help Tags
    {
      '<leader>fh',
      function()
        Snacks.picker.help()
      end,
      desc = 'Help Tags',
    },

    -- Keymaps
    {
      '<leader>fk',
      function()
        Snacks.picker.keymaps()
      end,
      desc = 'Keymaps',
    },

    -- Spelling Picker (Autocomplete-style clean dropdown at cursor with zero prompt icons or counts)
    {
      '<leader>ss',
      function()
        Snacks.picker.spelling {
          title = '',
          prompt = '',
          icon = '',
          layout = {
            backdrop = false,
            layout = {
              box = 'vertical',
              backdrop = false,
              relative = 'cursor',
              row = 1,
              col = 0,
              width = 22,
              min_width = 18,
              height = 7,
              min_height = 5,
              border = 'none',
              { win = 'input', height = 1, border = 'none', title = '', footer = '' },
              { win = 'list', border = 'none' },
            },
          },
        }
      end,
      desc = 'Spelling Suggestions',
    },
  },
}
