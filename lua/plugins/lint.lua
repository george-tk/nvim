return {
  'mfussenegger/nvim-lint',
  event = { 'BufReadPre', 'BufNewFile' },
  config = function()
    local lint = require 'lint'

    lint.linters_by_ft = {
      dockerfile = { 'hadolint' },
      ['yaml.docker-compose'] = { 'dclint' },
      markdown = { 'markdownlint-cli2' },
      sh = { 'shellcheck' },
      bash = { 'shellcheck' },
    }

    lint.linters['markdownlint-cli2'].args = {
      '--config',
      vim.fs.joinpath(vim.fn.stdpath 'config', 'markdownlint-cli2.yaml'),
      '-',
    }

    if lint.linters.dclint then
      lint.linters.dclint.args = { '--no-color' }
    end

    local group = vim.api.nvim_create_augroup('UserLint', { clear = true })
    vim.api.nvim_create_autocmd({ 'BufReadPost', 'BufWritePost' }, {
      group = group,
      callback = function(args)
        if vim.bo[args.buf].buftype ~= '' or not vim.diagnostic.is_enabled { bufnr = args.buf } then
          return
        end
        lint.try_lint()
      end,
    })
  end,
}
