local orig_cwds = {}
local explorer_pickers = setmetatable({}, { __mode = 'v' })
local root_divider_ns = vim.api.nvim_create_namespace 'UserSnacksExplorerRootDivider'

-- Synchronous pre-redraw vertical separator below the root header (0ms, zero pop-in)
vim.api.nvim_set_decoration_provider(root_divider_ns, {
  on_win = function(_, win, buf)
    local picker = explorer_pickers[buf]
    if not picker or picker.closed then
      return false
    end
    vim.api.nvim_buf_clear_namespace(buf, root_divider_ns, 0, -1)
    local list = picker.list
    local first = list and ((type(list.get) == 'function' and list:get(1)) or (list.items and list.items[1])) or nil
    if first and first.file == picker:cwd() and vim.api.nvim_buf_line_count(buf) >= 1 then
      local w = vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_width(win) or 35
      pcall(vim.api.nvim_buf_set_extmark, buf, root_divider_ns, 0, 0, {
        right_gravity = false,
        virt_lines = { { { ('─'):rep(math.max(1, w)), 'WinSeparator' } } },
        priority = 100,
      })
    end
    return false
  end,
})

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
  opts = function(_, opts)
    local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'
    local resize_left = use_alt_nav and '<M-H>' or '<M-h>'
    local resize_right = use_alt_nav and '<M-L>' or '<M-l>'

    local expand_explorer = function()
      if _G.smart_resize_width then
        _G.smart_resize_width(-3)
      end
    end
    local shrink_explorer = function()
      if _G.smart_resize_width then
        _G.smart_resize_width(3)
      end
    end

    local input_keys = {
      -- In Insert mode, <Esc> exits to Normal mode (stays in search); pressing <Esc> again exits search back to Explorer
      ['<Esc>'] = { 'explorer_close_search', mode = { 'n' } },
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
      [resize_left] = { expand_explorer, mode = { 'i', 'n' }, desc = 'Expand Explorer' },
      [resize_right] = { shrink_explorer, mode = { 'i', 'n' }, desc = 'Shrink Explorer' },
    }
    local list_keys = {
      ['/'] = 'explorer_open_search',
      ['i'] = 'explorer_open_search',
      ['<Esc>'] = { 'explorer_escape', mode = { 'n' } },
      ['<C-j>'] = {
        function()
          if _G.BottomPanel and _G.BottomPanel.toggle_active then
            _G.BottomPanel.toggle_active()
          end
        end,
        mode = { 'n' },
        desc = 'Bottom Output',
      },
      [resize_left] = { expand_explorer, mode = { 'n' }, desc = 'Expand Explorer' },
      [resize_right] = { shrink_explorer, mode = { 'n' }, desc = 'Shrink Explorer' },
    }

    if use_alt_nav then
      input_keys['<M-j>'] = { 'list_down', mode = { 'i', 'n' } }
      input_keys['<M-k>'] = { 'list_up', mode = { 'i', 'n' } }
      input_keys['<M-l>'] = { 'confirm', mode = { 'i', 'n' } }
      input_keys['<M-h>'] = { 'explorer_close', mode = { 'i', 'n' } }
      list_keys['<M-j>'] = 'list_down'
      list_keys['<M-k>'] = 'list_up'
      list_keys['<M-l>'] = 'confirm'
      list_keys['<M-h>'] = 'explorer_close'
    else
      input_keys['<Tab>'] = { 'list_down', mode = { 'i', 'n' } }
      input_keys['<S-Tab>'] = { 'list_up', mode = { 'i', 'n' } }
    end

    return vim.tbl_deep_extend('force', opts or {}, {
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
              if item.parent and item.parent.file == ctx.filter.cwd then
                item.parent = nil
              end
            end,
            format = function(item, picker)
              local lbuf = picker.list and picker.list.win and picker.list.win.buf
              if lbuf then
                explorer_pickers[lbuf] = picker
              end
              local cwd = picker:cwd()
              if item.file == cwd then
                local name = vim.fn.fnamemodify(cwd, ':t')
                local parent = vim.fn.fnamemodify(cwd, ':h:~')
                local ret = {
                  { '󰉋 ', 'Special' },
                  { name ~= '' and name or '/', 'Title' },
                }
                if parent ~= '' and parent ~= '.' then
                  table.insert(ret, { '  ' .. parent, 'Comment' })
                end
                return ret
              end
              return Snacks.picker.format.file(item, picker)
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
              explorer_escape = function(picker)
                if not picker or picker.closed then
                  return
                end
                local input_visible = picker.layout and not picker.layout:is_hidden('input')
                local has_query = picker.input and picker.input.get and picker.input:get() ~= ''
                if input_visible or orig_cwds[picker] ~= nil or has_query then
                  close_explorer_search(picker)
                end
              end,
            },
            win = {
              input = { keys = input_keys },
              list = { keys = list_keys },
            },
          },
        },
      },
    })
  end,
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
