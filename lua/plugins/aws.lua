return {
  {
    dir = vim.fn.expand '~/Projects/aws-explorer.nvim',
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
      profile = 'floci',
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
