-- Disable unused runtime plugins FIRST (before anything else loads)
vim.g.loaded_gzip = 1
vim.g.loaded_tar = 1
vim.g.loaded_tarPlugin = 1
vim.g.loaded_zip = 1
vim.g.loaded_zipPlugin = 1
vim.g.loaded_netrw = 1
vim.g.loaded_netrwPlugin = 1
vim.g.loaded_netrwSettings = 1
vim.g.loaded_netrwFileHandlers = 1
vim.g.loaded_matchit = 1
vim.g.loaded_matchparen = 1
vim.g.loaded_2html_plugin = 1
vim.g.loaded_tutor_mode_plugin = 1
vim.g.loaded_spellfile_plugin = 1
vim.g.loaded_rplugin = 1
vim.g.loaded_editorconfig = 1 -- Disable editorconfig for faster startup

-- Right-panel order & visibility (reorder lines or comment out to hide from pill & slot keys)
vim.g.right_panels = {
  'explorer',
  'dbui',
  'opencode',
  'neogit',
  'dockyard',
  'grugfar',
  'jira',
  'aws',
}

-- Navigation & window-resize preset (restart Neovim after changing):
--   'classic'  -> <Tab>/<S-Tab> select, <CR> confirms, <C-x> multi-select, <M-h/j/k/l> resizes windows
--   'alt_hjkl' -> <M-h/j/k/l> selects & confirms, <M-H/J/K/L> resizes windows
if vim.g.nav_mode == nil then
  vim.g.nav_mode = 'classic'
end

if vim.g.vscode then
  vim.keymap.set('n', '<Esc>', '<cmd>nohlsearch<CR>')
else
  -- Remap Keys
  require 'key-mapping'
  -- Core Options
  require 'options'
  -- Plugins
  require 'plugin-loader'
  -- Auto Commands
  require 'auto-commands'
end
