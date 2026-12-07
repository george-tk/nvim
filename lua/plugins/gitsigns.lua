return { -- Adds git related signs to the gutter, as well as utilities for managing changes
  'lewis6991/gitsigns.nvim',
  event = { 'BufReadPre', 'BufNewFile' },
  opts = {},
  keys = {
    {
      '<leader>gD',
      function()
        require('gitsigns').diff()
      end,
      desc = 'Gitsigns Diff (Staged & Unstaged)',
    },
    {
      '<leader>gh',
      function()
        require('gitsigns').preview_hunk()
      end,
      desc = 'Preview Hunk',
    },
  },
}
