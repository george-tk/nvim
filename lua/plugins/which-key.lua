return { -- Useful plugin to show you pending keybinds.
  'folke/which-key.nvim',
  event = 'VeryLazy',
  opts = {
    delay = 0,
    icons = {
      group = '',
      mappings = false,
    },
    spec = {
      -- Core Top-Level Groups (individual key descriptions come directly from keymaps/lazy keys)
      { '<leader>c', group = 'Code', mode = { 'n', 'v' } },
      { '<leader>f', group = 'Find', mode = { 'n', 'v' } },
      { '<leader>b', group = 'Database', mode = { 'n', 'v' } },
      { '<leader>a', group = 'Ai', mode = { 'n', 'v' } },
      { '<leader>t', group = 'Todo' },
      { '<leader>g', group = 'Git', mode = { 'n', 'v' } },
      { '<leader>d', group = 'Docker', mode = { 'n', 'v' } },
      { '<leader>m', group = 'Markdown' },
      { '<leader>j', group = 'Jira' },
      { '<leader>s', group = 'Spelling' },
      { '<leader>w', group = 'Window' },

      -- Hide 1-7 buffer/panel slot switching numbers from popup
      { '<leader>1', hidden = true, mode = 'n' },
      { '<leader>2', hidden = true, mode = 'n' },
      { '<leader>3', hidden = true, mode = 'n' },
      { '<leader>4', hidden = true, mode = 'n' },
      { '<leader>5', hidden = true, mode = 'n' },
      { '<leader>6', hidden = true, mode = 'n' },
      { '<leader>7', hidden = true, mode = 'n' },

      -- Hide stray uppercase plugin mappings
      { '<leader>R', hidden = true },
      { '<leader>W', hidden = true },
      { '<leader>S', hidden = true },
      { '<leader>E', hidden = true },
      { '<leader>F', hidden = true },
    },
  },
}
