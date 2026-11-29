return {
  {
    'MeanderingProgrammer/render-markdown.nvim',
    ft = { 'markdown' },
    opts = {
      render_modes = true,
      completions = {
        blink = { enabled = true },
      },
      bullet = {
        enabled = true,
      },
      code = {
        border = 'thin',
        width = 'block',
        right_pad = 2,
      },
      pipe_table = {
        border_virtual = true,
      },
      heading = {
        position = 'overlay',
        sign = false,
        icons = { '󰎤 ', '󰎧 ', '󰎪 ', '󰎭 ', '󰎱 ', '󰎳 ' },
        width = 'block',
        left_pad = 0,
        right_pad = 0,
      },
    },
    dependencies = { 'nvim-treesitter/nvim-treesitter', 'nvim-tree/nvim-web-devicons' },
  },
  {
    'jakewvincent/mkdnflow.nvim',
    ft = { 'markdown', 'text', 'tex', 'plaintex', 'norg' },
    opts = {
      on_attach = function(bufnr)
        vim.keymap.set('n', '<leader>mt', function()
          vim.ui.input({ prompt = 'Table size (cols x rows): ' }, function(input)
            if not input or input == '' then
              return
            end
            local cols, rows = input:match '^(%d+)[%s,xX]+(%d+)$'
            if cols and rows then
              vim.cmd('MkdnTable ' .. cols .. ' ' .. rows)
            else
              vim.notify("Invalid table dimensions. Use 'cols x rows' (e.g., 3x2) or 'cols rows' (e.g., 3 2)", vim.log.levels.ERROR)
            end
          end)
        end, { buffer = bufnr, desc = 'Create Table' })
      end,
      modules = {
        bib = false,
        buffers = false,
        conceal = false,
        cursor = false,
        folds = false,
        foldtext = false,
        links = false,
        lists = true,
        maps = true,
        paths = false,
        tables = true,
        yaml = false,
        completion = false,
      },
      mappings = {
        MkdnEnter = { 'i', '<CR>' },
        MkdnToggleToDo = false,
        MkdnNewListItem = false,
        MkdnNewListItemBelowInsert = false,
        MkdnNewListItemAboveInsert = false,
        MkdnExtendList = false,
        MkdnUpdateNumbering = { 'n', '<leader>mu' },
        MkdnTableNextCell = false,
        MkdnTablePrevCell = false,
        MkdnTableCellNewLine = { 'i', '<M-CR>' },
        MkdnTableNextRow = false,
        MkdnTablePrevRow = false,
        MkdnTableNewRowBelow = { 'n', '<leader>mr' },
        MkdnTableNewRowAbove = { 'n', '<leader>ma' },
        MkdnTableNewColAfter = { 'n', '<leader>mc' },
        MkdnTableNewColBefore = { 'n', '<leader>mb' },
        MkdnTableDeleteRow = { 'n', '<leader>md' },
        MkdnTableDeleteCol = { 'n', '<leader>mx' },
        MkdnTableAlignLeft = false,
        MkdnTableAlignRight = false,
        MkdnTableAlignCenter = false,
        MkdnTableAlignDefault = false,
        MkdnTab = false,
        MkdnSTab = false,
        MkdnIndentListItem = false,
        MkdnDedentListItem = false,
      },
    },
  },
}
