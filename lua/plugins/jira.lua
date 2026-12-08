-- lua/plugins/jira.lua
-- Headless letieu/jira.nvim backend paired with Snacks Explorer UI (lua/utils/jira-explorer.lua).
-- Zero UI monkey-patching of jira.board.* / jira.issue.* / jira.edit.*.

return {
  'letieu/jira.nvim',
  dependencies = {
    'nvim-lua/plenary.nvim',
    'MunifTanjim/nui.nvim',
    'folke/snacks.nvim',
  },
  cmd = { 'Jira' },
  keys = {
    {
      '<leader>jj',
      function()
        if _G.RightPanel and _G.RightPanel.open_jira then
          _G.RightPanel.open_jira()
        else
          require('utils.jira-explorer').open()
        end
      end,
      desc = 'Jira Explorer',
    },
    {
      '<leader>jp',
      function()
        require('utils.jira-picker').select_projects()
      end,
      desc = 'Select Projects',
    },
    {
      '<leader>jn',
      function()
        require('utils.jira-local').prompt_create(function()
          require('utils.jira-explorer').refresh()
        end)
      end,
      desc = 'New Local Ticket',
    },
    {
      '<leader>jN',
      function()
        require('utils.jira-picker').with_target_project(function(p)
          require('jira.create').open(p)
        end)
      end,
      desc = 'New Jira Issue',
    },
    {
      '<leader>ji',
      function()
        require('utils.jira-picker').show_issue_details()
      end,
      desc = 'Issue Details',
    },
    {
      '<leader>ja',
      function()
        vim.cmd 'Jira auth login'
      end,
      desc = 'Jira Auth / Login',
    },
  },
  opts = {
    jira = {
      api_version = '3',
      limit = 200,
      logging = false,
    },
  },
}
