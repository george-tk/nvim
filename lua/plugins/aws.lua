local local_dir = vim.fn.expand '~/Projects/aws-explorer.nvim'
local has_local = vim.fn.isdirectory(local_dir) == 1

return {
  {
    not has_local and 'george-tk/aws-explorer.nvim' or nil,
    dir = has_local and local_dir or nil,
    branch = not has_local and 'dev' or nil,
    name = 'aws-explorer.nvim',
    cmd = { 'AwsExplorer' },
    keys = {
      {
        '<leader>A',
        function()
          if _G.RightPanel and _G.RightPanel.open_aws then
            _G.RightPanel.open_aws()
          else
            vim.cmd 'AwsExplorer toggle'
          end
        end,
        desc = 'Toggle AWS Explorer',
      },
    },
    opts = {
      sso = {
        auto_login = true,
        default_region = 'eu-west-2',
      },
      ec2 = {
        terminal_opener = function(cmd, opts)
          return require('utils.layout').BottomPanel.open_cmd_terminal(cmd, opts)
        end,
      },
      profiles = {
        floci = {
          endpoint_url = 'http://localhost:4566',
          region = 'us-east-1',
          env = {
            AWS_ACCESS_KEY_ID = 'test',
            AWS_SECRET_ACCESS_KEY = 'test',
          },
        },
      },
    },
  },
}
