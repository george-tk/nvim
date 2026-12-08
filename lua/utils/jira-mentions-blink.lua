-- lua/utils/jira-mentions-blink.lua
-- Context-aware blink.cmp source for editable Jira preview buffers:
--   - `Status: `   -> available transitions for this ticket (async fetch if not yet cached)
--   - `Priority: ` -> Jira priorities with severity icons
--   - `Assignee: ` -> Unassigned + assignable project teammates
--   - `Parent: `   -> None + project Epics
--   - `Labels: `   -> project labels (supports comma-separated appending)
--   - `@...`       -> teammate @mentions (converted to real Jira v3 ADF mention nodes on :w)

local M = {}

function M.new()
  return setmetatable({}, { __index = M })
end

function M:enabled()
  return vim.b.jira_editor ~= nil or vim.b.jira_composer == true
end

function M:get_trigger_characters()
  return { '@', ':', ' ', ',' }
end

local function status_icon_hl(status_name)
  local upper = (status_name or ''):upper()
  if upper:find 'DONE' or upper:find 'CLOSED' or upper:find 'RESOLVED' then
    return '', 'DiagnosticOk'
  elseif upper:find 'PROGRESS' or upper:find 'WORKING' or upper:find 'DEV' then
    return '󱦟', 'DiagnosticWarn'
  elseif upper:find 'REVIEW' or upper:find 'QA' or upper:find 'TEST' then
    return '󰍉', 'JiraEpicKey'
  elseif upper:find 'BLOCK' or upper:find 'REJECT' or upper:find 'BUG' then
    return '󰂭', 'DiagnosticError'
  end
  return '󰄰', 'DiagnosticInfo'
end

local function priority_icon_hl(prio)
  local p = (prio or ''):lower()
  if p == 'highest' or p == 'critical' or p == 'blocker' then
    return '󰈸', 'DiagnosticError'
  elseif p == 'high' then
    return '󰁝', 'DiagnosticWarn'
  elseif p == 'medium' then
    return '󰜥', 'DiagnosticInfo'
  elseif p == 'low' then
    return '󰁅', 'Comment'
  elseif p == 'lowest' then
    return '󰁄', 'Comment'
  end
  return '󰜥', 'Comment'
end

local function make_item(label, detail, line0, start_col0, end_col0, kind, insert_text, icon, hl)
  return {
    label = label,
    detail = (detail and detail ~= '') and detail or nil,
    filterText = label,
    kind = kind or 12,
    data = icon and { jira_icon = icon, jira_hl = hl } or nil,
    textEdit = {
      newText = insert_text or label,
      range = {
        start = { line = line0, character = start_col0 },
        ['end'] = { line = line0, character = end_col0 },
      },
    },
  }
end

function M:get_completions(ctx, callback)
  local ed = vim.b.jira_editor
  if not ed and vim.b.jira_composer ~= true then
    callback { is_incomplete_forward = false, is_incomplete_backward = false, items = {} }
    return
  end

  local ok_exp, jexp = pcall(require, 'utils.jira-explorer')
  if not ok_exp or not jexp then
    callback { is_incomplete_forward = false, is_incomplete_backward = false, items = {} }
    return
  end

  local line = ctx.line or ''
  local line0 = (ctx.cursor and ctx.cursor[1] or 1) - 1
  local col = ctx.cursor and ctx.cursor[2] or #line
  local before = line:sub(1, col)
  local project = (ed and ed.project_key) or vim.b.jira_project

  -- 1. `Status: <value>` -> valid transitions for current ticket (async if not cached yet)
  local st_val_start = before:match '^Status:%s+()'
  if st_val_start and ed and ed.key then
    local function emit_transitions(transitions)
      local items = {}
      local seen = {}
      for _, t in ipairs(transitions or {}) do
        local name = (type(jexp.transition_status_name) == 'function' and jexp.transition_status_name(t))
          or (t.to and t.to.name)
          or t.name
        if name and name ~= '' and not seen[name:lower()] then
          seen[name:lower()] = true
          local ic, hl = status_icon_hl(name)
          table.insert(items, make_item(name, nil, line0, st_val_start - 1, col, 13, nil, ic, hl))
        end
      end
      callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
    end
    local cached = jexp.get_transitions(ed.key)
    if #cached > 0 then
      emit_transitions(cached)
    elseif type(jexp.fetch_transitions) == 'function' then
      jexp.fetch_transitions(ed.key, emit_transitions)
    else
      emit_transitions {}
    end
    return
  end

  -- 2. `Priority: <value>` -> real Jira priorities (async if not cached yet)
  local pr_val_start = before:match '^Priority:%s+()'
  if pr_val_start then
    local function emit_priorities(priorities)
      local items = {}
      for _, p in ipairs(priorities or jexp.PRIORITIES or { 'Highest', 'High', 'Medium', 'Low', 'Lowest' }) do
        local ic, hl = priority_icon_hl(p)
        table.insert(items, make_item(p, nil, line0, pr_val_start - 1, col, 13, nil, ic, hl))
      end
      callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
    end
    if ed and ed.is_local then
      emit_priorities(jexp.PRIORITIES)
    else
      local cached = type(jexp.get_priorities) == 'function' and jexp.get_priorities() or nil
      if cached and #cached > 0 then
        emit_priorities(cached)
      elseif type(jexp.fetch_priorities) == 'function' then
        jexp.fetch_priorities(emit_priorities)
      else
        emit_priorities(jexp.PRIORITIES)
      end
    end
    return
  end

  -- 3. `Assignee: <value>` -> Unassigned + project users
  local as_val_start = before:match '^Assignee:%s+()'
  if as_val_start then
    local function emit_assignees(users)
      local items = {
        make_item('Unassigned', nil, line0, as_val_start - 1, col, 18, nil, '󰀄', 'JiraAssigneeUnassigned'),
      }
      for _, u in ipairs(users or {}) do
        if u.displayName and u.displayName ~= '' then
          table.insert(items, make_item(u.displayName, u.emailAddress, line0, as_val_start - 1, col, 18, nil, '', 'JiraAssignee'))
        end
      end
      callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
    end
    local cached = jexp.get_users(project)
    if #cached > 0 then
      emit_assignees(cached)
    else
      jexp.fetch_users(project, emit_assignees)
    end
    return
  end

  -- 4. `Parent: <value>` -> None + project Epics
  local pa_val_start = before:match '^Parent:%s+()'
  if pa_val_start then
    local function emit_epics(epics)
      local items = {
        make_item('None', nil, line0, pa_val_start - 1, col, 18, nil, '󰜺', 'Comment'),
      }
      for _, ep in ipairs(epics or {}) do
        if ep.key and ep.key ~= '' then
          local label = ep.summary ~= '' and (ep.key .. ' · ' .. ep.summary) or ep.key
          table.insert(items, make_item(label, nil, line0, pa_val_start - 1, col, 18, label, '󰌗', 'JiraEpicKey'))
        end
      end
      callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
    end
    local cached = jexp.get_epics(project)
    if #cached > 0 then
      emit_epics(cached)
    else
      jexp.fetch_epics(project, emit_epics)
    end
    return
  end

  -- 5. `Labels: tag1, <value>` -> project labels (replaces only the last comma-separated token)
  if before:match '^Labels:%s+' then
    local token_start = before:match '.*,%s*()' or before:match '^Labels:%s+()'
    if token_start then
      local function emit_labels(labels)
        local items = {}
        for _, l in ipairs(labels or {}) do
          table.insert(items, make_item(l, nil, line0, token_start - 1, col, 12, nil, '', 'JiraLabelTag'))
        end
        callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
      end
      local cached = jexp.get_labels()
      if #cached > 0 then
        emit_labels(cached)
      else
        jexp.fetch_labels(emit_labels)
      end
      return
    end
  end

  -- 6. `@mention` anywhere in Description or Comments
  local at_start = before:match '()@[%w%.%_%-%s]*$'
  if at_start then
    local function emit_mentions(users)
      local items = {}
      for _, u in ipairs(users or {}) do
        if u.displayName and u.displayName ~= '' then
          local mention = '@' .. u.displayName
          table.insert(items, make_item(mention, u.emailAddress, line0, at_start - 1, col, 18, mention .. ' ', '', 'JiraAssignee'))
        end
      end
      callback { is_incomplete_forward = false, is_incomplete_backward = false, items = items }
    end
    local cached = jexp.get_users(project)
    if #cached > 0 then
      emit_mentions(cached)
    else
      jexp.fetch_users(project, emit_mentions)
    end
    return
  end

  callback { is_incomplete_forward = false, is_incomplete_backward = false, items = {} }
end

return M
