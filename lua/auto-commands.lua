-- auto-commands.lua
-- Autocommands and functions for Neovim, focused on Markdown notes.

local M = {}

-- Aliases for Neovim APIs
local api = vim.api
local fn = vim.fn
local cmd = vim.cmd
local bo = vim.bo
local wo = vim.wo
local opt_local = vim.opt_local
local uv = vim.uv

-- Simple notification helper
local function notify(msg, level, opts)
  vim.notify(msg, level or vim.log.levels.INFO, opts or {})
end
-- Autocommand Groups
-------------------------------------------------------------------------------
local augroups = {
  user_highlight_yank = api.nvim_create_augroup('UserHighlightYank', { clear = true }),
  user_auto_create_dir = api.nvim_create_augroup('UserAutoCreateDir', { clear = true }),
  user_markdown_autosave = api.nvim_create_augroup('UserMarkdownAutosave', { clear = true }),
  user_markdown_folding = api.nvim_create_augroup('UserMarkdownFolding', { clear = true }),
  user_cursorline = api.nvim_create_augroup('UserCursorLine', { clear = true }),
}

---
-- General Autocommands
-------------------------------------------------------------------------------

-- Highlight yanked text
api.nvim_create_autocmd('TextYankPost', {
  desc = 'Highlight yanked text',
  group = augroups.user_highlight_yank,
  callback = function()
    vim.highlight.on_yank()
  end,
})

-- Auto-reload buffers modified externally (OpenCode AI, git, bottom terminal)
api.nvim_create_autocmd({ 'FocusGained', 'TermLeave', 'BufEnter' }, {
  desc = 'Check for external file changes',
  group = api.nvim_create_augroup('UserAutoReload', { clear = true }),
  callback = function()
    if vim.bo.buftype == '' and vim.fn.mode() ~= 'c' then
      vim.cmd 'silent! checktime'
    end
  end,
})

-- Auto create parent directories on save
api.nvim_create_autocmd('BufWritePre', {
  desc = 'Auto create parent directories',
  group = augroups.user_auto_create_dir,
  callback = function(event)
    -- Skip non-file protocols
    if event.match:match '^%w%w+:[\\/][\\/]' then
      return
    end
    local file = uv.fs_realpath(event.match) or event.match
    vim.fn.mkdir(vim.fn.fnamemodify(file, ':p:h'), 'p')
  end,
})

-- Disable cursorline in Insert Mode (for smoothness while typing)
api.nvim_create_autocmd('InsertEnter', {
  desc = 'Disable cursorline in insert mode',
  group = augroups.user_cursorline,
  callback = function()
    vim.wo.cursorline = false
  end,
})

api.nvim_create_autocmd('InsertLeave', {
  desc = 'Enable cursorline on insert leave',
  group = augroups.user_cursorline,
  callback = function()
    vim.wo.cursorline = true
  end,
})

---
-- Markdown Specific Autocommands & Functions
-------------------------------------------------------------------------------

-- Autosave markdown files silently on InsertLeave and CursorHold (noautocmd prevents format on save lag)
api.nvim_create_autocmd({ 'InsertLeave', 'CursorHold' }, {
  group = augroups.user_markdown_autosave,
  pattern = { '*.md', '*.markdown' },
  callback = function()
    if vim.bo.modified then
      vim.cmd 'noautocmd silent! write'
    end
  end,
  desc = 'Autosave markdown files on CursorHold/InsertLeave',
})

-- User command to echo current buffer's foldexpr
api.nvim_create_user_command('EchoFoldExpr', function()
  local expr = vim.api.nvim_get_option_value('foldexpr', { scope = 'local' })
  notify('Current buffer foldexpr: ' .. expr)
end, { desc = 'Echo current buffer foldexpr' })

-- Enable spellcheck automatically on prose/commit filetypes (while keeping code/data buffers clean even when reusing the same window)
local prose_spell_fts = {
  markdown = true,
  gitcommit = true,
  text = true,
  plaintex = true,
  tex = true,
  norg = true,
}
api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
  group = api.nvim_create_augroup('UserProseSpell', { clear = true }),
  callback = function(args)
    local buf = args.buf
    if not api.nvim_buf_is_valid(buf) then
      return
    end
    if vim.b[buf].spell_override ~= nil then
      opt_local.spell = vim.b[buf].spell_override
    else
      opt_local.spell = prose_spell_fts[bo[buf].filetype] == true
    end
  end,
  desc = 'Scope spellcheck to prose and git commit buffers per buffer',
})

local function apply_initial_fold_state(buf, win)
  if not api.nvim_buf_is_valid(buf) or not api.nvim_win_is_valid(win) then
    return
  end
  if api.nvim_win_get_buf(win) ~= buf then
    return
  end
  if bo[buf].buftype ~= '' or bo[buf].filetype == '' then
    vim.w[win]._fold_owner_buf = nil
    return
  end
  if vim.w[win]._fold_owner_buf == buf then
    return
  end

  vim.w[win]._fold_owner_buf = buf

  if bo[buf].filetype == 'markdown' then
    vim.wo[win].foldmethod = 'expr'
    vim.wo[win].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
    vim.wo[win].foldlevel = 0
  else
    vim.wo[win].foldlevel = 99
  end
end

api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
  group = augroups.user_markdown_folding,
  callback = function(args)
    apply_initial_fold_state(args.buf, api.nvim_get_current_win())
  end,
  desc = 'Set default fold state per window and buffer',
})

-- FileType markdown setup
api.nvim_create_autocmd('FileType', {
  pattern = 'markdown',
  group = augroups.user_markdown_folding,
  callback = function(args)
    if not api.nvim_buf_is_valid(args.buf) or bo[args.buf].filetype ~= 'markdown' then
      return
    end
    opt_local.fillchars:append { eob = ' ' }

    -- Local options for Markdown note taking
    opt_local.wrap = true -- Wrap long lines of text
    opt_local.linebreak = true -- Break lines at word boundaries instead of mid-character
    opt_local.conceallevel = 2 -- Conceal raw formatting syntax (for render-markdown.nvim)
    if vim.b[args.buf].spell_override == nil then
      opt_local.spell = true -- Enable spellchecking for notes unless explicitly toggled off
    end
    if vim.b[args.buf].diagnostics_override == nil then
      vim.diagnostic.enable(false, { bufnr = args.buf })
    end

    -- Visual line navigation limited strictly to markdown files
    vim.keymap.set({ 'n', 'x' }, 'j', "v:count == 0 ? 'gj' : 'j'", { expr = true, silent = true, buffer = args.buf })
    vim.keymap.set({ 'n', 'x' }, 'k', "v:count == 0 ? 'gk' : 'k'", { expr = true, silent = true, buffer = args.buf })
  end,
  desc = 'Setup Markdown local options',
})

-- Keep Treesitter folding (queries/markdown/folds.scm) active for markdown even if an LSP attaches
api.nvim_create_autocmd('LspAttach', {
  group = augroups.user_markdown_folding,
  callback = function(args)
    if bo[args.buf].filetype ~= 'markdown' then
      return
    end
    vim.schedule(function()
      if not api.nvim_buf_is_valid(args.buf) then
        return
      end
      for _, win in ipairs(fn.win_findbuf(args.buf)) do
        if api.nvim_win_is_valid(win) then
          vim.wo[win].foldmethod = 'expr'
          vim.wo[win].foldexpr = 'v:lua.vim.treesitter.foldexpr()'
        end
      end
    end)
  end,
  desc = 'Preserve Treesitter heading folding for markdown',
})

-- Function to choose fold level (can be called via :lua require('auto-commands').choose_fold_level(1))
function M.choose_fold_level(level_to_apply)
  local current_foldmethod = wo[0].foldmethod
  if not (current_foldmethod == 'expr' or current_foldmethod == 'manual' or current_foldmethod == 'syntax') then
    notify("Current foldmethod ('" .. current_foldmethod .. "') does not support level-based folding.", vim.log.levels.WARN)
    return
  end

  if level_to_apply <= 0 then
    cmd 'normal! zM'
    notify('All folds closed.', vim.log.levels.INFO, { title = 'Folding' })
  else
    cmd 'normal! zM'
    cmd('normal! ' .. level_to_apply .. 'zr')
  end
end

-- Restore cursor position on file open from ShaDa mark '"'
api.nvim_create_autocmd('BufReadPost', {
  group = api.nvim_create_augroup('UserLastPositionJump', { clear = true }),
  callback = function(args)
    local bt = vim.bo[args.buf].buftype
    local ft = vim.bo[args.buf].filetype
    if bt ~= '' or ft == 'gitcommit' or ft == 'gitrebase' or ft == 'commit' or ft == 'diff' then
      return
    end
    local mark = api.nvim_buf_get_mark(args.buf, '"')
    local line_count = api.nvim_buf_line_count(args.buf)
    if mark[1] > 0 and mark[1] <= line_count then
      pcall(api.nvim_win_set_cursor, 0, mark)
      pcall(vim.cmd, 'normal! zv')
    end
  end,
  desc = 'Restore last cursor position on file open from ShaDa mark',
})

-- Pre-warm explorer git status cache on directory change or session load
api.nvim_create_autocmd({ 'DirChanged', 'SessionLoadPost' }, {
  group = api.nvim_create_augroup('UserExplorerGitPrewarm', { clear = true }),
  callback = function()
    pcall(function()
      require('snacks.explorer.git').update(vim.fn.getcwd(), { untracked = true })
    end)
  end,
  desc = 'Pre-warm explorer git status cache on directory change or session load',
})

return M
