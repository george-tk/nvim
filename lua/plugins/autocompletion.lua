-- Autocompletion (blink.cmp) — tuned for fast startup, same UX (Tab/snippets, cmdline guards)
return {
  'saghen/blink.cmp',
  version = '1.*', -- prebuilt fuzzy binaries
  event = { 'InsertEnter', 'CmdlineEnter' }, -- load when you actually use completion

  dependencies = {
    -- Snippets (LuaSnip + friendly-snippets)
    {
      'L3MON4D3/LuaSnip',
      build = (function()
        if vim.fn.has 'win32' == 0 and vim.fn.executable 'make' == 1 then
          return 'make install_jsregexp'
        end
      end)(),
      dependencies = {
        'rafamadriz/friendly-snippets',
      },
      config = function()
        local ls = require 'luasnip'
        ls.config.setup {
          history = true,
          updateevents = 'TextChanged,TextChangedI',
        }
        -- Guard luasnip loaders against transient or invalid buffer IDs
        local ok_loaders, loaders = pcall(require, 'luasnip.loaders')
        if ok_loaders and loaders.load_lazy_loaded then
          local orig_load = loaders.load_lazy_loaded
          loaders.load_lazy_loaded = function(bufnr)
            if bufnr and not vim.api.nvim_buf_is_valid(bufnr) then
              return
            end
            pcall(orig_load, bufnr)
          end
        end

        -- Lazy-load VSCode snippets from friendly-snippets
        require('luasnip.loaders.from_vscode').lazy_load {
          include = { 'lua', 'markdown', 'sql' },
        }
      end,
    },

    -- Dictionary source: load only in Markdown to avoid startup cost elsewhere
    { 'Kaiser-Yang/blink-cmp-dictionary', ft = { 'markdown' }, dependencies = { 'nvim-lua/plenary.nvim' } },

    -- lspkind (tiny)
    'onsails/lspkind.nvim',
  },

  opts = function()
    local dict_path = vim.fn.expand '~/.config/nvim/dict/en.txt'
    local lspkind_mod

    local function in_markdown_table()
      if vim.bo.filetype ~= 'markdown' then
        return false
      end
      local ok, node = pcall(vim.treesitter.get_node)
      while ok and node do
        local t = node:type()
        if t == 'pipe_table' or t == 'table' then
          return true
        end
        node = node:parent()
      end
      return false
    end

    ---@type blink.cmp.Config
    return {
      -- Snippet engine
      snippets = { preset = 'luasnip' },

      -- Completion behavior: lighter by default, docs on-demand, clean 2-column UI
      completion = {
        accept = {
          auto_brackets = { enabled = true }, -- () + cursor inside on accept (functions/methods)
        },
        ghost_text = {
          enabled = false,
        },
        documentation = {
          auto_show = true,
          auto_show_delay_ms = 300,
          update_delay_ms = 50,
          window = {
            border = 'rounded',
          },
        },
        trigger = {
          show_on_keyword = true,
          show_on_trigger_character = true,
          show_on_blocked_trigger_characters = function()
            if vim.b.jira_editor or vim.b.jira_composer then
              return { '\n', '\t' }
            end
            local ft = vim.bo.filetype
            if ft == 'sql' or ft == 'mysql' or ft == 'plsql' then
              return { '\n', '\t' }
            end
            return { ' ', '\n', '\t' }
          end,
          show_on_x_blocked_trigger_characters = {},
        },
        list = {
          selection = {
            preselect = function()
              return vim.b.jira_editor ~= nil or vim.b.jira_composer == true
            end,
            auto_insert = false,
          },
        },
        menu = {
          border = 'rounded',
          draw = {
            columns = {
              { 'kind_icon' },
              { 'label', 'label_description', gap = 1 },
            },
            components = {
              kind_icon = {
                ellipsis = false,
                text = function(ctx)
                  local custom = ctx.item and ctx.item.data and ctx.item.data.jira_icon
                  if custom then
                    return custom .. (ctx.icon_gap or ' ')
                  end
                  lspkind_mod = lspkind_mod or require 'lspkind'
                  local icon = lspkind_mod.symbolic(ctx.kind, { mode = 'symbol' })
                  return (icon or '') .. (ctx.icon_gap or ' ')
                end,
                highlight = function(ctx)
                  local custom_hl = ctx.item and ctx.item.data and ctx.item.data.jira_hl
                  if custom_hl then
                    return custom_hl
                  end
                  return ctx.kind_hl
                end,
              },
            },
          },
        },
      },

      -- Exact matches always win, then score (with LSP score_offset boosts), then SQL kind tie-break
      fuzzy = {
        sorts = {
          'exact',
          'score',
          function(a, b)
            local ft = vim.bo.filetype
            if ft ~= 'sql' and ft ~= 'mysql' and ft ~= 'plsql' then
              return nil
            end
            local is_db_a = a.kind == 5 or a.kind == 7 or a.kind == 8 or a.kind == 9
            local is_db_b = b.kind == 5 or b.kind == 7 or b.kind == 8 or b.kind == 9
            if is_db_a ~= is_db_b then
              return is_db_a
            end
            if is_db_a and is_db_b and (a.kind == 5) ~= (b.kind == 5) then
              return a.kind == 5
            end
          end,
          'sort_text',
        },
      },

      -- Sources: keep your defaults; load dictionary only for markdown via plugin ft above
      sources = {
        default = function()
          if vim.b.jira_editor or vim.b.jira_composer then
            return { 'jira_mentions' }
          elseif vim.bo.filetype == 'opencode_ask' then
            return { 'lsp', 'buffer' }
          elseif vim.bo.filetype == 'sql' or vim.bo.filetype == 'mysql' or vim.bo.filetype == 'plsql' then
            return { 'sqmeow', 'sql_keywords', 'lsp', 'snippets', 'buffer' }
          elseif vim.bo.filetype == 'markdown' or vim.bo.filetype == 'text' or vim.bo.filetype == 'gitcommit' then
            if not (vim.g.markdown_autocomplete_enabled or vim.b.markdown_autocomplete_enabled) or in_markdown_table() then
              return {}
            end
            local sources = { 'lsp', 'path', 'snippets', 'buffer' }
            if vim.bo.filetype == 'markdown' then
              table.insert(sources, 1, 'markdown')
            end
            if vim.g.markdown_dict_completion or vim.b.markdown_dict_completion then
              table.insert(sources, 'dictionary')
            end
            return sources
          elseif vim.bo.filetype == 'lua' then
            return { 'lsp', 'path', 'snippets', 'buffer', 'lazydev' }
          end
          return { 'lsp', 'path', 'snippets', 'buffer' }
        end,
        providers = {
          -- LSP: boost variables and in-scope parameters; demote deprecated symbols
          lsp = {
            name = 'LSP',
            module = 'blink.cmp.sources.lsp',
            score_offset = 20,
            transform_items = function(ctx, items)
              if ctx and ctx.bufnr and vim.bo[ctx.bufnr].filetype == 'opencode_ask' then
                local before = (ctx.line and ctx.cursor) and ctx.line:sub(1, ctx.cursor[2]) or ''
                local line0 = (ctx.cursor and ctx.cursor[1] or 1) - 1
                local end_col = ctx.cursor and ctx.cursor[2] or #before

                local at_start = before:find '@[%w_%-]*$'
                if at_start then
                  local out = {}
                  for _, item in ipairs(items) do
                    local text = item.insertText or item.label
                    if type(text) == 'string' and text:sub(1, 1) == '@' then
                      item.textEdit = {
                        newText = text,
                        range = {
                          start = { line = line0, character = at_start - 1 },
                          ['end'] = { line = line0, character = end_col },
                        },
                      }
                      table.insert(out, item)
                    end
                  end
                  return out
                end

                local ds_start = before:match '^()%.%/[%w_%-%.%/]*$' or before:match '%s()%.%/[%w_%-%.%/]*$'
                if ds_start then
                  local query = before:sub(ds_start + 2)
                  local dir_filter = query:match '^(.+/)[^/]*$'
                  local dir_filter_lower = dir_filter and dir_filter:lower() or nil
                  local out = {}
                  for _, item in ipairs(items) do
                    local text = item.insertText or item.label
                    if type(text) == 'string' and text:sub(1, 1) ~= '@' then
                      if not dir_filter_lower or text:lower():find(dir_filter_lower, 1, true) then
                        item.textEdit = {
                          newText = text,
                          range = {
                            start = { line = line0, character = ds_start - 1 },
                            ['end'] = { line = line0, character = end_col },
                          },
                        }
                        table.insert(out, item)
                      end
                    end
                  end
                  return out
                end

                return {}
              end

              for _, item in ipairs(items) do
                if item.kind == 6 or item.kind == 25 or item.kind == 5 or item.kind == 10 then
                  item.score_offset = (item.score_offset or 0) + 100
                end
                if item.deprecated or (item.tags and vim.tbl_contains(item.tags, 1)) then
                  item.score_offset = (item.score_offset or 0) - 100
                end
              end
              return items
            end,
          },

          -- Buffer: quiet fallback (threshold 5 across the board, max 4 items, manual fallback)
          buffer = {
            name = 'Buffer',
            module = 'blink.cmp.sources.buffer',
            min_keyword_length = function(ctx)
              if ctx and ctx.trigger and ctx.trigger.initial_kind == 'manual' then
                return 0
              end
              return 5
            end,
            max_items = 4,
            score_offset = -3,
          },

          -- Path: clean filesystem completion
          path = {
            name = 'Path',
            module = 'blink.cmp.sources.path',
            score_offset = 0,
            opts = {
              trailing_slash = true,
              show_hidden_files_by_default = false,
            },
          },

          -- Sqmeow native database completion (schemas, tables, views, columns, query-aware)
          sqmeow = {
            name = 'Sqmeow',
            module = 'sqmeow.completion.blink',
            min_keyword_length = 0,
            score_offset = 200,
          },

          -- Standalone SQL keywords, clauses, and boilerplate phrases
          sql_keywords = {
            name = 'SQL',
            module = 'utils.sql-keywords-blink',
            min_keyword_length = 0,
            score_offset = 30,
          },

          -- Jira `@` user mention autocomplete inside Jira comment/description composers
          jira_mentions = {
            name = 'Jira',
            module = 'utils.jira-mentions-blink',
            min_keyword_length = 0,
            score_offset = 200,
          },

          -- keep LazyDev provider
          lazydev = { module = 'lazydev.integrations.blink', score_offset = 100 },

          -- dictionary wired to your wordlist
          dictionary = {
            name = 'Dict',
            module = 'blink-cmp-dictionary',
            min_keyword_length = 3,
            opts = {
              dictionary_files = { dict_path },
            },
          },

          -- Snippets provider: clean human-readable names
          snippets = {
            name = 'Snippets',
            module = 'blink.cmp.sources.snippets',
            score_offset = 1,
            opts = {
              use_label_description = false,
            },
            transform_items = function(ctx, items)
              local ok, luasnip = pcall(require, 'luasnip')
              if not ok or not luasnip then
                return items
              end
              for _, item in ipairs(items) do
                if item.data and item.data.snip_id then
                  local snip = luasnip.get_id_snippet(item.data.snip_id)
                  if snip and snip.name and snip.name ~= '' then
                    item.label = snip.name:gsub('-', ' ')
                    item.labelDetails = nil
                  end
                end
              end
              return items
            end,
          },
        },
      },

      -- Cmdline completion: obeys vim.g.nav_mode ('classic' vs 'alt_hjkl')
      cmdline = {
        enabled = true,
        sources = { 'path', 'cmdline', 'buffer' },
        completion = {
          menu = { auto_show = true },
          list = { selection = { preselect = false } },
        },
        keymap = (vim.g.nav_mode == 'alt_hjkl')
            and {
              preset = 'none',
              ['<M-j>'] = { 'select_next', 'fallback' },
              ['<M-k>'] = { 'select_prev', 'fallback' },
              ['<M-l>'] = { 'accept', 'fallback' },
              ['<M-h>'] = { 'hide', 'fallback' },
            }
          or {
            preset = 'none',
            ['<Tab>'] = { 'select_next', 'fallback' },
            ['<S-Tab>'] = { 'select_prev', 'fallback' },
            ['<CR>'] = { 'accept', 'fallback' },
            ['<C-e>'] = { 'hide', 'fallback' },
          },
      },

      -- Insert-mode keymaps: obeys vim.g.nav_mode ('classic' vs 'alt_hjkl')
      keymap = (function()
        local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'
        local md_next_cell = function()
          if in_markdown_table() then
            vim.schedule(function()
              vim.cmd 'MkdnTableNextCell'
            end)
            return true
          end
        end
        local md_prev_cell = function()
          if in_markdown_table() then
            vim.schedule(function()
              vim.cmd 'MkdnTablePrevCell'
            end)
            return true
          end
        end

        local km = {
          preset = 'none',

          -- Show menu and/or docs on demand
          ['<C-Space>'] = { 'show', 'show_documentation', 'hide_documentation' },

          -- Hide
          ['<C-e>'] = { 'hide', 'fallback' },

          -- Scroll docs if open (unified with Normal mode <C-u>/<C-d>)
          ['<C-u>'] = { 'scroll_documentation_up', 'fallback' },
          ['<C-d>'] = { 'scroll_documentation_down', 'fallback' },

          -- Signature help toggle (frees <C-k> for layout.navigate_up in Insert mode)
          ['<C-s>'] = { 'show_signature', 'hide_signature', 'fallback' },
        }

        local jira_meta_cr = function(cmp)
          if not vim.b.jira_editor then
            return false
          end
          local line = vim.api.nvim_get_current_line()
          if line:match '^Status:' or line:match '^Priority:' or line:match '^Assignee:' or line:match '^Parent:' or line:match '^Labels:' then
            if cmp.is_visible() then
              cmp.select_and_accept {
                callback = function()
                  vim.schedule(function()
                    pcall(vim.cmd, 'stopinsert')
                  end)
                end,
              }
            else
              vim.schedule(function()
                pcall(vim.cmd, 'stopinsert')
              end)
            end
            return true
          end
          return false
        end

        if use_alt_nav then
          km['<M-j>'] = { 'show', 'select_next', 'fallback' }
          km['<M-k>'] = { 'show', 'select_prev', 'fallback' }
          km['<M-l>'] = { 'select_and_accept', 'snippet_forward', 'fallback' }
          km['<M-h>'] = { 'hide', 'snippet_backward', 'fallback' }
          km['<Tab>'] = { 'snippet_forward', md_next_cell, 'fallback' }
          km['<S-Tab>'] = { 'snippet_backward', md_prev_cell, 'fallback' }
          km['<CR>'] = { jira_meta_cr, 'fallback' }
        else
          km['<Tab>'] = { 'select_next', 'snippet_forward', md_next_cell, 'fallback' }
          km['<S-Tab>'] = { 'select_prev', 'snippet_backward', md_prev_cell, 'fallback' }
          km['<CR>'] = { jira_meta_cr, 'accept', 'fallback' }
        end

        return km
      end)(),

      -- Signature help (parameter hints) while inside function calls
      signature = {
        enabled = true,
        trigger = {
          enabled = true,
          show_on_keyword = true,
          show_on_trigger_character = true,
          show_on_insert = true,
          show_on_insert_on_trigger_character = true,
          show_on_accept = true,
          show_on_accept_on_trigger_character = true,
        },
        window = {
          border = 'rounded',
          show_documentation = true,
        },
      },

      -- Icon spacing/alignment
      appearance = { nerd_font_variant = 'mono' },
    }
  end,
}
