--  NOTE: Must happen before plugins are loaded (otherwise wrong leader will be used)
vim.g.mapleader = ' '
vim.g.maplocalleader = ' '

-- Prevent <Space> from moving cursor forward 1 character in Normal/Visual mode when a <leader> chord times out or is unmapped
vim.keymap.set({ 'n', 'v' }, '<Space>', '<Nop>', { silent = true })

-- Clear highlights on search
vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<CR>')

-- Unified Normal-mode return (<M-n> across all modes; matches <Esc> in Normal, zero <Esc> lag in Terminal)
vim.keymap.set('n', '<M-n>', '<cmd>nohlsearch<CR>', { desc = 'Clear Search Highlight' })
vim.keymap.set({ 'i', 'v', 'c' }, '<M-n>', '<Esc>', { desc = 'Return to Normal Mode' })
vim.keymap.set('t', '<M-n>', '<C-\\><C-n>', { desc = 'Exit Terminal Mode' })

-- Clipboard-Safe Editing (Deletes/Changes go to black hole; X = Cut)
vim.keymap.set({ 'n', 'x' }, 'd', '"_d', { desc = 'Delete (no yank)' })
vim.keymap.set({ 'n', 'x' }, 'D', '"_D', { desc = 'Delete to EOL (no yank)' })
vim.keymap.set({ 'n', 'x' }, 'c', '"_c', { desc = 'Change (no yank)' })
vim.keymap.set({ 'n', 'x' }, 'C', '"_C', { desc = 'Change to EOL (no yank)' })
vim.keymap.set({ 'n', 'x' }, 's', '"_s', { desc = 'Substitute (no yank)' })
vim.keymap.set({ 'n', 'x' }, 'S', '"_S', { desc = 'Substitute line (no yank)' })
vim.keymap.set({ 'n', 'x' }, 'x', '"_x', { desc = 'Delete char (no yank)' })
vim.keymap.set('n', 'p', ']p', { desc = 'Paste below (match indent)' })
vim.keymap.set('n', 'P', '[p', { desc = 'Paste above (match indent)' })
vim.keymap.set('x', 'p', 'P', { desc = 'Paste over selection (no yank)' })

-- Dedicated Cut operator (X + motion, XX = cut line, Visual X = cut selection)
vim.keymap.set({ 'n', 'x' }, 'X', 'd', { desc = 'Cut' })
vim.keymap.set('n', 'XX', 'dd', { desc = 'Cut line' })

-- Seamless Editing Flow (stay selected on indent, stay centered on jumps/search)
vim.keymap.set('x', '<', '<gv', { desc = 'Indent left (keep selection)' })
vim.keymap.set('x', '>', '>gv', { desc = 'Indent right (keep selection)' })
vim.keymap.set('n', '<C-d>', '<C-d>zz', { desc = 'Half-page down (centered)' })
vim.keymap.set('n', '<C-u>', '<C-u>zz', { desc = 'Half-page up (centered)' })
vim.keymap.set('n', 'n', 'nzzzv', { desc = 'Next match (centered)' })
vim.keymap.set('n', 'N', 'Nzzzv', { desc = 'Prev match (centered)' })

-- Spelling (Clean 2-key length, compact cursor box, per-buffer persistence)
vim.keymap.set('n', '<leader>st', function()
  local next_state = not vim.wo.spell
  vim.wo.spell = next_state
  vim.b.spell_override = next_state
end, { desc = 'Spelling Toggle' })
vim.keymap.set('n', '<leader>sn', ']s <leader>ss', { desc = 'Next Spell Error', remap = true })
vim.keymap.set('n', '<leader>sp', '[s <leader>ss', { desc = 'Previous Spell Error', remap = true })

-- Toggle Markdown Dictionary Autocomplete in Blink.cmp (Disabled by default to prevent lag)
local function toggle_markdown_dict()
  vim.g.markdown_dict_completion = not vim.g.markdown_dict_completion
  local state = vim.g.markdown_dict_completion and 'Enabled' or 'Disabled'
  vim.notify('Markdown Dictionary Autocomplete: ' .. state, vim.log.levels.INFO, { title = 'Completion' })
end
_G.toggle_markdown_dict = toggle_markdown_dict
vim.api.nvim_create_user_command('MarkdownDictToggle', toggle_markdown_dict, { desc = 'Toggle Markdown Dictionary Autocomplete' })
vim.keymap.set('n', '<leader>ms', toggle_markdown_dict, { desc = 'Toggle Dictionary Completion' })

-- Toggle Markdown Autocomplete (Disabled by default)
vim.g.markdown_autocomplete_enabled = false
local function toggle_markdown_autocomplete()
  vim.g.markdown_autocomplete_enabled = not vim.g.markdown_autocomplete_enabled
  local state = vim.g.markdown_autocomplete_enabled and 'Enabled (Normal Auto-Popups)' or 'Disabled'
  vim.notify('Markdown Autocomplete: ' .. state, vim.log.levels.INFO, { title = 'Completion' })
end
_G.toggle_markdown_autocomplete = toggle_markdown_autocomplete
vim.api.nvim_create_user_command('MarkdownAutocompleteToggle', toggle_markdown_autocomplete, { desc = 'Toggle Markdown Autocomplete' })
vim.keymap.set('n', '<leader>mp', toggle_markdown_autocomplete, { desc = 'Toggle Markdown Autocomplete' })

-- Toggle Diagnostics for current buffer (Markdown defaults to disabled in auto-commands.lua)
local function toggle_diagnostics()
  local buf = vim.api.nvim_get_current_buf()
  local enabled = not vim.diagnostic.is_enabled { bufnr = buf }
  vim.b[buf].diagnostics_override = enabled
  vim.diagnostic.enable(enabled, { bufnr = buf })
  if enabled and vim.bo[buf].buftype == '' then
    local ok_lint, lint = pcall(require, 'lint')
    if ok_lint then
      lint.try_lint()
    end
  end
  local state = enabled and 'Enabled' or 'Disabled'
  vim.notify('Diagnostics: ' .. state, vim.log.levels.INFO, { title = 'Diagnostics' })
end
_G.toggle_diagnostics = toggle_diagnostics
vim.api.nvim_create_user_command('DiagnosticsToggle', toggle_diagnostics, { desc = 'Toggle Buffer Diagnostics' })
vim.keymap.set('n', '<leader>cd', toggle_diagnostics, { desc = 'Toggle Diagnostics' })

-- Navigation: Markdown Table Cells & Function Parameters (<Tab> / <S-Tab>)
vim.keymap.set('n', '<Tab>', function()
  if vim.bo.filetype == 'markdown' then
    local ok, node = pcall(vim.treesitter.get_node)
    if ok and node then
      while node do
        if node:type() == 'pipe_table' or node:type() == 'table' then
          vim.cmd 'MkdnTableNextCell'
          return
        end
        node = node:parent()
      end
    end
  end
  -- In code files, jump to next function parameter/argument
  local ok, move = pcall(require, 'nvim-treesitter-textobjects.move')
  if ok and move then
    pcall(move.goto_next_start, '@parameter.inner', 'textobjects')
  end
end, { desc = 'Next Table Cell / Parameter' })

vim.keymap.set('n', '<S-Tab>', function()
  if vim.bo.filetype == 'markdown' then
    local ok, node = pcall(vim.treesitter.get_node)
    if ok and node then
      while node do
        if node:type() == 'pipe_table' or node:type() == 'table' then
          vim.cmd 'MkdnTablePrevCell'
          return
        end
        node = node:parent()
      end
    end
  end
  -- In code files, jump to previous function parameter/argument
  local ok, move = pcall(require, 'nvim-treesitter-textobjects.move')
  if ok and move then
    pcall(move.goto_previous_start, '@parameter.inner', 'textobjects')
  end
end, { desc = 'Previous Table Cell / Parameter' })

-------------------------------------------------------------------------------
-- 3-Zone IDE Layout Engine Bridge (lazy-loaded after UIEnter)
-------------------------------------------------------------------------------

local function get_layout()
  return require 'utils.layout'
end

vim.api.nvim_create_autocmd('UIEnter', {
  once = true,
  callback = function()
    vim.schedule(get_layout)
  end,
})

-------------------------------------------------------------------------------
-- Smart Buffer Management & Layout Preservation
-------------------------------------------------------------------------------

local function smart_close()
  if vim.api.nvim_get_mode().mode:match '^[it]' then
    vim.cmd 'stopinsert'
  end
  local cur_win = vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(cur_win) then
    return
  end

  local cur_buf = vim.api.nvim_win_get_buf(cur_win)
  local layout = get_layout()
  local info = layout.get_win_info(cur_win)

  -- 0. If inside any floating window: close cleanly (and unmount sqmeow popup state if floating SQL results)
  local cfg = vim.api.nvim_win_get_config(cur_win)
  if cfg.relative and cfg.relative ~= '' then
    local ft = vim.bo[cur_buf].filetype
    local bname = vim.api.nvim_buf_get_name(cur_buf)
    if (ft == 'dbout' or ft == 'sqmeow-result' or bname:find 'sqmeow://result' ~= nil) and ft ~= 'sqmeow-drawer' then
      if layout.BottomPanel and layout.BottomPanel.close_dbout then
        layout.BottomPanel.close_dbout(true)
      else
        pcall(vim.api.nvim_win_close, cur_win, true)
      end
      local ed = layout.get_editor_win and layout.get_editor_win()
      if ed and vim.api.nvim_win_is_valid(ed) then
        vim.api.nvim_set_current_win(ed)
      end
      return
    end
    pcall(vim.api.nvim_win_close, cur_win, true)
    return
  end

  -- 1. If inside Right Panel (Explorer, DBUI, AI, Neogit, Dockyard, GrugFar): close sub-view or hide the Right Panel
  if info.is_explorer or info.is_dbui or info.is_opencode or info.is_neogit or info.is_dockyard or info.is_grugfar or info.is_jira then
    if (info.is_neogit and info.ft ~= 'NeogitStatus') or (info.is_dockyard and info.ft ~= 'dockyard') then
      -- Inside a Neogit or Dockyard sub-view/popup/loglens/files in the Right Panel: trigger its native `q` close to return to main view
      vim.wo[cur_win].winfixbuf = false
      vim.cmd 'stopinsert'
      vim.api.nvim_feedkeys('q', 'm', false)
      return
    end
    layout.RightPanel.close_all()
    local ed = layout.get_editor_win()
    if ed and vim.api.nvim_win_is_valid(ed) then
      vim.api.nvim_set_current_win(ed)
    end
    return
  end

  -- 2. If inside Bottom Panel (Terminal, SQL Results, Quickfix): terminate terminal or close panel
  if info.is_terminal then
    local ft = vim.bo[cur_buf].filetype
    local bt = vim.bo[cur_buf].buftype
    local bname = vim.api.nvim_buf_get_name(cur_buf)
    local is_dbout = (ft == 'dbout' or ft == 'sqmeow-result' or bname:find 'sqmeow://result' ~= nil) and ft ~= 'sqmeow-drawer' and not bname:find 'drawer'
    local is_qf = (ft == 'qf' or bt == 'quickfix')
    local is_real_term = not is_dbout and not is_qf and (bt == 'terminal' or ft == 'snacks_terminal' or ft == 'terminal' or bname:match '^term://' ~= nil)

    if is_dbout then
      if layout.BottomPanel and layout.BottomPanel.close_dbout then
        layout.BottomPanel.close_dbout(true)
      end
    elseif is_qf then
      if layout.BottomPanel and layout.BottomPanel.close_qf then
        layout.BottomPanel.close_qf(true)
      end
    elseif is_real_term then
      local job_id = vim.api.nvim_buf_is_valid(cur_buf) and vim.b[cur_buf].terminal_job_id or nil
      local ok_list, list = pcall(function()
        return Snacks.terminal.list()
      end)
      if ok_list and type(list) == 'table' then
        for _, t in ipairs(list) do
          if t and t.buf == cur_buf then
            if t.augroup then
              pcall(vim.api.nvim_del_augroup_by_id, t.augroup)
            end
            pcall(function()
              t:destroy()
            end)
          end
        end
      end

      if job_id then
        pcall(vim.fn.jobstop, job_id)
      end
      if vim.api.nvim_buf_is_valid(cur_buf) then
        pcall(vim.api.nvim_buf_delete, cur_buf, { force = true })
      end
    end

    pcall(function()
      require('utils.terminal-tracker').invalidate()
    end)

    local bot_wins = {}
    for _, w in ipairs(vim.api.nvim_list_wins()) do
      if vim.api.nvim_win_is_valid(w) and w ~= cur_win and layout.get_win_info(w).is_terminal then
        table.insert(bot_wins, w)
      end
    end

    if #bot_wins > 0 then
      if vim.api.nvim_win_is_valid(cur_win) then
        pcall(vim.api.nvim_win_close, cur_win, true)
      end
      if vim.api.nvim_win_is_valid(bot_wins[1]) then
        vim.api.nvim_set_current_win(bot_wins[1])
      end
      layout.equalize_splits()
    else
      local tracker_ok, tracker = pcall(require, 'utils.terminal-tracker')
      local remaining = {}
      if tracker_ok and tracker.get_terminals then
        tracker.invalidate()
        remaining = tracker.get_terminals()
      end

      if #remaining > 0 then
        if vim.api.nvim_win_is_valid(cur_win) then
          pcall(vim.api.nvim_win_close, cur_win, true)
        end
        layout.BottomPanel.open_slot(1)
        return
      else
        layout.BottomPanel.close_all(true)
        layout.BottomPanel.active_terminal_count = 1
        local ed = layout.get_editor_win()
        if ed and vim.api.nvim_win_is_valid(ed) then
          vim.api.nvim_set_current_win(ed)
        end
      end
    end

    pcall(function()
      require('lualine').refresh()
    end)
    return
  end

  -- 3. If inside Snacks Dashboard: do nothing
  if vim.bo[cur_buf].filetype == 'snacks_dashboard' then
    return
  end

  -- 4. In Code Editor: safely close buffer while preserving window splits!
  local ring_ok, ring = pcall(require, 'utils.buffer-ring')
  local next_target = nil

  if ring_ok and ring then
    ring.clean_slots()
    for i = 1, ring.max_slots do
      local b = ring.slots[i]
      if b and b ~= cur_buf and vim.api.nvim_buf_is_valid(b) then
        next_target = b
        break
      end
    end
  end

  if next_target and vim.api.nvim_buf_is_valid(next_target) then
    if vim.bo[cur_buf].modified then
      local ok, snacks = pcall(require, 'snacks')
      if ok and snacks.bufdelete then
        snacks.bufdelete { buf = cur_buf }
      else
        pcall(vim.cmd, 'confirm bdelete ' .. cur_buf)
      end
      if vim.api.nvim_buf_is_valid(cur_buf) then
        return
      end
    end
    if ring_ok and ring then
      ring.on_buf_delete(cur_buf)
    end
    vim.wo[cur_win].winfixbuf = false
    pcall(vim.api.nvim_win_set_buf, cur_win, next_target)
    if vim.api.nvim_buf_is_valid(cur_buf) then
      local ok, snacks = pcall(require, 'snacks')
      if ok and snacks.bufdelete then
        snacks.bufdelete { buf = cur_buf }
      else
        pcall(vim.cmd, 'bdelete ' .. cur_buf)
      end
    end
  else
    for _, b in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted and vim.bo[b].modified then
        vim.notify('Save or discard modified buffers before closing the last buffer', vim.log.levels.WARN, { title = 'Close' })
        return
      end
    end
    if ring_ok and ring then
      ring.on_buf_delete(cur_buf)
    end

    local new_buf = vim.api.nvim_create_buf(true, false)
    vim.wo[cur_win].winfixbuf = false
    vim.api.nvim_win_set_buf(cur_win, new_buf)

    local ok_sn, snacks = pcall(require, 'snacks')
    if ok_sn and snacks.bufdelete and snacks.bufdelete.invisible then
      snacks.bufdelete.invisible { force = false }
    else
      for _, b in ipairs(vim.api.nvim_list_bufs()) do
        if b ~= new_buf and vim.api.nvim_buf_is_valid(b) and vim.bo[b].buflisted then
          pcall(vim.api.nvim_buf_delete, b, { force = false })
        end
      end
    end

    if ring_ok and ring and ring.clean_slots then
      ring.clean_slots()
    end
    pcall(function()
      require('lualine').refresh()
    end)

    pcall(function()
      require('persistence').save()
    end)
  end
end

local function smart_bnext()
  local layout = get_layout()
  local info = layout.get_win_info()
  if not info.is_editor then
    local ed = layout.get_editor_win()
    if ed and vim.api.nvim_win_is_valid(ed) then
      vim.api.nvim_set_current_win(ed)
    end
  end
  local ok, ring = pcall(require, 'utils.buffer-ring')
  if ok and ring.next_buffer then
    ring.next_buffer()
  else
    vim.cmd 'bnext'
  end
end

local function smart_bprev()
  local layout = get_layout()
  local info = layout.get_win_info()
  if not info.is_editor then
    local ed = layout.get_editor_win()
    if ed and vim.api.nvim_win_is_valid(ed) then
      vim.api.nvim_set_current_win(ed)
    end
  end
  local ok, ring = pcall(require, 'utils.buffer-ring')
  if ok and ring.prev_buffer then
    ring.prev_buffer()
  else
    vim.cmd 'bprevious'
  end
end

_G.smart_close = smart_close
vim.keymap.set('n', '<leader>q', smart_close, { desc = 'Close Buffer' })
vim.keymap.set({ 'n', 't', 'i' }, '<C-q>', smart_close, { desc = 'Close Buffer / Quit Terminal' })

-- Smart slot navigation (<M-1> through <M-7>) across Editor, Terminal, and Sidebar
local function smart_goto_slot(n)
  local layout = get_layout()
  local cur_win = vim.api.nvim_get_current_win()
  local info = layout.get_win_info(cur_win)

  -- 1. In Bottom Panel (Terminal / SQL Results / Quickfix): switch to visual slot n (or spawn terminal)
  if info.is_terminal then
    layout.BottomPanel.open_slot(n)
    return
  end

  if vim.api.nvim_get_mode().mode:match '^[it]' then
    vim.cmd 'stopinsert'
  end

  -- 2. In Right Panel: switch to right panel slot n
  if info.zone == 'right' then
    layout.RightPanel.open_slot(n)
    return
  end

  if n > 4 then
    layout.RightPanel.open_slot(n)
    return
  end

  -- 3. In Editor: jump to buffer slot n, or trigger filetype creation picker (<leader>n)
  local ring_ok, ring = pcall(require, 'utils.buffer-ring')
  if ring_ok and ring then
    ring.clean_slots()
    local target = ring.slots[n]
    if target and vim.api.nvim_buf_is_valid(target) then
      ring.jump(n)
    else
      if ring.create_filetype_buffer then
        ring.create_filetype_buffer(n)
      else
        vim.wo[cur_win].winfixbuf = false
        vim.cmd 'enew'
      end
    end
  else
    vim.wo[cur_win].winfixbuf = false
    pcall(vim.cmd, 'buffer ' .. n)
  end
end

for i = 1, 9 do
  vim.keymap.set({ 'n', 't', 'i' }, '<M-' .. i .. '>', function()
    smart_goto_slot(i)
  end, { desc = 'Go to / Create Buffer or Panel Slot ' .. i })
end

vim.keymap.set('n', '<leader>n', function()
  local ok, ring = pcall(require, 'utils.buffer-ring')
  if ok and ring.create_filetype_buffer then
    ring.create_filetype_buffer()
  else
    vim.cmd 'enew'
  end
end, { desc = 'New Buffer (with Filetype)' })

vim.keymap.set('n', '<leader>ct', function()
  local ok, ring = pcall(require, 'utils.buffer-ring')
  if ok and ring.change_filetype then
    ring.change_filetype()
  end
end, { desc = 'Change Filetype' })

vim.keymap.set('n', '<leader>p', function()
  require('utils.buffer-ring').toggle_pin()
end, { desc = 'Toggle Pin Buffer' })

vim.keymap.set('n', '<leader>Q', '<cmd>confirm qa<CR>', { desc = 'Quit Neovim' })
vim.keymap.set('n', '<leader><Tab>', smart_bnext, { desc = 'Next Buffer' })
vim.keymap.set('n', '<leader><S-Tab>', smart_bprev, { desc = 'Previous Buffer' })
vim.keymap.set('n', 'L', smart_bnext, { desc = 'Next Buffer' })
vim.keymap.set('n', 'H', smart_bprev, { desc = 'Previous Buffer' })
vim.keymap.set('n', '<leader>r', function()
  local ed = get_layout().get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
    vim.wo[ed].winfixbuf = false
  end
  pcall(vim.cmd, 'b#')
end, { desc = 'Alternate Buffer' })

-------------------------------------------------------------------------------
-- Window Split Management (<leader>w)
-------------------------------------------------------------------------------

vim.keymap.set('n', '<leader>ws', function()
  get_layout().editor_split 'horizontal'
end, { desc = 'Split Horizontally' })
vim.keymap.set('n', '<leader>wv', function()
  get_layout().editor_split 'vertical'
end, { desc = 'Split Vertically' })
vim.keymap.set('n', '<leader>we', function()
  get_layout().reset_window_layout()
end, { desc = 'Balance Window Splits' })
vim.keymap.set('n', '<leader>wq', function()
  get_layout().smart_close_window(smart_close)
end, { desc = 'Close Window Split' })
vim.keymap.set('n', '<leader>wo', function()
  local ed = get_layout().get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
    vim.cmd 'only'
  end
end, { desc = 'Close Other Splits' })

-------------------------------------------------------------------------------
-- Snacks Dashboard (<leader>h = Home, frees <leader>d for Docker)
-------------------------------------------------------------------------------

vim.keymap.set('n', '<leader>h', function()
  if vim.bo.filetype == 'snacks_dashboard' then
    return
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].modified then
      vim.notify('Save or discard modified buffers before opening dashboard', vim.log.levels.WARN, { title = 'Dashboard' })
      return
    end
  end

  local layout = get_layout()
  layout.cleanup_panels_before_save()
  local real_bufs = layout.get_real_editor_bufs()
  if #real_bufs > 0 then
    pcall(function()
      require('persistence').save()
    end)
  end

  local ok_snacks, snacks = pcall(require, 'snacks')
  if ok_snacks and snacks.bufdelete then
    snacks.bufdelete.all()
  end

  vim.cmd 'only'
  Snacks.dashboard.open { win = vim.api.nvim_get_current_win() }
end, { desc = 'Dashboard' })

-------------------------------------------------------------------------------
-- Spatial Navigation Keybindings (<C-h/j/k/l>)
-------------------------------------------------------------------------------

-- <C-l>: Spatial navigation right / Right Panel Toggle
vim.keymap.set({ 'n', 't', 'i' }, '<C-l>', function()
  get_layout().navigate_right()
end, { desc = 'Right / Right Panel' })

-- <C-h>: Spatial navigation left / Return from Right Panel
vim.keymap.set({ 'n', 't', 'i' }, '<C-h>', function()
  get_layout().navigate_left()
end, { desc = 'Left / Editor' })

-- <C-k>: Spatial navigation up / Return from Bottom Panel
vim.keymap.set({ 'n', 't', 'i' }, '<C-k>', function()
  get_layout().navigate_up()
end, { desc = 'Up / Editor' })

-- <C-j>: Spatial navigation down / Focus or Toggle Bottom Output
vim.keymap.set({ 'n', 't', 'i' }, '<C-j>', function()
  get_layout().navigate_down()
end, { desc = 'Down / Bottom Output' })

-------------------------------------------------------------------------------
-- Home-Row Insert & Cmdline Fallbacks (only in 'alt_hjkl' nav_mode)
-- (blink.cmp and snacks.picker take priority when menus/pickers are open)
-------------------------------------------------------------------------------

local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'

if use_alt_nav then
  vim.keymap.set('i', '<M-h>', '<Left>', { desc = 'Move Left (Insert)' })
  vim.keymap.set('i', '<M-l>', '<Right>', { desc = 'Move Right (Insert)' })
  vim.keymap.set('c', '<M-h>', '<Left>', { desc = 'Move Left (Cmdline)' })
  vim.keymap.set('c', '<M-l>', '<CR>', { desc = 'Execute / Confirm (Cmdline)' })
  vim.keymap.set('c', '<M-j>', '<Down>', { desc = 'Next History (Cmdline)' })
  vim.keymap.set('c', '<M-k>', '<Up>', { desc = 'Prev History (Cmdline)' })
end

-------------------------------------------------------------------------------
-- Window Resizing (<M-h/j/k/l> in 'classic', <M-H/J/K/L> in 'alt_hjkl', & <C-w>=)
-------------------------------------------------------------------------------

vim.keymap.set('n', '<C-w>=', function()
  get_layout().reset_window_layout()
end, { desc = 'Reset Default Window Layout' })

local resize_keys = use_alt_nav
  and { left = '<M-H>', right = '<M-L>', up = '<M-K>', down = '<M-J>' }
  or { left = '<M-h>', right = '<M-l>', up = '<M-k>', down = '<M-j>' }

vim.keymap.set({ 'n', 'i', 't' }, resize_keys.left, function()
  get_layout().resize_width(-3)
end, { desc = 'Resize Width / Expand Explorer' })
vim.keymap.set({ 'n', 'i', 't' }, resize_keys.right, function()
  get_layout().resize_width(3)
end, { desc = 'Resize Width / Shrink Explorer' })
vim.keymap.set({ 'n', 'i', 't' }, resize_keys.up, function()
  get_layout().resize_height(2)
end, { desc = 'Expand Bottom Height +2' })
vim.keymap.set({ 'n', 'i', 't' }, resize_keys.down, function()
  get_layout().resize_height(-2)
end, { desc = 'Shrink Bottom Height -2' })
