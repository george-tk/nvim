return {
  'hat0uma/csvview.nvim',
  ft = { 'csv', 'tsv' },
  cmd = { 'CsvViewEnable', 'CsvViewDisable', 'CsvViewToggle' },
  keys = {
    {
      '<leader>cv',
      '<cmd>CsvViewToggle<CR>',
      ft = { 'csv', 'tsv' },
      desc = 'Toggle CSV Table / Raw View',
    },
  },
  opts = {
    parser = {
      comments = { '#', '//' },
    },
    view = {
      display_mode = 'border',
    },
    keymaps = {
      textobject_field_inner = { 'if', mode = { 'o', 'x' } },
      textobject_field_outer = { 'af', mode = { 'o', 'x' } },
      jump_next_field_end = { '<Tab>', mode = { 'n', 'v' } },
      jump_prev_field_end = { '<S-Tab>', mode = { 'n', 'v' } },
      jump_next_row = { '<Enter>', mode = { 'n', 'v' } },
      jump_prev_row = { '<S-Enter>', mode = { 'n', 'v' } },
    },
  },
  config = function(_, opts)
    local csvview = require 'csvview'
    csvview.setup(opts)

    local raw_ns = vim.api.nvim_create_namespace 'UserCsvRawRainbow'

    -- Paint rainbow columns lazily on visible lines only when CsvView is disabled (raw mode)
    vim.api.nvim_set_decoration_provider(raw_ns, {
      on_win = function(_, _, buf)
        if not (buf and vim.api.nvim_buf_is_valid(buf)) then
          return false
        end
        local ft = vim.bo[buf].filetype
        return (ft == 'csv' or ft == 'tsv') and not csvview.is_enabled(buf)
      end,
      on_line = function(_, _, buf, row)
        local line = vim.api.nvim_buf_get_lines(buf, row, row + 1, false)[1]
        if not line or line == '' then
          return
        end
        local delim = vim.bo[buf].filetype == 'tsv' and '\t' or ','
        local col_idx = 0
        local start_col = 0
        local in_quote = false
        local i = 1
        local len = #line
        while i <= len do
          local ch = line:sub(i, i)
          if ch == '"' then
            if in_quote and line:sub(i + 1, i + 1) == '"' then
              i = i + 1
            else
              in_quote = not in_quote
            end
          elseif ch == delim and not in_quote then
            if i - 1 > start_col then
              vim.api.nvim_buf_set_extmark(buf, raw_ns, row, start_col, {
                end_col = i - 1,
                hl_group = 'CsvViewCol' .. (col_idx % 9),
                ephemeral = true,
              })
            end
            col_idx = col_idx + 1
            start_col = i
          end
          i = i + 1
        end
        if len > start_col then
          vim.api.nvim_buf_set_extmark(buf, raw_ns, row, start_col, {
            end_col = len,
            hl_group = 'CsvViewCol' .. (col_idx % 9),
            ephemeral = true,
          })
        end
      end,
    })

    local group = vim.api.nvim_create_augroup('UserCsvViewAuto', { clear = true })
    vim.api.nvim_create_autocmd('FileType', {
      group = group,
      pattern = { 'csv', 'tsv' },
      callback = function(ev)
        if not csvview.is_enabled(ev.buf) then
          csvview.enable(ev.buf)
        end
      end,
      desc = 'Enable CsvView automatically for CSV/TSV files',
    })

    -- Enable immediately for the buffer that triggered lazy ft load
    local cur = vim.api.nvim_get_current_buf()
    local ft = vim.bo[cur].filetype
    if (ft == 'csv' or ft == 'tsv') and not csvview.is_enabled(cur) then
      csvview.enable(cur)
    end
  end,
}
