return {
  'nickjvandyke/opencode.nvim',
  event = 'VeryLazy',
  dependencies = {
    'folke/snacks.nvim',
  },
  config = function()
    local RightPanel = require('utils.layout').RightPanel
    local uv = vim.uv or vim.loop

    ---@type opencode.Opts
    vim.g.opencode_opts = {
      events = {
        permissions = {
          enabled = true,
        },
      },
      server = {
        start = function()
          RightPanel.open_opencode(true, { focus = false })
        end,
      },
    }

    -- Capture visual selection & editor window BEFORE `discovery.get()` / `server.start()`
    -- so opening the OpenCode right split on first use never loses the visual selection.
    local pending_ctx = nil
    local PENDING_CTX_TTL_MS = 3000
    local function capture_editor_context()
      local win = vim.api.nvim_get_current_win()
      local buf = vim.api.nvim_win_get_buf(win)
      local cursor = vim.api.nvim_win_get_cursor(win)
      local mode = vim.fn.mode()
      local kind = (mode == 'V' and 'line') or (mode == 'v' and 'char') or (mode == '\22' and 'block') or nil
      local range = nil
      if kind then
        vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<esc>', true, false, true), 'x', true)
        local from = vim.api.nvim_buf_get_mark(buf, '<')
        local to = vim.api.nvim_buf_get_mark(buf, '>')
        if from[1] > to[1] or (from[1] == to[1] and from[2] > to[2]) then
          from, to = to, from
        end
        if kind == 'block' and from[2] > to[2] then
          from[2], to[2] = to[2], from[2]
        end
        range = {
          from = { from[1], from[2] },
          to = { to[1], to[2] },
          kind = kind,
        }
      end
      pending_ctx = { win = win, buf = buf, cursor = cursor, range = range, ts = uv.now() }
      return kind ~= nil
    end

    local ok_ctx, oc_context = pcall(require, 'opencode.context')
    if ok_ctx and oc_context and oc_context.new and not oc_context._preserve_wrapped then
      local orig_new = oc_context.new
      oc_context._preserve_wrapped = true
      oc_context.new = function(server, range)
        local saved = pending_ctx
        pending_ctx = nil
        if saved and not range and (uv.now() - (saved.ts or 0)) <= PENDING_CTX_TTL_MS then
          if saved.win and vim.api.nvim_win_is_valid(saved.win) then
            pcall(vim.api.nvim_set_current_win, saved.win)
            if saved.cursor then
              pcall(vim.api.nvim_win_set_cursor, saved.win, saved.cursor)
            end
          end
          return orig_new(server, saved.range)
        end
        return orig_new(server, range)
      end
    end

    -- Advertise '@' and '/' as trigger characters on `opencode_ask_cmp`
    -- and serve recursive workspace file completions asynchronously when typing `./`
    local MAX_FILE_ITEMS = 2000
    local file_cache = { cwd = nil, ts = 0, items = {} }
    local file_inflight = { cwd = nil, callbacks = {} }

    local function get_workspace_file_items_async(cb)
      local cwd = vim.fn.getcwd()
      local now = uv.now()
      if file_cache.cwd == cwd and (now - file_cache.ts) < 10000 and #file_cache.items > 0 then
        cb(file_cache.items)
        return
      end

      if file_inflight.cwd == cwd then
        table.insert(file_inflight.callbacks, cb)
        return
      end

      file_inflight = { cwd = cwd, callbacks = { cb } }
      local cmd = vim.fn.executable 'rg' == 1
          and { 'rg', '--files', '--color=never', '--hidden', '-g', '!.git' }
        or { 'git', 'ls-files', '--cached', '--others', '--exclude-standard' }

      vim.system(cmd, { cwd = cwd, text = true }, function(res)
        local items = {}
        if res.code == 0 and res.stdout and res.stdout ~= '' then
          local file_kind = vim.lsp.protocol.CompletionItemKind.File
          local plain_fmt = vim.lsp.protocol.InsertTextFormat.PlainText
          for line in res.stdout:gmatch '[^\r\n]+' do
            local clean = line:gsub('^%./', '')
            if clean ~= '' then
              table.insert(items, {
                label = clean,
                filterText = clean,
                insertText = clean,
                insertTextFormat = plain_fmt,
                kind = file_kind,
              })
              if #items >= MAX_FILE_ITEMS then
                break
              end
            end
          end
        end
        vim.schedule(function()
          file_cache = { cwd = cwd, ts = uv.now(), items = items }
          local pending = file_inflight.cwd == cwd and file_inflight.callbacks or { cb }
          if file_inflight.cwd == cwd then
            file_inflight = { cwd = nil, callbacks = {} }
          end
          for _, fn in ipairs(pending) do
            fn(items)
          end
        end)
      end)
    end

    local ok_cmp, oc_cmp = pcall(require, 'opencode.ui.ask.cmp')
    if ok_cmp and oc_cmp and oc_cmp.cmd and not oc_cmp._trigger_wrapped then
      local orig_cmd = oc_cmp.cmd
      oc_cmp._trigger_wrapped = true
      oc_cmp.cmd = function(dispatchers, config)
        local srv = orig_cmd(dispatchers, config)
        local orig_req = srv.request
        srv.request = function(method, params, callback)
          if method == vim.lsp.protocol.Methods.initialize then
            return orig_req(method, params, function(err, result)
              if result and result.capabilities and result.capabilities.completionProvider then
                result.capabilities.completionProvider.triggerCharacters = { '@', '/' }
              end
              callback(err, result)
            end)
          elseif method == vim.lsp.protocol.Methods.textDocument_completion then
            local line = vim.api.nvim_get_current_line()
            local col = vim.api.nvim_win_get_cursor(0)[2]
            local before = line:sub(1, col)
            if before:find '^%./[%w_%-%.%/]*$' or before:find '%s%./[%w_%-%.%/]*$' then
              get_workspace_file_items_async(function(items)
                callback(nil, items)
              end)
              return
            end
          end
          return orig_req(method, params, callback)
        end
        return srv
      end
    end

    local active_session_id = nil
    local creating_session = nil

    vim.api.nvim_create_autocmd('TermRequest', {
      group = vim.api.nvim_create_augroup('OpencodeSessionSelection', { clear = true }),
      callback = function(args)
        if vim.b[args.buf].panel_type ~= 'opencode' then
          return
        end
        local sequence = args.data and args.data.sequence
        local selection = type(sequence) == 'string' and sequence:match '^\27%]777;opencode%-session;([%w_%-]+)$'
        if selection == 'home' then
          active_session_id = nil
        elseif selection and selection:match '^ses_' then
          active_session_id = selection
        end
      end,
    })

    local function set_prompt_running(running)
      if _G.OpencodePromptRunning ~= running then
        _G.OpencodePromptRunning = running
        local ok_l, lualine = pcall(require, 'lualine')
        if ok_l then
          lualine.refresh { place = { 'statusline' } }
        end
      end
    end

    local function create_fresh_session(server, focus_panel)
      local Promise = require 'opencode.promise'
      if creating_session then
        return creating_session
      end
      creating_session = server
        :request('/api/session', 'POST', { location = { directory = vim.fn.getcwd() } })
        :next(function(res)
          local created = type(res) == 'table' and (res.data or res) or nil
          if created and created.id then
            active_session_id = created.id
            RightPanel.open_opencode(true, { focus = focus_panel == true, session_id = created.id, restart = true })
            return Promise.resolve(created)
          end
          return Promise.reject 'Could not create an OpenCode session'
        end)
        :finally(function()
          creating_session = nil
        end)
      return creating_session
    end

    local ok_srv, oc_server = pcall(require, 'opencode.server')
    if ok_srv and oc_server and oc_server.resolve_session and not oc_server._autocreate_wrapped then
      oc_server._autocreate_wrapped = true
      oc_server.resolve_session = function(self)
        local Promise = require 'opencode.promise'
        if not active_session_id then
          return create_fresh_session(self, false)
        end
        return self:request('/api/session/' .. active_session_id, 'GET'):next(function(res)
          local session = type(res) == 'table' and (res.data or res) or nil
          if not session or not session.id or (session.time and session.time.archived) then
            return Promise.reject 'The selected OpenCode session is unavailable'
          end
          return Promise.resolve(session)
        end)
      end
    end

    -- Toggle OpenCode agent between `plan` and `build`.
    -- When a TUI terminal is running, ONLY send Shift-Tab (v2 agent.cycle) to its PTY.
    -- (Rewriting opencode.json + `opencode reload` raced with the key on WSL.)
    local function toggle_opencode_agent()
      for _, buf in ipairs(vim.api.nvim_list_bufs()) do
        if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buftype == 'terminal' then
          local name = vim.api.nvim_buf_get_name(buf)
          if vim.b[buf].panel_type == 'opencode' or name:lower():find 'opencode' then
            local chan = vim.bo[buf].channel
            if chan and chan > 0 and pcall(vim.api.nvim_chan_send, chan, '\27[Z') then
              vim.notify('OpenCode agent toggled', vim.log.levels.INFO, { title = 'OpenCode' })
              return
            end
          end
        end
      end

      local cfg_path = vim.fn.expand '~/.config/opencode/opencode.json'
      local cfg = {}
      local ok_read, lines = pcall(vim.fn.readfile, cfg_path)
      if ok_read and lines and #lines > 0 then
        local ok_dec, decoded = pcall(vim.json.decode, table.concat(lines, '\n'))
        if ok_dec and type(decoded) == 'table' then
          cfg = decoded
        end
      end

      local current = (cfg.default_agent == 'plan') and 'plan' or 'build'
      local next_agent = (current == 'plan') and 'build' or 'plan'
      cfg.default_agent = next_agent

      local ok_enc, encoded = pcall(vim.json.encode, cfg)
      if ok_enc and encoded then
        pcall(vim.fn.writefile, { encoded }, cfg_path)
      end

      local label = next_agent:sub(1, 1):upper() .. next_agent:sub(2)
      vim.notify('OpenCode default agent → ' .. label .. ' (next session)', vim.log.levels.INFO, { title = 'OpenCode' })
    end

    local function extract_message_info(msg)
      if type(msg) ~= 'table' then
        return nil
      end
      -- OpenCode v2 returns flat message objects (`type = 'user'|'assistant', text = ...`); v1 nests under `info`/`parts`.
      local is_v2 = (msg.info == nil and type(msg.type) == 'string')
      local id = is_v2 and msg.id or (msg.info and msg.info.id)
      local role = is_v2 and msg.type or (msg.info and msg.info.role)
      local created = is_v2 and (msg.time and msg.time.created or 0)
        or (msg.info and msg.info.time and msg.info.time.created or 0)
      local diffs = (not is_v2 and msg.info and msg.info.summary and msg.info.summary.diffs) or {}
      local text = ''
      if is_v2 then
        local raw = type(msg.text) == 'string' and msg.text or (type(msg.content) == 'string' and msg.content or '')
        text = vim.trim(raw)
      else
        local text_parts = {}
        for _, part in ipairs(msg.parts or {}) do
          if part.type == 'text' and not part.synthetic and type(part.text) == 'string' then
            local t = vim.trim(part.text)
            if t ~= '' then
              table.insert(text_parts, t)
            end
          end
        end
        text = table.concat(text_parts, '\n\n')
        if text == '' and msg.info and msg.info.summary and msg.info.summary.title then
          text = msg.info.summary.title
        end
      end
      return {
        id = id,
        role = role,
        created = created,
        text = text,
        diffs = diffs,
      }
    end

    local function format_relative_age(ts_ms)
      if type(ts_ms) ~= 'number' or ts_ms <= 0 then
        return ''
      end
      local diff = math.max(0, os.time() - math.floor(ts_ms / 1000))
      if diff < 60 then
        return 'just now'
      elseif diff < 3600 then
        return math.floor(diff / 60) .. 'm ago'
      elseif diff < 86400 then
        return math.floor(diff / 3600) .. 'h ago'
      elseif diff < 86400 * 30 then
        return math.floor(diff / 86400) .. 'd ago'
      end
      return os.date('%Y-%m-%d', math.floor(ts_ms / 1000))
    end

    local function format_session_preview(session, messages)
      local title = (session and session.title and session.title ~= '') and session.title or 'Untitled Session'
      local updated = session and session.time and (session.time.updated or session.time.created) or 0
      local age = format_relative_age(updated)
      local meta = {}
      if age ~= '' then
        table.insert(meta, 'Updated ' .. age)
      end
      if session and session.id then
        table.insert(meta, '`' .. session.id .. '`')
      end

      local lines = { '# ' .. title }
      if #meta > 0 then
        table.insert(lines, '_' .. table.concat(meta, ' · ') .. '_')
      end
      table.insert(lines, '')

      local revert_msg_id = session and session.revert and session.revert.messageID or nil
      local turns = {}
      for _, raw in ipairs(type(messages) == 'table' and messages or {}) do
        local m = extract_message_info(raw)
        if m then
          if m.id and revert_msg_id and m.id >= revert_msg_id then
            break
          end
          if (m.role == 'user' or m.role == 'assistant') and m.text ~= '' then
            table.insert(turns, m)
          end
        end
      end

      if #turns == 0 then
        table.insert(lines, '_No messages in this session yet._')
        return lines
      end

      local start_idx = math.max(1, #turns - 5)
      if start_idx > 1 then
        table.insert(lines, string.format('_… %d earlier message%s omitted …_', start_idx - 1, start_idx - 1 == 1 and '' or 's'))
        table.insert(lines, '')
      end

      for i = start_idx, #turns do
        local t = turns[i]
        local icon = t.role == 'user' and '󰭹 You' or '󰚩 Assistant'
        local time_str = t.created > 0 and (' · ' .. os.date('%H:%M', math.floor(t.created / 1000))) or ''
        table.insert(lines, '### ' .. icon .. time_str)
        table.insert(lines, '')

        local body = t.text
        if #body > 900 then
          body = vim.trim(body:sub(1, 900)) .. ' …'
        end
        local body_lines = vim.split(body, '\n', { plain = true })
        local max_lines = 14
        for j = 1, math.min(#body_lines, max_lines) do
          table.insert(lines, body_lines[j])
        end
        if #body_lines > max_lines then
          table.insert(lines, '…')
        end
        table.insert(lines, '')
      end

      return lines
    end

    -- Open a Snacks picker of previous OpenCode sessions for the current project with live preview
    local function pick_session_history()
      require('opencode.server.discovery')
        .get()
        :next(function(server)
          return server:get_sessions():next(function(sessions)
            local pool = vim.tbl_filter(function(s)
              return not s.parentID and not (s.time and s.time.archived)
            end, sessions or {})

            if #pool == 0 then
              vim.notify('No previous OpenCode sessions for this project', vim.log.levels.INFO, { title = 'OpenCode' })
              return
            end

            table.sort(pool, function(a, b)
              local ta = (a.time and (a.time.updated or a.time.created)) or 0
              local tb = (b.time and (b.time.updated or b.time.created)) or 0
              return ta > tb
            end)

            local items = {}
            for idx, s in ipairs(pool) do
              local title = (s.title and s.title ~= '') and s.title or ('Session ' .. tostring(s.id))
              local updated = (s.time and (s.time.updated or s.time.created)) or 0
              local age = format_relative_age(updated)
              table.insert(items, {
                idx = idx,
                session_id = s.id,
                session = s,
                title = title,
                age = age,
                is_active = (s.id == active_session_id),
                text = title .. ' ' .. (s.id or '') .. ' ' .. age,
              })
            end

            local preview_cache = {}
            local preview_inflight = {}

            Snacks.picker.pick {
              title = 'OpenCode Session History',
              items = items,
              layout = {
                preset = 'default',
                preview = true,
              },
              format = function(item)
                local ret = {
                  { item.is_active and '● ' or '  ', item.is_active and 'DiagnosticOk' or 'Comment' },
                  { item.title, item.is_active and 'Title' or 'Normal' },
                }
                if item.age ~= '' then
                  table.insert(ret, { '  ' .. item.age, 'Comment' })
                end
                return ret
              end,
              preview = function(ctx)
                local item = ctx.item
                if not item or not item.session_id then
                  return
                end
                ctx.preview:reset()
                ctx.preview:set_title(item.title)

                local cached = preview_cache[item.session_id]
                if cached then
                  ctx.preview:set_lines(cached)
                  ctx.preview:highlight { ft = 'markdown' }
                  return
                end

                ctx.preview:set_lines { '# ' .. item.title, '', '_Loading recent messages…_' }
                ctx.preview:highlight { ft = 'markdown' }

                if preview_inflight[item.session_id] then
                  return
                end
                preview_inflight[item.session_id] = true

                server:curl('/api/session/' .. item.session_id .. '/message', 'GET', nil, function(res)
                  preview_inflight[item.session_id] = nil
                  local messages = (type(res) == 'table' and type(res.data) == 'table') and res.data or res
                  local lines = format_session_preview(item.session, messages)
                  preview_cache[item.session_id] = lines
                  vim.schedule(function()
                    if ctx.picker.closed then
                      return
                    end
                    local cur = ctx.picker:current()
                    if cur and cur.session_id == item.session_id then
                      ctx.preview:reset()
                      ctx.preview:set_title(item.title)
                      ctx.preview:set_lines(lines)
                      ctx.preview:highlight { ft = 'markdown' }
                    end
                  end)
                end, function(err)
                  preview_inflight[item.session_id] = nil
                  local err_lines = { '# ' .. item.title, '', '_Failed to load messages: ' .. tostring(err) .. '_' }
                  vim.schedule(function()
                    if ctx.picker.closed then
                      return
                    end
                    local cur = ctx.picker:current()
                    if cur and cur.session_id == item.session_id then
                      ctx.preview:reset()
                      ctx.preview:set_title(item.title)
                      ctx.preview:set_lines(err_lines)
                      ctx.preview:highlight { ft = 'markdown' }
                    end
                  end)
                end)
              end,
              confirm = function(picker, item)
                picker:close()
                if not item or not item.session_id then
                  return
                end
                active_session_id = item.session_id
                set_prompt_running(false)
                RightPanel.open_opencode(true, { focus = true, session_id = item.session_id, restart = true })
                vim.notify('Resumed OpenCode session: ' .. item.title, vim.log.levels.INFO, { title = 'OpenCode' })
              end,
            }
          end)
        end)
        :catch(function(err)
          if err then
            vim.notify(tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
          end
        end)
    end

    -- Open a Snacks picker of user prompts in the active OpenCode session to revert back N turns
    local function pick_undo_prompt()
      require('opencode.server.discovery')
        .get()
        :next(function(server)
          return server:get_sessions():next(function(sessions)
            if not sessions or #sessions == 0 then
              vim.notify('No active OpenCode session found', vim.log.levels.INFO, { title = 'OpenCode' })
              return
            end

            -- Prefer root (non-subagent) sessions sorted by most recently updated
            local root_sessions = vim.tbl_filter(function(s)
              return not s.parentID
            end, sessions)
            local pool = #root_sessions > 0 and root_sessions or sessions
            table.sort(pool, function(a, b)
              return (a.time and a.time.updated or 0) > (b.time and b.time.updated or 0)
            end)

            local session = pool[1]
            if active_session_id then
              for _, s in ipairs(pool) do
                if s.id == active_session_id then
                  session = s
                  break
                end
              end
            end

            server:curl('/api/session/' .. session.id .. '/message', 'GET', nil, function(res)
              local messages = (type(res) == 'table' and type(res.data) == 'table') and res.data or res
              if type(messages) ~= 'table' or #messages == 0 then
                vim.notify('No prompts to undo in current session', vim.log.levels.INFO, { title = 'OpenCode' })
                return
              end

              local revert_msg_id = session.revert and session.revert.messageID or nil
              local user_msgs = {}
              for _, msg in ipairs(messages) do
                local m = extract_message_info(msg)
                if m then
                  if m.id and revert_msg_id and m.id >= revert_msg_id then
                    break
                  end
                  if m.role == 'user' and m.text ~= '' then
                    table.insert(user_msgs, {
                      id = m.id,
                      created = m.created,
                      full_text = m.text,
                      one_line = m.text:gsub('%s+', ' '),
                      diffs = m.diffs,
                    })
                  end
                end
              end

              if #user_msgs == 0 then
                vim.notify('No prompts to undo in current session', vim.log.levels.INFO, { title = 'OpenCode' })
                return
              end

              local items = {}
              local total = #user_msgs
              for i = total, 1, -1 do
                local m = user_msgs[i]
                local steps_back = total - i + 1
                local time_str = m.created > 0 and os.date('%H:%M:%S', math.floor(m.created / 1000)) or ''
                local preview_lines = {
                  string.format('# Prompt (-%d%s)', steps_back, steps_back == 1 and ' · latest' or ''),
                  '',
                  m.full_text,
                }
                if #m.diffs > 0 then
                  table.insert(preview_lines, '')
                  table.insert(preview_lines, '## Files modified in this turn')
                  for _, d in ipairs(m.diffs) do
                    if d.file then
                      table.insert(preview_lines, string.format('- `%s` (+%d / -%d)', d.file, d.additions or 0, d.deletions or 0))
                    end
                  end
                end

                table.insert(items, {
                  idx = steps_back,
                  steps_back = steps_back,
                  message_id = m.id,
                  text = string.format('[-%d] %s', steps_back, m.one_line),
                  prompt_line = m.one_line,
                  time_str = time_str,
                  preview = {
                    text = table.concat(preview_lines, '\n'),
                    ft = 'markdown',
                  },
                })
              end

              Snacks.picker.pick {
                title = 'Undo AI Prompt (' .. (session.title or 'Current Session') .. ')',
                items = items,
                preview = 'preview',
                layout = {
                  preset = 'vscode',
                  hidden = {},
                },
                format = function(item)
                  local ret = {
                    { string.format('-%d ', item.steps_back), 'Number' },
                    { item.prompt_line, 'Normal' },
                  }
                  if item.time_str ~= '' then
                    table.insert(ret, { '  ' .. item.time_str, 'Comment' })
                  end
                  return ret
                end,
                confirm = function(picker, item)
                  picker:close()
                  if not item or not item.message_id then
                    return
                  end
                  server:curl('/api/session/' .. session.id .. '/revert', 'POST', { messageID = item.message_id }, function()
                    set_prompt_running(false)
                    vim.cmd 'checktime'
                    vim.notify(
                      string.format(
                        'Reverted %d prompt%s back: %s',
                        item.steps_back,
                        item.steps_back == 1 and '' or 's',
                        vim.fn.strcharpart(item.prompt_line, 0, 50)
                      ),
                      vim.log.levels.INFO,
                      { title = 'OpenCode' }
                    )
                  end, function(err)
                    vim.notify('Failed to revert prompt: ' .. tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
                  end)
                end,
              }
            end, function(err)
              vim.notify('Failed to fetch session messages: ' .. tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
            end)
          end)
        end)
        :catch(function(err)
          if err then
            vim.notify(tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
          end
        end)
    end

    -- Keymaps for OpenCode AI under <leader>a (<leader>aa = Ask AI, <leader>ap = AI Panel, <leader>ah = History)
    vim.keymap.set({ 'n', 'x' }, '<leader>aa', function()
      local is_visual = capture_editor_context()
      if is_visual then
        require('opencode').ask '@this: '
        return
      end

      local buf = vim.api.nvim_get_current_buf()
      local bname = vim.api.nvim_buf_get_name(buf)
      if vim.bo[buf].buftype ~= '' or bname == '' then
        require('opencode').ask ''
        return
      end

      local lnum = vim.api.nvim_win_get_cursor(0)[1] - 1
      local line_diags = vim.diagnostic.get(buf, { lnum = lnum })
      if #line_diags > 0 then
        require('opencode').ask '@this @diagnostics: '
      else
        require('opencode').ask '@buffer: '
      end
    end, { desc = 'Ask AI' })

    vim.keymap.set({ 'n' }, '<leader>ap', function()
      RightPanel.open_opencode()
    end, { desc = 'AI Panel' })

    vim.keymap.set({ 'n' }, '<leader>ah', pick_session_history, { desc = 'AI Session History' })

    vim.keymap.set({ 'n', 'x' }, '<leader>as', function()
      capture_editor_context()
      require('opencode').select()
    end, { desc = 'AI Prompts' })

    vim.keymap.set({ 'n' }, '<leader>au', pick_undo_prompt, { desc = 'Undo AI Prompt' })

    vim.keymap.set({ 'n' }, '<leader>an', function()
      active_session_id = nil
      set_prompt_running(false)
      require('opencode.server.discovery')
        .get()
        :next(function(server)
          return create_fresh_session(server, false)
        end)
        :next(function()
          vim.notify('Started new OpenCode session', vim.log.levels.INFO, { title = 'OpenCode' })
        end)
        :catch(function(err)
          if err then
            vim.notify(tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
          end
        end)
    end, { desc = 'New AI Session' })

    vim.keymap.set({ 'n' }, '<leader>ac', function()
      require('opencode').command('compact', '')
    end, { desc = 'Compact AI Session' })

    vim.keymap.set({ 'n' }, '<leader>ax', function()
      set_prompt_running(false)
      require('opencode.server.discovery')
        .get()
        :next(function(server)
          return server:resolve_session():next(function(session)
            return server:request('/api/session/' .. session.id .. '/abort', 'POST')
          end)
        end)
        :catch(function(err)
          if err then
            vim.notify(tostring(err), vim.log.levels.ERROR, { title = 'OpenCode' })
          end
        end)
    end, { desc = 'Stop AI Generation' })

    vim.keymap.set({ 'n' }, '<leader>at', toggle_opencode_agent, { desc = 'Toggle AI Agent (Plan/Build)' })

    vim.keymap.set({ 'n', 'x' }, 'go', function()
      return require('opencode').operator '@this '
    end, { desc = 'Append Range to AI', expr = true })

    vim.keymap.set({ 'n' }, 'goo', function()
      return require('opencode').operator '@this ' .. '_'
    end, { desc = 'Append Line to AI', expr = true })

    vim.keymap.set({ 'n', 't' }, '<C-.>', function()
      RightPanel.open_opencode()
    end, { desc = 'AI Panel' })

    -- Automatically show terminal on prompt submit & update Lualine running indicator
    vim.api.nvim_create_autocmd('User', {
      group = vim.api.nvim_create_augroup('UserOpencodeEvents', { clear = true }),
      pattern = {
        'OpencodeEvent:session.execution.started',
        'OpencodeEvent:session.execution.finished',
        'OpencodeEvent:session.execution.failed',
        'OpencodeEvent:permission.asked',
        'OpencodeEvent:session.status',
        'OpencodeEvent:session.busy',
        'OpencodeEvent:session.idle',
        'OpencodeEvent:session.error',
        'OpencodeEvent:session.updated',
        'OpencodeEvent:message.updated',
        'OpencodeEvent:global.disposed',
        'OpencodeEvent:server.instance.disposed',
      },
      callback = function(args)
        local event = args.data and args.data.event
        if not event then
          return
        end

        local payload = event.data or event.properties or {}
        if event.type == 'permission.asked' then
          RightPanel.open_opencode(true, { focus = false })
        elseif event.type == 'session.execution.started' or event.type == 'session.busy' then
          set_prompt_running(true)
          RightPanel.open_opencode(true, { focus = false })
        elseif event.type == 'session.status' then
          local st = payload.status and payload.status.type
          set_prompt_running(st == 'busy' or st == 'retry')
        elseif
          event.type == 'session.execution.finished'
          or event.type == 'session.execution.failed'
          or event.type == 'session.idle'
          or event.type == 'session.error'
          or event.type == 'global.disposed'
          or event.type == 'server.instance.disposed'
        then
          set_prompt_running(false)
        end
      end,
    })
  end,
}
