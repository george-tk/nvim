-- lua/utils/jira-explorer.lua
-- AWS Explorer-style Snacks.picker UI for Jira using letieu/jira.nvim purely as a headless backend.
-- Features:
--   - Collapsible root branches: My Tasks, Board (lazy), Backlog (lazy), Local Tasks (always visible)
--   - AWS-style Project Switcher (`h` at root level)
--   - 2-state Segment-Navigated Markdown Preview (BROWSE <-> EDIT) with render-markdown.nvim,
--     smart per-segment `i`, blink.cmp autocomplete, `:w` diff-save, latest-first comments, and real @mentions.

local M = {}

local BRANCHES = {
  { id = 'my_tasks', label = 'My Tasks', icon = '󰄬', hl = 'JiraIconTask' },
  { id = 'board', label = 'Board', icon = '󰕰', hl = 'JiraIconStory' },
  { id = 'backlog', label = 'Backlog', icon = '󰉋', hl = 'JiraIconDesign' },
}

local COL_GAP = 1
local COLUMNS = {
  { id = 'task', label = '󰄬', menu = '󰄬 Task', width = nil, align = 'left' },
  { id = 'priority', label = '󰈸', menu = '󰈸 Priority', width = 2, align = 'left' },
  { id = 'age', label = '󰔠', menu = '󰔠 Age', width = 3, align = 'left' },
  { id = 'assignee', label = '', menu = ' Assignee', width = 2, align = 'left' },
  { id = 'status', label = '󱦟', menu = '󱦟 Status', width = 13, align = 'left' },
}

local GROUP_MODES = { 'epic', 'status', 'priority', 'assignee', 'none' }
local GROUP_LABELS = {
  epic = 'Epic',
  status = 'Status',
  priority = 'Priority',
  assignee = 'Assignee',
  none = 'None',
}

M.PRIORITIES = { 'Highest', 'High', 'Medium', 'Low', 'Lowest' }
M.COLUMNS = COLUMNS
M.GROUP_MODES = GROUP_MODES

local state = {
  project_key = nil,
  project_name = nil,
  project_mode = false,
  projects_cache = nil,
  custom_jql = nil,
  group_by = 'epic',
  sort = { id = 'status', desc = false },
  branch_expanded = {
    my_tasks = true,
    board = false,
    backlog = false,
    jql = true,
  },
  project_fold_expanded = {},
  group_expanded = {},
  items_by_branch = {},
  loading = {},
  errors = {},
  expanded = {},
  detail_cache = {},
  detail_loading = {},
  transitions_cache = {},
  users_cache = {},
  users_loading = {},
  epics_cache = {},
  epics_loading = {},
  labels_cache = nil,
  labels_loading = nil,
  priorities_cache = nil,
  priorities_loading = nil,
  myself_name = nil,
  myself_loading = false,
  editing_buf = nil,
  in_preview_edit = false,
  picker = nil,
}

-- Namespaces for synchronous list spacing, preview styling, active segment bar, and comment hint
local list_pickers = setmetatable({}, { __mode = 'v' })
local spacing_ns = vim.api.nvim_create_namespace 'UserJiraExplorerSpacing'
local preview_style_ns = vim.api.nvim_create_namespace 'UserJiraPreviewStyle'
local segment_bar_ns = vim.api.nvim_create_namespace 'UserJiraSegmentBar'
local comment_hint_ns = vim.api.nvim_create_namespace 'UserJiraCommentHint'

vim.api.nvim_set_decoration_provider(spacing_ns, {
  on_win = function(_, _, buf)
    local picker = list_pickers[buf]
    if not picker or picker.closed then
      return false
    end
    vim.api.nvim_buf_clear_namespace(buf, spacing_ns, 0, -1)
    local list = picker.list
    if not list then
      return false
    end
    local count = vim.api.nvim_buf_line_count(buf)
    for row = 2, count do
      local idx = (type(list.row2idx) == 'function' and list:row2idx(row)) or row
      local item = (type(list.get) == 'function' and list:get(idx)) or (list.items and list.items[idx])
      local needs_gap = item
        and (
          item.is_branch
          or (item.is_project_fold and not item.is_first_in_branch)
          or (item.is_group and not item.is_first_in_branch)
          or (state.group_by == 'none' and not item.is_project and not item.is_project_fold and not item.is_header and item.depth == 1 and not item.is_first_in_branch)
        )
      if needs_gap then
        pcall(vim.api.nvim_buf_set_extmark, buf, spacing_ns, row - 1, 0, {
          virt_lines_above = true,
          virt_lines = { { { '', 'Normal' } } },
          priority = 90,
        })
      end
    end
    return false
  end,
})

-------------------------------------------------------------------------------
-- Helpers: Headless jira.nvim, Highlights (Catppuccin Mocha), Dates, Auth
-------------------------------------------------------------------------------

local function ensure_jira_loaded()
  local ok_api, api = pcall(require, 'jira.jira-api.api')
  if not ok_api then
    pcall(function()
      require('lazy').load { plugins = { 'jira.nvim' } }
    end)
    ok_api, api = pcall(require, 'jira.jira-api.api')
  end
  return ok_api and api or nil
end

local static_hls_ready = false
local fallback_status_hls = {}

local function ensure_highlights()
  if static_hls_ready then
    return
  end
  static_hls_ready = true
  local ok_u, util = pcall(require, 'jira.common.util')
  if ok_u and util and util.setup_static_highlights then
    pcall(util.setup_static_highlights)
  end
  local defaults = {
    JiraModeBrowse = { fg = '#1e1e2e', bg = '#89b4fa', bold = true, default = true },
    JiraModeEdit = { fg = '#1e1e2e', bg = '#fab387', bold = true, default = true },
    JiraSegmentBar = { fg = '#89b4fa', bold = true, default = true },
    JiraColumnHeader = { fg = '#9399b2', bold = true, default = true },
    JiraColumnHeaderActive = { fg = '#89b4fa', bold = true, default = true },
    JiraProgressBar = { fg = '#a6e3a1', default = true },
    JiraBarEmpty = { fg = '#45475a', default = true },
    JiraBranchTitle = { fg = '#b4befe', bold = true, default = true },
    JiraFieldLabel = { fg = '#9399b2', bold = true, default = true },
    JiraEpicKey = { fg = '#cba6f7', bold = true, default = true },
    JiraLabelTag = { fg = '#94e2d5', default = true },
    JiraTopLevel = { fg = '#cdd6f4', bold = true, default = true },
    JiraAssignee = { fg = '#89dceb', default = true },
    JiraAssigneeUnassigned = { fg = '#6c7086', default = true },
    JiraIconBug = { fg = '#f38ba8', default = true },
    JiraIconStory = { fg = '#a6e3a1', default = true },
    JiraIconTask = { fg = '#89b4fa', default = true },
    JiraIconSubTask = { fg = '#94e2d5', default = true },
    JiraIconTest = { fg = '#f9e2af', default = true },
    JiraIconDesign = { fg = '#cba6f7', default = true },
    JiraIconImp = { fg = '#fab387', default = true },
  }
  for name, def in pairs(defaults) do
    if vim.fn.hlexists(name) == 0 or vim.tbl_isempty(vim.api.nvim_get_hl(0, { name = name })) then
      vim.api.nvim_set_hl(0, name, def)
    end
  end
end

function M.get_status_hl(status_name)
  ensure_highlights()
  local ok_ui, bui = pcall(require, 'jira.board.ui')
  if ok_ui and bui and bui.get_status_hl then
    local ok_hl, hl = pcall(bui.get_status_hl, status_name)
    if ok_hl and hl then
      return hl
    end
  end
  if not status_name or status_name == '' then
    return 'Comment'
  end
  local hl_name = 'JiraPill_' .. status_name:gsub('%s+', '_'):gsub('[^%w_]', '')
  if fallback_status_hls[hl_name] then
    return hl_name
  end
  local upper = status_name:upper()
  local bg = '#89b4fa'
  if upper:find 'DONE' or upper:find 'CLOSED' or upper:find 'RESOLVED' then
    bg = '#a6e3a1'
  elseif upper:find 'PROGRESS' or upper:find 'WORKING' then
    bg = '#f9e2af'
  elseif upper:find 'REVIEW' or upper:find 'QA' or upper:find 'TEST' or upper:find 'CONFIRM' then
    bg = '#cba6f7'
  elseif upper:find 'BLOCK' or upper:find 'REJECT' or upper:find 'BUG' then
    bg = '#f38ba8'
  elseif upper:find 'TO DO' or upper:find 'TODO' or upper:find 'OPEN' or upper:find 'BACKLOG' then
    bg = '#89b4fa'
  else
    bg = '#94e2d5'
  end
  vim.api.nvim_set_hl(0, hl_name, { fg = '#1e1e2e', bg = bg, bold = true })
  fallback_status_hls[hl_name] = true
  return hl_name
end

local function non_nil(v)
  if v == vim.NIL or type(v) == 'userdata' then
    return nil
  end
  return v
end

local function trunc(str, max)
  str = tostring(str or '')
  if max <= 0 then
    return ''
  end
  if vim.fn.strdisplaywidth(str) <= max then
    return str
  end
  if max == 1 then
    return '…'
  end
  local n = vim.fn.strchars(str)
  local cut = math.min(n, max - 1)
  local out = vim.fn.strcharpart(str, 0, cut)
  while cut > 0 and vim.fn.strdisplaywidth(out) > max - 1 do
    cut = cut - 1
    out = vim.fn.strcharpart(str, 0, cut)
  end
  return out .. '…'
end

local function pad_right(str, width)
  local w = vim.fn.strdisplaywidth(str)
  return str .. (' '):rep(math.max(0, width - w))
end

local function pad_cell(str, width, align)
  local clipped = trunc(str, width)
  local pad = math.max(0, width - vim.fn.strdisplaywidth(clipped))
  if align == 'right' then
    return (' '):rep(pad) .. clipped
  end
  return clipped .. (' '):rep(pad)
end

function M.compute_widths(total_width)
  local gaps = (#COLUMNS - 1) * COL_GAP
  local fixed_sum = 0
  for _, col in ipairs(COLUMNS) do
    if col.width then
      fixed_sum = fixed_sum + col.width
    end
  end
  local flex_w = math.max(16, (total_width or 80) - gaps - fixed_sum)
  local widths = {}
  for i, col in ipairs(COLUMNS) do
    widths[i] = col.width or flex_w
  end
  return widths
end

local function is_done_status(status)
  local u = (status or ''):upper()
  return u:find 'DONE' ~= nil or u:find 'CLOSED' ~= nil or u:find 'RESOLVED' ~= nil or u:find 'FINISHED' ~= nil
end

local function status_rank(status)
  local u = (status or ''):upper()
  if u:find 'PROGRESS' or u:find 'WORKING' or u:find 'DEV' then
    return 1
  elseif u:find 'REVIEW' or u:find 'QA' or u:find 'TEST' or u:find 'CONFIRM' then
    return 2
  elseif u:find 'BLOCK' or u:find 'REJECT' or u:find 'BUG' then
    return 3
  elseif u:find 'TO DO' or u:find 'TODO' or u:find 'OPEN' or u:find 'BACKLOG' then
    return 4
  elseif is_done_status(status) then
    return 6
  end
  return 5
end

local function priority_rank(prio)
  local p = (prio or ''):lower()
  if p == 'highest' or p == 'critical' or p == 'blocker' then
    return 1
  elseif p == 'high' then
    return 2
  elseif p == 'medium' then
    return 3
  elseif p == 'low' then
    return 4
  elseif p == 'lowest' then
    return 5
  end
  return 99
end

local function priority_icon_and_label(prio)
  local p = (prio or ''):lower()
  if p == 'highest' or p == 'critical' or p == 'blocker' then
    return '󰄿', 'Highest'
  elseif p == 'high' then
    return '󰅃', 'High'
  elseif p == 'medium' then
    return '󰍴', 'Med'
  elseif p == 'low' then
    return '󰅀', 'Low'
  elseif p == 'lowest' then
    return '󰄼', 'Lowest'
  end
  return '', '-'
end

local function format_compact_age(days)
  if not days then
    return '-'
  end
  if days < 30 then
    return tostring(days) .. 'd'
  elseif days < 365 then
    return tostring(math.max(1, math.floor(days / 30))) .. 'm'
  end
  return tostring(math.max(1, math.floor(days / 365))) .. 'y'
end

function M.assignee_initials(name)
  local s = vim.trim(tostring(name or ''))
  if s == '' or s:lower() == 'unassigned' then
    return '--'
  end
  local words = {}
  for w in s:gmatch '[%a%d]+' do
    table.insert(words, w)
  end
  if #words >= 2 then
    return (words[1]:sub(1, 1) .. words[#words]:sub(1, 1)):upper()
  elseif #words == 1 then
    return words[1]:sub(1, 2):upper()
  end
  return '--'
end

local function render_progress_bar(done, total, max_width)
  local bar_width = math.max(1, math.min(total or 0, max_width or 12))
  local filled = 0
  if total and total > 0 then
    filled = math.min(bar_width, math.max(0, math.floor((done / total) * bar_width + 0.5)))
  end
  return ('━'):rep(filled), ('─'):rep(bar_width - filled)
end

local function days_since(iso)
  if type(iso) ~= 'string' or iso == '' then
    return nil
  end
  local y, m, d, H, Mn, S = iso:match '^(%d%d%d%d)%-(%d%d)%-(%d%d)T(%d%d):(%d%d):(%d%d)'
  if not y then
    return nil
  end
  local local_ts = os.time {
    year = tonumber(y),
    month = tonumber(m),
    day = tonumber(d),
    hour = tonumber(H),
    min = tonumber(Mn),
    sec = tonumber(S),
  }
  if not local_ts then
    return nil
  end
  local lsign, lh, lm = tostring(os.date('%z', local_ts)):match '^([+-])(%d%d)(%d%d)$'
  local local_off = lsign and ((lsign == '-' and -1 or 1) * (tonumber(lh) * 3600 + tonumber(lm) * 60)) or 0
  local tz_off = local_off
  if iso:match 'Z$' then
    tz_off = 0
  else
    local sign, oh, om = iso:match '([+-])(%d%d):?(%d%d)$'
    if sign then
      tz_off = (sign == '-' and -1 or 1) * (tonumber(oh) * 3600 + tonumber(om) * 60)
    end
  end
  local ts = local_ts + local_off - tz_off
  return math.max(0, math.floor((os.time() - ts) / 86400))
end

local function format_timestamp(iso)
  if type(iso) ~= 'string' or iso == '' then
    return ''
  end
  local d, t = iso:match '^(%d%d%d%d%-%d%d%-%d%d)T(%d%d:%d%d)'
  if d and t then
    return d .. ' ' .. t
  end
  return iso
end

local function issue_type_icon(t)
  t = t or ''
  if t == 'Bug' then
    return '', 'JiraIconBug'
  elseif t == 'Story' then
    return '', 'JiraIconStory'
  elseif t == 'Task' then
    return '', 'JiraIconTask'
  elseif t == 'Sub-task' or t == 'Subtask' then
    return '󰙅', 'JiraIconSubTask'
  elseif t == 'Sub-Test' or t == 'Sub Test Execution' then
    return '󰙨', 'JiraIconTest'
  elseif t == 'Sub Design' then
    return '󰟶', 'JiraIconDesign'
  elseif t == 'Sub-Imp' then
    return '', 'JiraIconImp'
  end
  return '●', 'JiraIconStory'
end

local function priority_hl(prio)
  local p = (prio or ''):lower()
  if p == 'highest' or p == 'critical' or p == 'blocker' then
    return 'DiagnosticError'
  elseif p == 'high' then
    return 'DiagnosticWarn'
  elseif p == 'medium' then
    return 'DiagnosticInfo'
  end
  return 'Comment'
end

local function get_request_auth()
  ensure_jira_loaded()
  return require('utils.jira-picker').get_request_auth()
end

-------------------------------------------------------------------------------
-- ADF <-> Markdown with Real Jira v3 @Mention Support
-------------------------------------------------------------------------------

local function preprocess_adf_mentions(node)
  if type(node) ~= 'table' then
    return node
  end
  if node.type == 'mention' then
    local label = (node.attrs and (node.attrs.text or node.attrs.displayName)) or '@user'
    if label:sub(1, 1) ~= '@' then
      label = '@' .. label
    end
    return {
      type = 'text',
      text = label,
      marks = { { type = 'strong' } },
    }
  end
  local out = {}
  for k, v in pairs(node) do
    if k == 'content' and type(v) == 'table' then
      local arr = {}
      for i, child in ipairs(v) do
        arr[i] = preprocess_adf_mentions(child)
      end
      out[k] = arr
    else
      out[k] = v
    end
  end
  return out
end

function M.adf_to_markdown(adf)
  if not adf or adf == vim.NIL then
    return ''
  end
  if type(adf) == 'string' then
    return adf
  end
  ensure_jira_loaded()
  local ok_u, util = pcall(require, 'jira.common.util')
  if not ok_u or not util or not util.adf_to_markdown then
    return ''
  end
  local normalized = preprocess_adf_mentions(adf)
  local ok, md = pcall(util.adf_to_markdown, normalized)
  return (ok and type(md) == 'string') and vim.trim(md) or ''
end

local function inject_adf_mentions(node, users)
  if type(node) ~= 'table' or not users or #users == 0 or type(node.content) ~= 'table' then
    return node
  end
  local sorted = vim.deepcopy(users)
  table.sort(sorted, function(a, b)
    return #(a.displayName or '') > #(b.displayName or '')
  end)

  local function split_text_node(child)
    local text = child.text or ''
    if not text:find('@', 1, true) then
      return { child }
    end
    local result = {}
    local pos = 1
    local len = #text
    while pos <= len do
      local at_idx = text:find('@', pos, true)
      if not at_idx then
        table.insert(result, vim.tbl_extend('force', {}, child, { text = text:sub(pos) }))
        break
      end
      local matched_user, match_end = nil, nil
      for _, u in ipairs(sorted) do
        local name = u.displayName
        if name and name ~= '' and u.accountId and u.accountId ~= '' then
          local candidate = '@' .. name
          local e = at_idx + #candidate - 1
          if text:sub(at_idx, e) == candidate then
            local next_ch = text:sub(e + 1, e + 1)
            if next_ch == '' or next_ch:match '[^%w_]' then
              matched_user = u
              match_end = e
              break
            end
          end
        end
      end
      if matched_user then
        if at_idx > pos then
          table.insert(result, vim.tbl_extend('force', {}, child, { text = text:sub(pos, at_idx - 1) }))
        end
        table.insert(result, {
          type = 'mention',
          attrs = {
            id = matched_user.accountId,
            text = '@' .. matched_user.displayName,
            accessLevel = '',
          },
        })
        pos = match_end + 1
      else
        local next_at = text:find('@', at_idx + 1, true)
        local slice_end = next_at and (next_at - 1) or len
        table.insert(result, vim.tbl_extend('force', {}, child, { text = text:sub(pos, slice_end) }))
        pos = slice_end + 1
      end
    end
    return result
  end

  local new_content = {}
  for _, child in ipairs(node.content) do
    if type(child) == 'table' and child.type == 'text' then
      for _, piece in ipairs(split_text_node(child)) do
        table.insert(new_content, piece)
      end
    else
      table.insert(new_content, inject_adf_mentions(child, users))
    end
  end
  node.content = new_content
  return node
end

function M.markdown_to_adf_with_mentions(md, project_key)
  ensure_jira_loaded()
  local ok_u, util = pcall(require, 'jira.common.util')
  local adf
  if ok_u and util and util.markdown_to_adf then
    adf = util.markdown_to_adf(md or '')
  else
    adf = {
      type = 'doc',
      version = 1,
      content = {
        { type = 'paragraph', content = { { type = 'text', text = md or '' } } },
      },
    }
  end
  return inject_adf_mentions(adf, M.get_users(project_key))
end

-------------------------------------------------------------------------------
-- Caches: Users, Transitions, Epics (Parents), Labels
-------------------------------------------------------------------------------

function M.get_users(project_key)
  local key = project_key or state.project_key or '__default__'
  return state.users_cache[key] or {}
end

local function get_jira_api_path()
  local ok_v, ver = pcall(require, 'jira.jira-api.version')
  if ok_v and ver and ver.get_api_path then
    return ver.get_api_path()
  end
  return '/rest/api/3'
end

function M.fetch_users(project_key, callback, force)
  local key = project_key or state.project_key
  if not key or key == '' then
    if callback then
      callback {}
    end
    return
  end
  if not force and state.users_cache[key] and #state.users_cache[key] > 0 then
    if callback then
      callback(state.users_cache[key])
    end
    return
  end
  if state.users_loading[key] then
    if callback then
      table.insert(state.users_loading[key], callback)
    end
    return
  end
  state.users_loading[key] = callback and { callback } or {}

  local finish = function(raw_list)
    local users = {}
    for _, u in ipairs(raw_list or {}) do
      local name = non_nil(u.displayName)
      local aid = non_nil(u.accountId) or non_nil(u.name)
      if name and name ~= '' and aid and aid ~= '' and u.active ~= false then
        table.insert(users, {
          accountId = aid,
          displayName = name,
          emailAddress = non_nil(u.emailAddress) or '',
        })
      end
    end
    table.sort(users, function(a, b)
      return a.displayName:lower() < b.displayName:lower()
    end)
    state.users_cache[key] = users
    local cbs = state.users_loading[key] or {}
    state.users_loading[key] = nil
    for _, cb in ipairs(cbs) do
      cb(users)
    end
  end

  local api = ensure_jira_loaded()
  if api and type(api.get_assignable_users) == 'function' then
    api.get_assignable_users(key, function(data, _)
      vim.schedule(function()
        finish(type(data) == 'table' and data or {})
      end)
    end)
    return
  end

  local auth_stdin, base, err = get_request_auth()
  if err then
    finish {}
    return
  end

  local url = base .. get_jira_api_path() .. '/user/assignable/search?project=' .. key .. '&maxResults=200'
  vim.system({
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-K', '-',
    url,
  }, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code == 0 and obj.stdout and obj.stdout ~= '' then
        local ok, data = pcall(vim.json.decode, obj.stdout)
        if ok and type(data) == 'table' and vim.islist(data) then
          finish(data)
          return
        end
      end
      finish {}
    end)
  end)
end

local function is_jira_v2()
  local ok_v, ver = pcall(require, 'jira.jira-api.version')
  if ok_v and ver and type(ver.is_v2) == 'function' then
    return ver.is_v2() == true
  end
  return false
end

function M.transition_status_name(t)
  if type(t) ~= 'table' then
    return nil
  end
  local to = non_nil(t.to)
  if type(to) == 'table' and non_nil(to.name) and to.name ~= '' then
    return to.name
  end
  return non_nil(t.name)
end

function M.find_transition(transitions, target_name)
  if type(target_name) ~= 'string' or target_name == '' then
    return nil
  end
  local needle = vim.trim(target_name):lower()
  for _, t in ipairs(transitions or {}) do
    local to_name = M.transition_status_name(t)
    if to_name and to_name:lower() == needle then
      return t
    end
  end
  for _, t in ipairs(transitions or {}) do
    local act_name = non_nil(t.name)
    if act_name and act_name:lower() == needle then
      return t
    end
  end
  return nil
end

function M.fetch_myself()
  if state.myself_name or state.myself_loading then
    return
  end
  local api = ensure_jira_loaded()
  if not (api and type(api.get_myself) == 'function') then
    return
  end
  state.myself_loading = true
  api.get_myself(function(me, err)
    vim.schedule(function()
      state.myself_loading = false
      if not err and type(me) == 'table' then
        local name = non_nil(me.displayName) or non_nil(me.name)
        if type(name) == 'string' and name ~= '' then
          state.myself_name = name
          refresh_picker_list()
        end
      end
    end)
  end)
end

function M.get_priorities()
  return state.priorities_cache or M.PRIORITIES
end

function M.fetch_priorities(callback, force)
  if not force and state.priorities_cache then
    if callback then
      callback(state.priorities_cache)
    end
    return
  end
  if state.priorities_loading then
    if callback then
      table.insert(state.priorities_loading, callback)
    end
    return
  end
  state.priorities_loading = callback and { callback } or {}

  local finish = function(names)
    local out = (type(names) == 'table' and #names > 0) and names or vim.deepcopy(M.PRIORITIES)
    state.priorities_cache = out
    local cbs = state.priorities_loading or {}
    state.priorities_loading = nil
    for _, cb in ipairs(cbs) do
      cb(out)
    end
  end

  local auth_stdin, base, err = get_request_auth()
  if err then
    finish(nil)
    return
  end

  vim.system({
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-K', '-',
    base .. get_jira_api_path() .. '/priority',
  }, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code == 0 and obj.stdout and obj.stdout ~= '' then
        local ok, data = pcall(vim.json.decode, obj.stdout)
        if ok and type(data) == 'table' and vim.islist(data) then
          local names = {}
          for _, p in ipairs(data) do
            if type(p) == 'table' and type(p.name) == 'string' and p.name ~= '' then
              table.insert(names, p.name)
            end
          end
          finish(names)
          return
        end
      end
      finish(nil)
    end)
  end)
end

function M.get_transitions(issue_key)
  if not issue_key then
    return {}
  end
  if require('utils.jira-local').is_local_key(issue_key) then
    local out = {}
    for _, s in ipairs(require('utils.jira-local').STATUSES) do
      table.insert(out, { id = s, name = s })
    end
    return out
  end
  return state.transitions_cache[issue_key] or {}
end

function M.fetch_transitions(issue_key, callback)
  if not issue_key or require('utils.jira-local').is_local_key(issue_key) then
    if callback then
      callback(M.get_transitions(issue_key))
    end
    return
  end
  if state.transitions_cache[issue_key] then
    if callback then
      callback(state.transitions_cache[issue_key])
    end
    return
  end
  local api = ensure_jira_loaded()
  if not api then
    if callback then
      callback {}
    end
    return
  end
  api.get_transitions(issue_key, function(transitions, err)
    vim.schedule(function()
      if not err and type(transitions) == 'table' then
        state.transitions_cache[issue_key] = transitions
      end
      if callback then
        callback(state.transitions_cache[issue_key] or {})
      end
    end)
  end)
end

local fetch_transitions = M.fetch_transitions

function M.get_epics(project_key)
  local key = project_key or state.project_key or '__default__'
  return state.epics_cache[key] or {}
end

function M.fetch_epics(project_key, callback, force)
  local key = project_key or state.project_key
  if not key or key == '' then
    if callback then
      callback {}
    end
    return
  end
  if not force and state.epics_cache[key] then
    if callback then
      callback(state.epics_cache[key])
    end
    return
  end
  if state.epics_loading[key] then
    if callback then
      table.insert(state.epics_loading[key], callback)
    end
    return
  end
  state.epics_loading[key] = callback and { callback } or {}
  local api = ensure_jira_loaded()
  if not api then
    local cbs = state.epics_loading[key]
    state.epics_loading[key] = nil
    for _, cb in ipairs(cbs) do
      cb {}
    end
    return
  end
  local jql = ('project = "%s" AND issuetype = Epic ORDER BY updated DESC'):format(key)
  api.search_issues(jql, nil, 100, { 'summary', 'status' }, function(res, _)
    vim.schedule(function()
      local epics = {}
      if res and type(res.issues) == 'table' then
        for _, raw in ipairs(res.issues) do
          local f = non_nil(raw.fields) or {}
          table.insert(epics, {
            key = raw.key,
            summary = non_nil(f.summary) or '',
          })
        end
      end
      state.epics_cache[key] = epics
      local cbs = state.epics_loading[key] or {}
      state.epics_loading[key] = nil
      for _, cb in ipairs(cbs) do
        cb(epics)
      end
    end)
  end, key)
end

function M.get_labels()
  return state.labels_cache or {}
end

function M.fetch_labels(callback, force)
  if not force and state.labels_cache then
    if callback then
      callback(state.labels_cache)
    end
    return
  end
  if state.labels_loading then
    if callback then
      table.insert(state.labels_loading, callback)
    end
    return
  end
  state.labels_loading = callback and { callback } or {}

  local finish = function(raw_values)
    local labels = {}
    for _, l in ipairs(raw_values or {}) do
      if type(l) == 'string' and l ~= '' then
        table.insert(labels, l)
      end
    end
    table.sort(labels)
    state.labels_cache = labels
    local cbs = state.labels_loading or {}
    state.labels_loading = nil
    for _, cb in ipairs(cbs) do
      cb(labels)
    end
  end

  local api = ensure_jira_loaded()
  if api and type(api.get_labels) == 'function' then
    api.get_labels(function(values, _)
      vim.schedule(function()
        finish(type(values) == 'table' and values or {})
      end)
    end)
    return
  end

  local auth_stdin, base, err = get_request_auth()
  if err then
    finish {}
    return
  end
  vim.system({
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-K', '-',
    base .. get_jira_api_path() .. '/label?maxResults=200',
  }, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code == 0 and obj.stdout and obj.stdout ~= '' then
        local ok, data = pcall(vim.json.decode, obj.stdout)
        if ok and type(data) == 'table' and type(data.values) == 'table' then
          finish(data.values)
          return
        end
      end
      finish {}
    end)
  end)
end

-------------------------------------------------------------------------------
-- Fetching Branches (My Tasks, Agile Board, Agile Backlog, Local Tasks, JQL)
-------------------------------------------------------------------------------

local function branch_cache_key(branch_id)
  if branch_id == 'local_tasks' then
    return 'local_tasks'
  end
  if branch_id == 'my_tasks' then
    return 'global:my_tasks'
  end
  if branch_id == 'jql' then
    return (state.project_key or '') .. ':jql:' .. (state.custom_jql or '')
  end
  return (state.project_key or '') .. ':' .. branch_id
end

local function normalize_search_issue(raw)
  local f = non_nil(raw.fields) or {}
  local status = non_nil(f.status)
  local parent = non_nil(f.parent)
  local priority = non_nil(f.priority)
  local assignee = non_nil(f.assignee)
  local issuetype = non_nil(f.issuetype)
  local labels = non_nil(f.labels)
  local proj = non_nil(f.project)
  local pkey = (type(proj) == 'table' and non_nil(proj.key))
    or (type(raw.key) == 'string' and raw.key:match '^([A-Z0-9_]+)%-')
    or nil
  local pname = (type(proj) == 'table' and non_nil(proj.name)) or nil
  return {
    key = raw.key,
    project_key = pkey,
    project_name = pname,
    summary = non_nil(f.summary) or '',
    status = (status and non_nil(status.name)) or 'Unknown',
    parent = (parent and non_nil(parent.key)) or nil,
    parent_summary = (parent and parent.fields and non_nil(parent.fields.summary)) or nil,
    priority = (priority and non_nil(priority.name)) or 'None',
    assignee = (assignee and (non_nil(assignee.displayName) or non_nil(assignee.name))) or 'Unassigned',
    time_spent = non_nil(f.timespent),
    time_estimate = non_nil(f.timeoriginalestimate),
    type = (issuetype and non_nil(issuetype.name)) or 'Task',
    created = non_nil(f.created),
    labels = type(labels) == 'table' and labels or {},
  }
end

local function build_tree(issues)
  local ok_u, util = pcall(require, 'jira.common.util')
  if ok_u and util and util.build_issue_tree then
    return util.build_issue_tree(issues or {})
  end
  local by_key = {}
  for _, iss in ipairs(issues or {}) do
    local node = vim.tbl_extend('force', {}, iss)
    node.children = {}
    by_key[node.key] = node
  end
  local roots = {}
  for _, iss in ipairs(issues or {}) do
    local node = by_key[iss.key]
    if node.parent and by_key[node.parent] then
      table.insert(by_key[node.parent].children, node)
    else
      table.insert(roots, node)
    end
  end
  return roots
end

local function picker_alive(p)
  return p ~= nil and not p.closed
end

local function get_list_metrics(picker)
  local lwin = picker and picker.list and picker.list.win and picker.list.win.win
  if not (lwin and vim.api.nvim_win_is_valid(lwin)) then
    return 80, 0
  end
  local win_w = vim.api.nvim_win_get_width(lwin)
  local info = vim.fn.getwininfo(lwin)[1]
  local textoff = (info and info.textoff) or 0
  return math.max(40, win_w - textoff - 2), textoff
end

function M.format_column_header(widths, sort_state, textoff)
  local parts = {}
  local gap = (' '):rep(COL_GAP)
  for i, col in ipairs(COLUMNS) do
    local is_active = sort_state and sort_state.id == col.id
    local label = col.label
    if is_active then
      label = label .. (sort_state.desc and '↓' or '↑')
    end
    local cell = pad_cell(label, widths[i], col.align):gsub('%%', '%%%%')
    local hl = is_active and '%#JiraColumnHeaderActive#' or '%#JiraColumnHeader#'
    table.insert(parts, hl .. cell .. '%#JiraColumnHeader#')
  end
  local lead = (' '):rep(math.max(0, textoff or 0))
  return ('%%#JiraColumnHeader#%s%s%%=%%*'):format(lead, table.concat(parts, gap))
end

local function update_list_winbar(picker)
  if not picker_alive(picker) then
    return
  end
  local lwin = picker.list and picker.list.win and picker.list.win.win
  if not (lwin and vim.api.nvim_win_is_valid(lwin)) then
    return
  end
  ensure_highlights()

  local wb
  if state.project_mode then
    wb = '%#JiraColumnHeader#  Project Key & Name%=%*'
  else
    local content_w, textoff = get_list_metrics(picker)
    local widths = M.compute_widths(content_w)
    wb = M.format_column_header(widths, state.sort, textoff)
  end
  vim.wo[lwin].winbar = wb
  if picker.list and picker.list.win and picker.list.win.opts and picker.list.win.opts.wo then
    picker.list.win.opts.wo.winbar = wb
  end
  if picker.opts and picker.opts.win and picker.opts.win.list then
    picker.opts.win.list.wo = picker.opts.win.list.wo or {}
    picker.opts.win.list.wo.winbar = wb
  end
end

local function open_help_popup()
  local pkey = state.project_key or 'Jira'
  local pname = state.project_name and (' (' .. state.project_name .. ')') or ''
  local glabel = GROUP_LABELS[state.group_by] or 'Epic'
  local scol = (state.sort and state.sort.id) or 'status'
  local sdir = (state.sort and state.sort.desc) and '↓' or '↑'

  local lines = {
    ('  %s%s · Block: %s · Sort: %s %s'):format(pkey, pname, glabel, scol, sdir),
    '',
    ' List',
    '   l / <CR>   Expand branch/block or focus preview',
    '   h          Collapse / climb / switch project',
    '   1 - 5      Sort by column (repeat to flip ↑/↓)',
    '   s          Sort menu',
    '   b / B      Block by menu / cycle (Epic, Status, Prio, Assignee)',
    '   / or i     Search tickets',
    '   J          Custom JQL branch',
    '   n / N / d  New local / New Jira issue / Delete local',
    '   o / gx     Open ticket in browser',
    '   p / r / q  Toggle preview / Refresh / Close',
    '',
    ' Preview',
    '   j / k      Next / previous section',
    '   i / <CR>   Edit section (<Esc> returns to sections)',
    '   E          Free-edit entire ticket buffer',
    '   :w / <C-s> Save edits to Jira',
    '   h / q      Back to list (q discards unsaved edits)',
    '',
    ' Press q or <Esc> to close',
  }

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  vim.bo[buf].bufhidden = 'wipe'

  local width = 0
  for _, l in ipairs(lines) do
    width = math.max(width, vim.fn.strdisplaywidth(l))
  end
  width = math.min(vim.o.columns - 6, width + 3)
  local height = math.min(vim.o.lines - 6, #lines)

  local win = vim.api.nvim_open_win(buf, true, {
    relative = 'editor',
    width = width,
    height = height,
    row = math.floor((vim.o.lines - height) / 2),
    col = math.floor((vim.o.columns - width) / 2),
    style = 'minimal',
    border = 'rounded',
    title = ' Jira Help ',
    title_pos = 'center',
    zindex = 60,
  })
  vim.wo[win].cursorline = false

  local close = function()
    if vim.api.nvim_win_is_valid(win) then
      vim.api.nvim_win_close(win, true)
    end
  end
  for _, k in ipairs { 'q', '<Esc>', '?' } do
    vim.keymap.set('n', k, close, { buffer = buf, silent = true, nowait = true })
  end
end

local function refresh_picker_list()
  local p = state.picker
  if not picker_alive(p) then
    return
  end
  update_list_winbar(p)
  p:find()
end

local function fetch_branch(branch_id, force)
  if branch_id == 'local_tasks' then
    state.items_by_branch['local_tasks'] = require('utils.jira-local').list_active()
    refresh_picker_list()
    return
  end

  local ckey = branch_cache_key(branch_id)
  if not force and state.items_by_branch[ckey] then
    refresh_picker_list()
    return
  end
  if state.loading[ckey] then
    return
  end
  state.loading[ckey] = true
  state.errors[ckey] = nil
  refresh_picker_list()

  local finish = function(issues, err)
    state.loading[ckey] = nil
    state.errors[ckey] = err
    if issues then
      state.items_by_branch[ckey] = issues
    end
    refresh_picker_list()
  end

  if branch_id == 'board' or branch_id == 'backlog' then
    require('utils.jira-picker').get_kanban_issues(branch_id, state.project_key, function(issues, err)
      finish(issues or {}, err)
    end)
    return
  end

  local api = ensure_jira_loaded()
  if not api then
    finish({}, 'jira.nvim not available')
    return
  end

  local jql = (branch_id == 'jql' and state.custom_jql)
    or 'assignee = currentUser() AND statusCategory != Done ORDER BY updated DESC'

  local fields = {
    'project',
    'summary',
    'status',
    'parent',
    'priority',
    'assignee',
    'timespent',
    'timeoriginalestimate',
    'issuetype',
    'created',
    'labels',
  }

  api.search_issues(jql, nil, 200, fields, function(result, err)
    vim.schedule(function()
      local issues = {}
      if result and type(result.issues) == 'table' then
        for _, raw in ipairs(result.issues) do
          table.insert(issues, normalize_search_issue(raw))
        end
      end
      if branch_id == 'my_tasks' then
        state.items_by_branch['local_tasks'] = require('utils.jira-local').list_active()
      end
      finish(issues, err)
    end)
  end, branch_id == 'my_tasks' and nil or state.project_key)
end

local function fetch_expanded_branches(force)
  for _, b in ipairs(BRANCHES) do
    if state.branch_expanded[b.id] then
      fetch_branch(b.id, force)
    end
  end
  if state.custom_jql and state.branch_expanded.jql then
    fetch_branch('jql', force)
  end
end

-------------------------------------------------------------------------------
-- Preview Renderer, Segment Map, Extmark Styling, & Parser
-------------------------------------------------------------------------------

function M.sort_comments_latest_first(comments)
  local copy = vim.deepcopy(comments or {})
  table.sort(copy, function(a, b)
    return tostring(a.created or '') > tostring(b.created or '')
  end)
  return copy
end

--- Render ticket preview Markdown and return `(lines, segments)`.
--- Every segment has `{ kind, row (0-indexed), end_row, label, author? }`.
function M.render_ticket_markdown(issue_node, detail)
  local lines = {}
  local segments = {}

  local key = issue_node.key or ''
  local summary = (detail and detail.summary) or issue_node.summary or ''
  local status = (detail and detail.status) or issue_node.status or 'Unknown'
  local priority = (detail and detail.priority) or issue_node.priority or 'None'
  local default_me = state.myself_name or 'Me'
  local assignee = issue_node.is_local and default_me or ((detail and detail.assignee) or issue_node.assignee or 'Unassigned')
  local itype = (detail and detail.type) or issue_node.type or 'Task'
  local created = (detail and detail.created) or issue_node.created
  local age = days_since(created)
  local age_str = age and (tostring(age) .. 'd') or '-'

  table.insert(lines, ('# %s'):format(summary))
  table.insert(segments, { kind = 'title', row = 0, end_row = 0, label = 'Title' })
  table.insert(lines, '')

  local function add_field(kind, label, prefix, value)
    table.insert(lines, prefix .. value)
    local r = #lines - 1
    table.insert(segments, { kind = kind, row = r, end_row = r, label = label })
  end

  add_field('status', 'Status', 'Status:   ', status)
  add_field('priority', 'Priority', 'Priority: ', priority)
  if not issue_node.is_local then
    add_field('assignee', 'Assignee', 'Assignee: ', assignee)
    local parent_key = (detail and detail.parent) or issue_node.parent
    local parent_sum = (detail and detail.parent_summary) or issue_node.parent_summary
    local parent_str = parent_key and (parent_sum and (parent_key .. ' · ' .. parent_sum) or parent_key) or 'None'
    add_field('parent', 'Parent', 'Parent:   ', parent_str)
    local labels = (detail and detail.labels) or issue_node.labels or {}
    local labels_str = (#labels > 0) and table.concat(labels, ', ') or 'None'
    add_field('labels', 'Labels', 'Labels:   ', labels_str)
    table.insert(lines, ('Info:     %s · %s · %s old'):format(key, itype, age_str))
  else
    table.insert(lines, ('Info:     %s · %s · %s · %s old'):format(key, itype, assignee, age_str))
  end
  table.insert(lines, '')
  table.insert(lines, '---')
  table.insert(lines, '')

  if not detail then
    table.insert(lines, '_Loading full ticket details & comments..._')
    return lines, segments
  end

  table.insert(lines, '## Description')
  local desc_start = #lines - 1
  table.insert(lines, '')
  local desc = vim.trim(detail.description or '')
  if desc ~= '' then
    for _, l in ipairs(vim.split(desc, '\n', { plain = true })) do
      table.insert(lines, l)
    end
  else
    table.insert(lines, '')
  end
  local desc_end = #lines - 1
  table.insert(segments, { kind = 'description', row = desc_start, end_row = desc_end, label = 'Description' })

  local comments = M.sort_comments_latest_first(detail.comments)
  table.insert(lines, '')
  table.insert(lines, ('## Comments (%d)'):format(#comments))
  table.insert(lines, '')
  local new_comment_row = #lines - 1
  table.insert(segments, { kind = 'new_comment', row = new_comment_row, end_row = new_comment_row, label = 'New Comment' })

  if #comments > 0 then
    table.insert(lines, '')
    for i, c in ipairs(comments) do
      local author = c.author or 'Unknown'
      local ts = c.created and format_timestamp(c.created) or ''
      table.insert(lines, ('### %s%s'):format(author, ts ~= '' and (' · `' .. ts .. '`') or ''))
      local c_start = #lines - 1
      table.insert(lines, '')
      local body = vim.trim(c.body or '')
      if body == '' then
        table.insert(lines, '_Empty comment._')
      else
        for _, l in ipairs(vim.split(body, '\n', { plain = true })) do
          table.insert(lines, l)
        end
      end
      local c_end = #lines - 1
      table.insert(segments, { kind = 'comment', row = c_start, end_row = c_end, label = 'Reply to ' .. author, author = author })
      if i < #comments then
        table.insert(lines, '')
        table.insert(lines, '---')
        table.insert(lines, '')
      end
    end
  end

  return lines, segments
end

function M.parse_ticket_markdown(lines)
  local parsed = {}
  local desc_idx, comments_idx = nil, nil

  for i, line in ipairs(lines or {}) do
    if i == 1 then
      local s = line:match '^#%s+[%w%-]+%s+—%s*(.*)$' or line:match '^#%s+(.*)$'
      if s then
        parsed.summary = vim.trim(s)
      end
    elseif not desc_idx and not comments_idx then
      local st = line:match '^Status:%s*(.*)$'
      if st then
        parsed.status = vim.trim(st)
      end
      local pr = line:match '^Priority:%s*(.*)$'
      if pr then
        parsed.priority = vim.trim(pr)
      end
      local as = line:match '^Assignee:%s*(.*)$'
      if as then
        parsed.assignee = vim.trim(as)
      end
      local pa = line:match '^Parent:%s*(.*)$'
      if pa then
        local trimmed = vim.trim(pa)
        if trimmed == '' or trimmed:lower() == 'none' then
          parsed.parent = ''
        else
          parsed.parent = trimmed:match '^([%w]+%-%d+)' or trimmed
        end
      end
      local lb = line:match '^Labels:%s*(.*)$'
      if lb then
        local trimmed = vim.trim(lb)
        local list = {}
        if trimmed ~= '' and trimmed:lower() ~= 'none' then
          for part in trimmed:gmatch '[^,]+' do
            local tag = vim.trim(part)
            if tag ~= '' then
              table.insert(list, tag)
            end
          end
        end
        parsed.labels = list
      end
    end

    if not desc_idx and line:match '^##%s+Description%s*$' then
      desc_idx = i
    elseif not comments_idx and line:match '^##%s+Comments' then
      comments_idx = i
    end
  end

  if desc_idx then
    local end_idx = comments_idx and (comments_idx - 1) or #lines
    local dlines = {}
    for i = desc_idx + 1, end_idx do
      table.insert(dlines, lines[i])
    end
    parsed.description = vim.trim(table.concat(dlines, '\n'))
  end

  if comments_idx then
    local clines = {}
    for i = comments_idx + 1, #lines do
      if lines[i]:match '^###%s+' then
        break
      end
      table.insert(clines, lines[i])
    end
    parsed.new_comment = vim.trim(table.concat(clines, '\n'))
  end

  return parsed
end

--- Recompute ordered segment bounds from live (possibly edited) preview buffer lines.
function M.compute_segments_from_lines(lines)
  local segments = {}
  local desc_idx, comments_idx = nil, nil
  local comment_headers = {}

  for i, line in ipairs(lines or {}) do
    local row = i - 1
    if i == 1 and line:match '^#%s+' then
      table.insert(segments, { kind = 'title', row = row, end_row = row, label = 'Title' })
    elseif not desc_idx and not comments_idx then
      if line:match '^Status:' then
        table.insert(segments, { kind = 'status', row = row, end_row = row, label = 'Status' })
      elseif line:match '^Priority:' then
        table.insert(segments, { kind = 'priority', row = row, end_row = row, label = 'Priority' })
      elseif line:match '^Assignee:' then
        table.insert(segments, { kind = 'assignee', row = row, end_row = row, label = 'Assignee' })
      elseif line:match '^Parent:' then
        table.insert(segments, { kind = 'parent', row = row, end_row = row, label = 'Parent' })
      elseif line:match '^Labels:' then
        table.insert(segments, { kind = 'labels', row = row, end_row = row, label = 'Labels' })
      end
    end

    if not desc_idx and line:match '^##%s+Description%s*$' then
      desc_idx = i
    elseif not comments_idx and line:match '^##%s+Comments' then
      comments_idx = i
    elseif comments_idx and line:match '^###%s+' then
      local author = vim.trim((line:match '^###%s+(.-)%s+·' or line:match '^###%s+(.*)$' or 'user'))
      table.insert(comment_headers, { idx = i, author = author })
    end
  end

  if desc_idx then
    local end_idx = comments_idx and (comments_idx - 1) or #lines
    while end_idx > desc_idx + 1 and vim.trim(lines[end_idx] or '') == '' do
      end_idx = end_idx - 1
    end
    table.insert(segments, { kind = 'description', row = desc_idx - 1, end_row = math.max(desc_idx, end_idx) - 1, label = 'Description' })
  end

  if comments_idx then
    local first_c = comment_headers[1] and comment_headers[1].idx or (#lines + 1)
    local nc_start = math.min(comments_idx + 1, #lines)
    local nc_end = math.max(nc_start, first_c - 1)
    while nc_end > nc_start and vim.trim(lines[nc_end] or '') == '' do
      nc_end = nc_end - 1
    end
    table.insert(segments, { kind = 'new_comment', row = nc_start - 1, end_row = nc_end - 1, label = 'New Comment' })

    for ci, ch in ipairs(comment_headers) do
      local next_c = comment_headers[ci + 1] and (comment_headers[ci + 1].idx - 1) or #lines
      table.insert(segments, {
        kind = 'comment',
        row = ch.idx - 1,
        end_row = math.max(ch.idx - 1, next_c - 1),
        label = 'Reply to ' .. ch.author,
        author = ch.author,
      })
    end
  end

  return segments
end

local function update_comment_hint(buf, hint_row)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, comment_hint_ns, 0, -1)
  if not hint_row or hint_row >= vim.api.nvim_buf_line_count(buf) then
    return
  end
  local line = vim.api.nvim_buf_get_lines(buf, hint_row, hint_row + 1, false)[1] or ''
  if vim.trim(line) == '' then
    pcall(vim.api.nvim_buf_set_extmark, buf, comment_hint_ns, hint_row, 0, {
      virt_text = { { '󰍡 Press i to write a new comment (type @ to mention)...', 'Comment' } },
      virt_text_pos = 'overlay',
      hl_mode = 'combine',
    })
  end
end

local function apply_preview_styling(buf, segments, is_editing)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  ensure_highlights()
  vim.api.nvim_buf_clear_namespace(buf, preview_style_ns, 0, -1)
  if is_editing then
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local field_icons = {
    Status = { '󱦟 ', 'DiagnosticInfo' },
    Priority = { '󰈸 ', 'DiagnosticWarn' },
    Assignee = { ' ', 'JiraAssignee' },
    Parent = { '󰌗 ', 'JiraEpicKey' },
    Labels = { ' ', 'JiraLabelTag' },
    Info = { '󰔠 ', 'Comment' },
  }

  for i, line in ipairs(lines) do
    local row = i - 1
    local field, rest = line:match '^([A-Z][a-z]+):(%s*.*)$'
    if field and field_icons[field] then
      local icon_def = field_icons[field]
      -- Inline icon before the field label (does not mutate buffer text!)
      pcall(vim.api.nvim_buf_set_extmark, buf, preview_style_ns, row, 0, {
        virt_text = { icon_def },
        virt_text_pos = 'inline',
      })
      -- Muted label highlight
      pcall(vim.api.nvim_buf_set_extmark, buf, preview_style_ns, row, 0, {
        end_col = #field + 1,
        hl_group = 'JiraFieldLabel',
      })
      local val_start = line:find('%S', #field + 2)
      if val_start then
        local val = line:sub(val_start)
        local hl = 'Normal'
        if field == 'Status' then
          hl = M.get_status_hl(vim.trim(val))
          pcall(vim.api.nvim_buf_set_extmark, buf, preview_style_ns, row, val_start - 1, {
            virt_text = { { ' ', hl } },
            virt_text_pos = 'inline',
          })
          pcall(vim.api.nvim_buf_set_extmark, buf, preview_style_ns, row, #line, {
            virt_text = { { ' ', hl } },
            virt_text_pos = 'inline',
          })
        elseif field == 'Priority' then
          hl = priority_hl(vim.trim(val))
        elseif field == 'Assignee' then
          hl = vim.trim(val) == 'Unassigned' and 'JiraAssigneeUnassigned' or 'JiraAssignee'
        elseif field == 'Parent' then
          hl = vim.trim(val) == 'None' and 'Comment' or 'JiraEpicKey'
        elseif field == 'Labels' then
          hl = vim.trim(val) == 'None' and 'Comment' or 'JiraLabelTag'
        elseif field == 'Info' then
          hl = 'Comment'
        end
        pcall(vim.api.nvim_buf_set_extmark, buf, preview_style_ns, row, val_start - 1, {
          end_col = #line,
          hl_group = hl,
        })
      end
    end
  end

  local hint_row = nil
  for _, seg in ipairs(segments or {}) do
    if seg.kind == 'new_comment' then
      hint_row = seg.row
      break
    end
  end
  update_comment_hint(buf, hint_row)
end

local function update_active_segment_bar(buf, win, segments, seg_idx)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  vim.api.nvim_buf_clear_namespace(buf, segment_bar_ns, 0, -1)
  local seg = segments and segments[seg_idx]
  if not seg then
    return
  end
  local line_count = vim.api.nvim_buf_line_count(buf)
  local row = math.max(0, math.min(seg.row, line_count - 1))
  pcall(vim.api.nvim_buf_set_extmark, buf, segment_bar_ns, row, 0, {
    sign_text = '▎',
    sign_hl_group = 'JiraSegmentBar',
    priority = 120,
  })
  if win and vim.api.nvim_win_is_valid(win) then
    pcall(vim.api.nvim_win_set_cursor, win, { row + 1, 0 })
  end
end

local function fetch_ticket_detail(item, on_ready)
  local key = item.key
  if not key then
    return
  end

  if item.is_local then
    local t = require('utils.jira-local').get(key)
    if not t then
      return
    end
    local comments = {}
    for _, c in ipairs(t.comments or {}) do
      table.insert(comments, {
        id = c.id,
        author = c.author or 'Me',
        created = c.created,
        body = c.body or '',
      })
    end
    local detail = {
      key = t.key,
      summary = t.summary,
      status = t.status,
      priority = t.priority,
      assignee = state.myself_name or 'Me',
      type = t.type,
      created = t.created,
      description = t.description or '',
      comments = M.sort_comments_latest_first(comments),
    }
    state.detail_cache[key] = detail
    if on_ready then
      on_ready(detail)
    end
    return
  end

  if state.detail_cache[key] then
    fetch_transitions(key)
    if on_ready then
      on_ready(state.detail_cache[key])
    end
    return
  end

  if state.detail_loading[key] then
    if on_ready then
      table.insert(state.detail_loading[key], on_ready)
    end
    return
  end
  state.detail_loading[key] = on_ready and { on_ready } or {}

  local api = ensure_jira_loaded()
  if not api then
    state.detail_loading[key] = nil
    return
  end

  fetch_transitions(key)

  api.get_issue(key, function(raw_issue, err)
    if err or not raw_issue then
      vim.schedule(function()
        local cbs = state.detail_loading[key] or {}
        state.detail_loading[key] = nil
        local fallback = {
          description = '_Failed to load issue: ' .. tostring(err) .. '_',
          comments = {},
        }
        for _, cb in ipairs(cbs) do
          cb(fallback)
        end
      end)
      return
    end

    api.get_comments(key, function(raw_comments, _)
      vim.schedule(function()
        local f = non_nil(raw_issue.fields) or {}
        local status = non_nil(f.status)
        local priority = non_nil(f.priority)
        local assignee = non_nil(f.assignee)
        local issuetype = non_nil(f.issuetype)
        local parent = non_nil(f.parent)
        local labels = non_nil(f.labels)

        local comments = {}
        for _, c in ipairs(raw_comments or {}) do
          local auth = non_nil(c.author)
          table.insert(comments, {
            id = c.id,
            author = (auth and (non_nil(auth.displayName) or non_nil(auth.name))) or 'Unknown',
            created = non_nil(c.created),
            body = M.adf_to_markdown(c.body),
          })
        end

        local detail = {
          key = key,
          summary = non_nil(f.summary) or item.summary,
          status = (status and non_nil(status.name)) or item.status,
          priority = (priority and non_nil(priority.name)) or item.priority,
          assignee = (assignee and (non_nil(assignee.displayName) or non_nil(assignee.name))) or item.assignee,
          parent = (parent and non_nil(parent.key)) or item.parent,
          parent_summary = (parent and parent.fields and non_nil(parent.fields.summary)) or item.parent_summary,
          labels = type(labels) == 'table' and labels or (item.labels or {}),
          type = (issuetype and non_nil(issuetype.name)) or item.type,
          created = non_nil(f.created) or item.created,
          description = M.adf_to_markdown(f.description),
          comments = M.sort_comments_latest_first(comments),
        }
        state.detail_cache[key] = detail
        local cbs = state.detail_loading[key] or {}
        state.detail_loading[key] = nil
        for _, cb in ipairs(cbs) do
          cb(detail)
        end
      end)
    end)
  end)
end

local function write_preview_markdown(buf, win, lines, segments, is_editing)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local was_mod = vim.bo[buf].modifiable
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
  vim.bo[buf].modifiable = was_mod
  vim.bo[buf].filetype = 'markdown'
  -- Remove mkdnflow's buffer-local Insert <CR> so blink.cmp owns <CR> in Jira preview buffers
  pcall(vim.api.nvim_buf_del_keymap, buf, 'i', '<CR>')
  if win and vim.api.nvim_win_is_valid(win) then
    vim.wo[win].number = false
    vim.wo[win].relativenumber = false
    vim.wo[win].statuscolumn = ''
    vim.wo[win].foldcolumn = '0'
    vim.wo[win].cursorline = false
    vim.wo[win].fillchars = 'eob: '
    vim.wo[win].winbar = ''
    vim.wo[win].wrap = true
    vim.wo[win].linebreak = true
    vim.wo[win].breakindent = true
    vim.wo[win].conceallevel = 2
    vim.wo[win].spell = false
    vim.wo[win].signcolumn = 'yes:1'
  end
  apply_preview_styling(buf, segments, is_editing)
  local ok_rm, rm = pcall(require, 'render-markdown')
  if ok_rm and rm then
    if rm.enable then
      pcall(rm.enable)
    end
    pcall(function()
      require('render-markdown.core.ui').update(buf, win, 'JiraPreview', true)
    end)
  end
end

-------------------------------------------------------------------------------
-- 2-State Preview Controller (BROWSE <-> EDIT) + `:w` Diff-Save
-------------------------------------------------------------------------------

local function invalidate_and_refresh(key, refresh_list)
  if key then
    state.detail_cache[key] = nil
    state.transitions_cache[key] = nil
  end
  if refresh_list then
    for _, b in ipairs(BRANCHES) do
      state.items_by_branch[branch_cache_key(b.id)] = nil
    end
    fetch_expanded_branches(true)
  elseif picker_alive(state.picker) then
    state.picker:show_preview()
  end
end

local function trigger_blink_show()
  vim.defer_fn(function()
    if vim.fn.mode():sub(1, 1) ~= 'i' then
      return
    end
    local ok_b, blink = pcall(require, 'blink.cmp')
    if not ok_b then
      pcall(function()
        require('lazy').load { plugins = { 'blink.cmp' } }
      end)
      ok_b, blink = pcall(require, 'blink.cmp')
    end
    if ok_b and blink and blink.show then
      pcall(blink.show, { providers = { 'jira_mentions' } })
    end
  end, 50)
end

local enter_preview_browse

local function normalize_desc(str)
  local s = tostring(str or ''):gsub('\r\n', '\n')
  local lines = vim.split(s, '\n', { plain = true })
  for i, l in ipairs(lines) do
    lines[i] = l:gsub('%s+$', '')
  end
  return vim.trim(table.concat(lines, '\n'))
end

local function patch_cached_issue(issue_key, updates)
  if not issue_key or not updates then
    return
  end
  for _, list in pairs(state.items_by_branch) do
    for _, iss in ipairs(list or {}) do
      if iss.key == issue_key then
        for k, v in pairs(updates) do
          iss[k] = v
        end
      end
    end
  end
end

local function save_preview_buffer(buf, picker, item)
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  local ed = vim.b[buf].jira_editor
  if not ed or not ed.key or not ed.snapshot then
    return
  end

  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local parsed = M.parse_ticket_markdown(lines)
  local snap = ed.snapshot
  local key = ed.key

  local changed_summary = parsed.summary and parsed.summary ~= '' and parsed.summary ~= vim.trim(snap.summary or '')
  local changed_status = parsed.status and parsed.status ~= '' and parsed.status ~= vim.trim(snap.status or '')
  local changed_priority = parsed.priority and parsed.priority ~= '' and parsed.priority ~= vim.trim(snap.priority or '')
  local changed_assignee = (not ed.is_local) and parsed.assignee and parsed.assignee ~= '' and parsed.assignee ~= vim.trim(snap.assignee or '')
  local changed_parent = (not ed.is_local) and parsed.parent ~= nil and parsed.parent ~= (snap.parent or '')
  local changed_labels = (not ed.is_local) and parsed.labels ~= nil and not vim.deep_equal(parsed.labels, snap.labels or {})
  local changed_desc = parsed.description ~= nil and normalize_desc(parsed.description) ~= normalize_desc(snap.description)
  local has_new_comment = parsed.new_comment and parsed.new_comment ~= ''

  if not (changed_summary or changed_status or changed_priority or changed_assignee or changed_parent or changed_labels or changed_desc or has_new_comment) then
    vim.bo[buf].modified = false
    vim.notify('No changes to save for ' .. key, vim.log.levels.INFO, { title = 'Jira' })
    enter_preview_browse(picker, item, state.detail_cache[key], ed.seg_idx)
    return
  end

  vim.bo[buf].modified = false

  if ed.is_local then
    local jlocal = require 'utils.jira-local'
    local patch = {}
    local tags = {}
    if changed_summary then
      patch.summary = parsed.summary
      table.insert(tags, 'title')
    end
    if changed_status then
      patch.status = parsed.status
      table.insert(tags, 'status')
    end
    if changed_priority then
      patch.priority = parsed.priority
      table.insert(tags, 'priority')
    end
    if changed_desc then
      patch.description = parsed.description
      table.insert(tags, 'description')
    end
    if next(patch) ~= nil then
      jlocal.update(key, patch)
    end
    if has_new_comment then
      jlocal.add_comment(key, parsed.new_comment)
      table.insert(tags, '+comment')
    end
    vim.notify(('Saved %s (%s)'):format(key, table.concat(tags, ', ')), vim.log.levels.INFO, { title = 'Jira' })
    invalidate_and_refresh(key, changed_summary or changed_status or changed_priority)
    fetch_ticket_detail(item, function(fresh)
      if picker_alive(picker) then
        enter_preview_browse(picker, item, fresh, ed.seg_idx)
      end
    end)
    return
  end

  local api = ensure_jira_loaded()
  if not api then
    return
  end

  local function execute_save()
    local v2 = is_jira_v2()
    local ops, tags = {}, {}
    local update_fields = {}
    local optimistic = {}

    if changed_summary then
      update_fields.summary = parsed.summary
      optimistic.summary = parsed.summary
      table.insert(tags, 'title')
    end
    if changed_priority then
      update_fields.priority = { name = parsed.priority }
      optimistic.priority = parsed.priority
      table.insert(tags, 'priority')
    end
    if changed_parent then
      update_fields.parent = parsed.parent ~= '' and { key = parsed.parent } or vim.NIL
      optimistic.parent = parsed.parent ~= '' and parsed.parent or nil
      table.insert(tags, 'parent')
    end
    if changed_labels then
      update_fields.labels = parsed.labels
      optimistic.labels = parsed.labels
      table.insert(tags, 'labels')
    end
    if changed_desc then
      update_fields.description = v2 and parsed.description or M.markdown_to_adf_with_mentions(parsed.description, ed.project_key)
      table.insert(tags, 'description')
    end
    if next(update_fields) ~= nil then
      table.insert(ops, function(done)
        api.update_issue(key, update_fields, function(_, err)
          done(err)
        end)
      end)
    end

    if changed_status then
      local tr = M.find_transition(M.get_transitions(key), parsed.status)
      if not tr then
        vim.notify('Unknown status "' .. parsed.status .. '" for ' .. key, vim.log.levels.WARN, { title = 'Jira' })
      else
        optimistic.status = M.transition_status_name(tr) or parsed.status
        table.insert(tags, 'status')
        table.insert(ops, function(done)
          api.transition_issue(key, tr.id, function(_, err)
            done(err)
          end)
        end)
      end
    end

    if changed_assignee then
      local payload = nil
      if parsed.assignee:lower() == 'unassigned' then
        payload = v2 and { name = vim.NIL } or { accountId = vim.NIL }
        optimistic.assignee = 'Unassigned'
      else
        for _, u in ipairs(M.get_users(ed.project_key)) do
          if u.displayName and u.displayName:lower() == parsed.assignee:lower() then
            payload = v2 and (u.name or u.key or u.accountId) or u.accountId
            optimistic.assignee = u.displayName
            break
          end
        end
      end
      if not payload then
        vim.notify('Unknown assignee "' .. parsed.assignee .. '"', vim.log.levels.WARN, { title = 'Jira' })
      else
        table.insert(tags, 'assignee')
        table.insert(ops, function(done)
          api.assign_issue(key, payload, function(_, err)
            done(err)
          end)
        end)
      end
    end

    if has_new_comment then
      table.insert(tags, '+comment')
      local body = v2 and parsed.new_comment or M.markdown_to_adf_with_mentions(parsed.new_comment, ed.project_key)
      table.insert(ops, function(done)
        api.add_comment(key, body, function(_, err)
          done(err)
        end)
      end)
    end

    if #ops == 0 then
      enter_preview_browse(picker, item, state.detail_cache[key], ed.seg_idx)
      return
    end

    local remaining = #ops
    local errs = {}
    local needs_list_refresh = changed_summary or changed_status or changed_priority or changed_assignee or changed_parent

    for _, op in ipairs(ops) do
      op(function(err)
        vim.schedule(function()
          if err then
            table.insert(errs, tostring(err))
          end
          remaining = remaining - 1
          if remaining == 0 then
            if #errs > 0 then
              vim.notify('Jira save error: ' .. table.concat(errs, '; '), vim.log.levels.ERROR, { title = 'Jira' })
            else
              vim.notify(('Saved %s (%s)'):format(key, table.concat(tags, ', ')), vim.log.levels.INFO, { title = 'Jira' })
              for k, v in pairs(optimistic) do
                item[k] = v
              end
              patch_cached_issue(key, optimistic)
            end
            state.in_preview_edit = false
            state.editing_buf = nil
            invalidate_and_refresh(key, needs_list_refresh)
            fetch_ticket_detail(item, function(fresh)
              if picker_alive(picker) then
                enter_preview_browse(picker, item, fresh, ed.seg_idx)
              end
            end)
          end
        end)
      end)
    end
  end

  local need_transitions = changed_status and #M.get_transitions(key) == 0
  local need_users = changed_assignee and parsed.assignee:lower() ~= 'unassigned' and #M.get_users(ed.project_key) == 0
  local pending_pre = (need_transitions and 1 or 0) + (need_users and 1 or 0)
  if pending_pre == 0 then
    execute_save()
    return
  end

  local on_pre_done = function()
    pending_pre = pending_pre - 1
    if pending_pre == 0 then
      execute_save()
    end
  end
  if need_transitions then
    M.fetch_transitions(key, on_pre_done)
  end
  if need_users then
    M.fetch_users(ed.project_key, on_pre_done)
  end
end

local function is_preview_dirty(buf, ed)
  if not (buf and vim.api.nvim_buf_is_valid(buf) and ed and ed.snapshot) then
    return false
  end
  local parsed = M.parse_ticket_markdown(vim.api.nvim_buf_get_lines(buf, 0, -1, false))
  local snap = ed.snapshot
  if parsed.summary and parsed.summary ~= '' and parsed.summary ~= vim.trim(snap.summary or '') then
    return true
  end
  if parsed.status and parsed.status ~= '' and parsed.status ~= vim.trim(snap.status or '') then
    return true
  end
  if parsed.priority and parsed.priority ~= '' and parsed.priority ~= vim.trim(snap.priority or '') then
    return true
  end
  if (not ed.is_local) and parsed.assignee and parsed.assignee ~= '' and parsed.assignee ~= vim.trim(snap.assignee or '') then
    return true
  end
  if (not ed.is_local) and parsed.parent ~= nil and parsed.parent ~= (snap.parent or '') then
    return true
  end
  if (not ed.is_local) and parsed.labels ~= nil and not vim.deep_equal(parsed.labels, snap.labels or {}) then
    return true
  end
  if parsed.description ~= nil and normalize_desc(parsed.description) ~= normalize_desc(snap.description) then
    return true
  end
  if parsed.new_comment and parsed.new_comment ~= '' then
    return true
  end
  return false
end

local function enter_preview_edit(picker, item, detail, segments, seg_idx, free_mode)
  local pwin = picker.preview and picker.preview.win
  local buf = pwin and pwin.buf
  local win = pwin and pwin.win
  if not (buf and vim.api.nvim_buf_is_valid(buf) and win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  local seg = segments and segments[seg_idx]
  if not seg then
    return
  end

  -- Clear BROWSE-only keymaps and mkdnflow's Insert <CR> so blink.cmp + Vim editing work cleanly
  for _, lhs in ipairs { 'j', 'k', 'i', '<CR>', 'E', 'h', 'q', '?' } do
    pcall(vim.api.nvim_buf_del_keymap, buf, 'n', lhs)
  end
  pcall(vim.api.nvim_buf_del_keymap, buf, 'i', '<CR>')

  vim.bo[buf].buftype = 'acwrite'
  vim.bo[buf].modifiable = true
  state.editing_buf = buf
  state.in_preview_edit = true
  pcall(vim.api.nvim_buf_set_name, buf, ('jira-preview://%s'):format(item.key))
  vim.api.nvim_buf_clear_namespace(buf, preview_style_ns, 0, -1)
  vim.api.nvim_buf_clear_namespace(buf, segment_bar_ns, 0, -1)

  local hint_row = nil
  for _, s in ipairs(segments) do
    if s.kind == 'new_comment' then
      hint_row = s.row
      break
    end
  end

  local ticket_proj = (not item.is_local)
    and (item.project_key or (type(item.key) == 'string' and item.key:match '^([A-Z0-9_]+)%-') or state.project_key)
    or state.project_key
  local ed = vim.b[buf].jira_editor
  if not ed or ed.key ~= item.key then
    ed = {
      key = item.key,
      is_local = item.is_local == true,
      project_key = ticket_proj,
      snapshot = {
        summary = detail.summary or item.summary or '',
        status = detail.status or item.status or '',
        priority = detail.priority or item.priority or '',
        assignee = detail.assignee or item.assignee or '',
        parent = detail.parent or item.parent or '',
        labels = vim.deepcopy(detail.labels or item.labels or {}),
        description = detail.description or '',
      },
    }
  end
  ed.project_key = ticket_proj
  ed.seg_idx = seg_idx
  ed.hint_row = hint_row
  vim.b[buf].jira_editor = ed
  vim.b[buf].jira_project = ticket_proj
  if not item.is_local and ticket_proj then
    M.fetch_users(ticket_proj)
    M.fetch_epics(ticket_proj)
  end

  vim.wo[win].winbar = ''

  local group = vim.api.nvim_create_augroup('UserJiraPreviewEdit_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group,
    buffer = buf,
    callback = function()
      save_preview_buffer(buf, picker, item)
    end,
  })
  vim.api.nvim_create_autocmd({ 'TextChanged', 'TextChangedI' }, {
    group = group,
    buffer = buf,
    callback = function()
      local cur_ed = vim.b[buf].jira_editor
      if cur_ed and cur_ed.hint_row then
        update_comment_hint(buf, cur_ed.hint_row)
      end
    end,
  })

  vim.keymap.set('n', '<C-s>', function()
    save_preview_buffer(buf, picker, item)
  end, { buffer = buf, silent = true, nowait = true, desc = 'Save Jira Edits' })
  vim.keymap.set('n', 'q', function()
    pcall(vim.cmd, 'stopinsert')
    enter_preview_browse(picker, item, detail, seg_idx, free_mode == true)
  end, { buffer = buf, silent = true, nowait = true, desc = 'Back to Segment Navigation' })

  vim.api.nvim_set_current_win(win)

  if free_mode then
    pcall(vim.api.nvim_win_set_cursor, win, { seg.row + 1, 0 })
    return
  end

  local line_text = vim.api.nvim_buf_get_lines(buf, seg.row, seg.row + 1, false)[1] or ''
  local restore_on_empty = nil

  local bind_meta_cr = function()
    vim.keymap.set('i', '<CR>', function()
      local ok_b, blink = pcall(require, 'blink.cmp')
      if ok_b and blink and blink.is_visible and blink.is_visible() then
        blink.select_and_accept {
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
    end, { buffer = buf, silent = true, nowait = true, desc = 'Accept Jira Field & Exit Insert' })
  end

  if seg.kind == 'title' then
    vim.api.nvim_win_set_cursor(win, { seg.row + 1, #line_text })
    vim.cmd 'startinsert!'
  elseif seg.kind == 'status' or seg.kind == 'priority' or seg.kind == 'assignee' or seg.kind == 'parent' then
    local prefix = line_text:match '^([A-Z][a-z]+:%s+)' or (seg.label .. ': ')
    restore_on_empty = { row = seg.row, prev = line_text, prefix = prefix }
    vim.api.nvim_buf_set_lines(buf, seg.row, seg.row + 1, false, { prefix })
    vim.api.nvim_win_set_cursor(win, { seg.row + 1, #prefix })
    bind_meta_cr()
    vim.cmd 'startinsert!'
    trigger_blink_show()
  elseif seg.kind == 'labels' then
    local prefix, val = line_text:match '^(Labels:%s+)(.*)$'
    prefix = prefix or 'Labels:   '
    val = vim.trim(val or '')
    restore_on_empty = { row = seg.row, prev = line_text, prefix = prefix, trim_comma = true }
    local new_line = (val == '' or val:lower() == 'none') and prefix or (prefix .. val .. ', ')
    vim.api.nvim_buf_set_lines(buf, seg.row, seg.row + 1, false, { new_line })
    vim.api.nvim_win_set_cursor(win, { seg.row + 1, #new_line })
    bind_meta_cr()
    vim.cmd 'startinsert!'
    trigger_blink_show()
  elseif seg.kind == 'description' then
    local target_row = seg.end_row
    local end_line = vim.api.nvim_buf_get_lines(buf, target_row, target_row + 1, false)[1] or ''
    vim.api.nvim_win_set_cursor(win, { target_row + 1, #end_line })
    vim.cmd 'startinsert!'
  elseif seg.kind == 'new_comment' then
    vim.api.nvim_buf_clear_namespace(buf, comment_hint_ns, 0, -1)
    vim.api.nvim_win_set_cursor(win, { seg.end_row + 1, #(vim.api.nvim_buf_get_lines(buf, seg.end_row, seg.end_row + 1, false)[1] or '') })
    vim.cmd 'startinsert!'
  elseif seg.kind == 'comment' then
    local target_row = hint_row or seg.row
    local mention = '@' .. (seg.author or 'user') .. ' '
    vim.api.nvim_buf_clear_namespace(buf, comment_hint_ns, 0, -1)
    local cur = vim.api.nvim_buf_get_lines(buf, target_row, target_row + 1, false)[1] or ''
    local updated = vim.trim(cur) == '' and mention or (cur .. ' ' .. mention)
    vim.api.nvim_buf_set_lines(buf, target_row, target_row + 1, false, { updated })
    vim.api.nvim_win_set_cursor(win, { target_row + 1, #updated })
    vim.cmd 'startinsert!'
  end

  -- Return immediately to Segment Navigation on <Esc> (InsertLeave), preserving unsaved edits!
  vim.api.nvim_create_autocmd('InsertLeave', {
    group = group,
    buffer = buf,
    once = true,
    callback = function()
      vim.schedule(function()
        if not (vim.api.nvim_buf_is_valid(buf) and picker_alive(picker)) then
          return
        end
        pcall(vim.api.nvim_buf_del_keymap, buf, 'i', '<CR>')
        if restore_on_empty then
          local was_mod = vim.bo[buf].modifiable
          vim.bo[buf].modifiable = true
          local cur = vim.api.nvim_buf_get_lines(buf, restore_on_empty.row, restore_on_empty.row + 1, false)[1] or ''
          local val = vim.trim(cur:sub(#restore_on_empty.prefix + 1))
          if val == '' then
            vim.api.nvim_buf_set_lines(buf, restore_on_empty.row, restore_on_empty.row + 1, false, { restore_on_empty.prev })
          elseif restore_on_empty.trim_comma then
            local cleaned = cur:gsub(',%s*$', '')
            if cleaned ~= cur then
              vim.api.nvim_buf_set_lines(buf, restore_on_empty.row, restore_on_empty.row + 1, false, { cleaned })
            end
          end
          vim.bo[buf].modifiable = was_mod
        end
        enter_preview_browse(picker, item, detail, seg_idx, true)
      end)
    end,
  })
end

enter_preview_browse = function(picker, item, detail, initial_seg_idx, keep_existing_lines)
  local pwin = picker.preview and picker.preview.win
  local buf = pwin and pwin.buf
  local win = pwin and pwin.win
  if not (buf and vim.api.nvim_buf_is_valid(buf) and win and vim.api.nvim_win_is_valid(win)) then
    return
  end

  local lines, segments
  local ticket_proj = (not item.is_local)
    and (item.project_key or (type(item.key) == 'string' and item.key:match '^([A-Z0-9_]+)%-') or state.project_key)
    or state.project_key
  if keep_existing_lines then
    lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    segments = M.compute_segments_from_lines(lines)
  else
    lines, segments = M.render_ticket_markdown(item, detail)
    vim.b[buf].jira_editor = {
      key = item.key,
      is_local = item.is_local == true,
      project_key = ticket_proj,
      seg_idx = initial_seg_idx or 1,
      snapshot = {
        summary = detail.summary or item.summary or '',
        status = detail.status or item.status or '',
        priority = detail.priority or item.priority or '',
        assignee = detail.assignee or item.assignee or '',
        parent = detail.parent or item.parent or '',
        labels = vim.deepcopy(detail.labels or item.labels or {}),
        description = detail.description or '',
      },
    }
    vim.b[buf].jira_project = ticket_proj
    if not item.is_local and ticket_proj then
      M.fetch_users(ticket_proj)
      M.fetch_epics(ticket_proj)
    end
    write_preview_markdown(buf, win, lines, segments, false)
  end

  vim.bo[buf].buftype = 'acwrite'
  pcall(vim.api.nvim_buf_set_name, buf, ('jira-preview://%s'):format(item.key))
  vim.bo[buf].modifiable = false
  vim.b[buf].panel_zone = 'right'
  vim.b[buf].panel_type = 'jira'

  if keep_existing_lines then
    apply_preview_styling(buf, segments, false)
    local ok_rm, rm = pcall(require, 'render-markdown')
    if ok_rm and rm then
      pcall(function()
        require('render-markdown.core.ui').update(buf, win, 'JiraPreview', true)
      end)
    end
  end

  local dirty = is_preview_dirty(buf, vim.b[buf].jira_editor)
  vim.bo[buf].modified = dirty
  state.in_preview_edit = false
  state.editing_buf = dirty and buf or nil

  local seg_idx = math.max(1, math.min(initial_seg_idx or 1, math.max(1, #segments)))
  if vim.b[buf].jira_editor then
    vim.b[buf].jira_editor.seg_idx = seg_idx
  end

  if dirty then
    vim.wo[win].winbar = ' %#JiraModeEdit# ● UNSAVED %* %#Comment#:w save · q discard · ? help%*'
  else
    vim.wo[win].winbar = ''
  end
  update_active_segment_bar(buf, win, segments, seg_idx)

  local group = vim.api.nvim_create_augroup('UserJiraPreviewEdit_' .. buf, { clear = true })
  vim.api.nvim_create_autocmd('BufWriteCmd', {
    group = group,
    buffer = buf,
    callback = function()
      save_preview_buffer(buf, picker, item)
    end,
  })

  local map_opts = { buffer = buf, silent = true, nowait = true }
  vim.keymap.set('n', 'j', function()
    if #segments == 0 then
      return
    end
    seg_idx = math.min(#segments, seg_idx + 1)
    if vim.b[buf].jira_editor then
      vim.b[buf].jira_editor.seg_idx = seg_idx
    end
    update_active_segment_bar(buf, win, segments, seg_idx)
  end, map_opts)
  vim.keymap.set('n', 'k', function()
    if #segments == 0 then
      return
    end
    seg_idx = math.max(1, seg_idx - 1)
    if vim.b[buf].jira_editor then
      vim.b[buf].jira_editor.seg_idx = seg_idx
    end
    update_active_segment_bar(buf, win, segments, seg_idx)
  end, map_opts)
  vim.keymap.set('n', 'i', function()
    enter_preview_edit(picker, item, detail, segments, seg_idx, false)
  end, map_opts)
  vim.keymap.set('n', '<CR>', function()
    enter_preview_edit(picker, item, detail, segments, seg_idx, false)
  end, map_opts)
  vim.keymap.set('n', 'E', function()
    enter_preview_edit(picker, item, detail, segments, seg_idx, true)
  end, map_opts)
  vim.keymap.set('n', '<C-s>', function()
    save_preview_buffer(buf, picker, item)
  end, map_opts)

  local back_to_list = function()
    vim.api.nvim_buf_clear_namespace(buf, segment_bar_ns, 0, -1)
    vim.bo[buf].modified = false
    state.in_preview_edit = false
    state.editing_buf = nil
    if picker_alive(picker) then
      picker:focus 'list'
    end
  end
  vim.keymap.set('n', '?', open_help_popup, map_opts)
  vim.keymap.set('n', 'h', back_to_list, map_opts)
  vim.keymap.set('n', 'q', function()
    if is_preview_dirty(buf, vim.b[buf].jira_editor) then
      enter_preview_browse(picker, item, detail, seg_idx, false)
      vim.notify('Discarded unsaved edits for ' .. item.key, vim.log.levels.INFO, { title = 'Jira' })
    else
      back_to_list()
    end
  end, map_opts)

  vim.api.nvim_set_current_win(win)
end

local function action_open_browser(picker)
  local item = picker:current()
  if not (item and item.key and not item.is_branch and not item.is_header and not item.is_project) or item.is_local then
    return
  end
  local _, base, err = get_request_auth()
  if err or not base then
    vim.notify(err or 'Missing Jira URL', vim.log.levels.WARN, { title = 'Jira' })
    return
  end
  vim.ui.open(base .. '/browse/' .. item.key)
end

-------------------------------------------------------------------------------
-- Tree Flattening, Project Mode, & Formatting
-------------------------------------------------------------------------------

local function natural_key_parts(key)
  local prefix, num = tostring(key or ''):match '^([A-Za-z_]+)%-(%d+)$'
  if prefix and num then
    return prefix:lower(), tonumber(num) or 0
  end
  return tostring(key or ''):lower(), 0
end

function M.sort_nodes(nodes, sort_state)
  local out = {}
  for i, n in ipairs(nodes or {}) do
    out[i] = n
  end
  local col_id = (sort_state and sort_state.id) or 'status'
  local desc = sort_state and sort_state.desc == true

  table.sort(out, function(a, b)
    local cmp = 0
    if col_id == 'task' then
      local pa, na = natural_key_parts(a.key)
      local pb, nb = natural_key_parts(b.key)
      if pa ~= pb then
        cmp = pa < pb and -1 or 1
      elseif na ~= nb then
        cmp = na < nb and -1 or 1
      else
        local sa, sb = (a.summary or ''):lower(), (b.summary or ''):lower()
        cmp = sa == sb and 0 or (sa < sb and -1 or 1)
      end
    elseif col_id == 'priority' then
      local ra, rb = priority_rank(a.priority), priority_rank(b.priority)
      cmp = ra == rb and 0 or (ra < rb and -1 or 1)
    elseif col_id == 'age' then
      local da, db = days_since(a.created), days_since(b.created)
      if da == nil and db == nil then
        cmp = 0
      elseif da == nil then
        return false
      elseif db == nil then
        return true
      else
        cmp = da == db and 0 or (da < db and -1 or 1)
      end
    elseif col_id == 'assignee' then
      local aa, ab = a.assignee or 'Unassigned', b.assignee or 'Unassigned'
      local ua, ub = aa == 'Unassigned', ab == 'Unassigned'
      if ua ~= ub then
        return not ua
      end
      local la, lb = aa:lower(), ab:lower()
      cmp = la == lb and 0 or (la < lb and -1 or 1)
    elseif col_id == 'status' then
      local ra, rb = status_rank(a.status), status_rank(b.status)
      if ra ~= rb then
        cmp = ra < rb and -1 or 1
      else
        local sa, sb = (a.status or ''):lower(), (b.status or ''):lower()
        cmp = sa == sb and 0 or (sa < sb and -1 or 1)
      end
    end

    if cmp == 0 then
      local pa, na = natural_key_parts(a.key)
      local pb, nb = natural_key_parts(b.key)
      if pa ~= pb then
        return pa < pb
      end
      if na ~= nb then
        return na < nb
      end
      return (a.summary or '') < (b.summary or '')
    end
    if desc then
      return cmp > 0
    end
    return cmp < 0
  end)

  return out
end

local function count_tree_progress(nodes)
  local done, total = 0, 0
  for _, n in ipairs(nodes or {}) do
    total = total + 1
    if is_done_status(n.status) then
      done = done + 1
    end
    if n.children and #n.children > 0 then
      local cd, ct = count_tree_progress(n.children)
      done = done + cd
      total = total + ct
    end
  end
  return done, total
end

local function lookup_epic_summary(epic_key, fallback_summary, project_key)
  if fallback_summary and fallback_summary ~= '' then
    return fallback_summary
  end
  local pkey = project_key or (type(epic_key) == 'string' and epic_key:match '^([A-Z0-9_]+)%-') or state.project_key
  for _, ep in ipairs(state.epics_cache[pkey] or {}) do
    if ep.key == epic_key and ep.summary and ep.summary ~= '' then
      return ep.summary
    end
  end
  return nil
end

local function group_roots(roots, branch_id, mode)
  local buckets = {}
  local order = {}

  local function ensure_bucket(gkey, label, rank, kind, hl)
    if not buckets[gkey] then
      buckets[gkey] = {
        id = branch_id .. '::' .. mode .. '::' .. gkey,
        key = gkey,
        label = label,
        rank = rank or 50,
        kind = kind,
        hl = hl,
        nodes = {},
      }
      table.insert(order, buckets[gkey])
    end
    return buckets[gkey]
  end

  for _, node in ipairs(roots or {}) do
    if mode == 'epic' then
      if node.type == 'Epic' and node.key and node.key ~= '' then
        local ekey = node.key
        local esum = (node.summary and node.summary ~= '') and node.summary or lookup_epic_summary(ekey, nil)
        local label = (esum and esum ~= '') and esum or ekey
        local b = ensure_bucket(ekey, label, 10, 'epic', 'JiraEpicKey')
        b.epic_key = ekey
        b.epic_summary = esum or b.epic_summary
        b.epic_issue = node
        b.label = label
        for _, child in ipairs(node.children or {}) do
          table.insert(b.nodes, child)
        end
      elseif node.parent and node.parent ~= '' then
        local ekey = node.parent
        local esum = lookup_epic_summary(ekey, node.parent_summary)
        local label = (esum and esum ~= '') and esum or ekey
        local b = ensure_bucket(ekey, label, 10, 'epic', 'JiraEpicKey')
        b.epic_key = ekey
        if esum and not b.epic_summary then
          b.epic_summary = esum
          b.label = label
        end
        table.insert(b.nodes, node)
      else
        local b = ensure_bucket('__no_epic__', 'No Epic', 99, 'epic_none', 'Comment')
        table.insert(b.nodes, node)
      end
    elseif mode == 'status' then
      local st = (node.status and node.status ~= '') and node.status or 'Unknown'
      local b = ensure_bucket(st, st, status_rank(st), 'status', nil)
      table.insert(b.nodes, node)
    elseif mode == 'priority' then
      local pr = (node.priority and node.priority ~= '' and node.priority ~= 'None') and node.priority or 'None'
      local b = ensure_bucket(pr, pr, priority_rank(pr), 'priority', priority_hl(pr))
      table.insert(b.nodes, node)
    elseif mode == 'assignee' then
      local as = (node.assignee and node.assignee ~= '') and node.assignee or 'Unassigned'
      local rank = as == 'Unassigned' and 99 or 10
      local hl = as == 'Unassigned' and 'JiraAssigneeUnassigned' or 'JiraAssignee'
      local b = ensure_bucket(as, as, rank, 'assignee', hl)
      table.insert(b.nodes, node)
    end
  end

  table.sort(order, function(a, b)
    if a.rank ~= b.rank then
      return a.rank < b.rank
    end
    return a.label:lower() < b.label:lower()
  end)

  return order
end

function M.build_picker_items()
  if state.project_mode then
    local items = {}
    if not state.projects_cache then
      table.insert(items, {
        idx = 1,
        text = 'Loading projects...',
        is_header = true,
        header_label = '󰔟 Loading Jira projects...',
        header_hl = 'DiagnosticInfo',
      })
      return items
    end
    for _, proj in ipairs(state.projects_cache) do
      local active = (proj.key == state.project_key)
      table.insert(items, {
        idx = #items + 1,
        is_project = true,
        project_key = proj.key,
        project_name = proj.name or '',
        is_active = active,
        text = (proj.key or '') .. ' ' .. (proj.name or ''),
      })
    end
    return items
  end

  local items = {}
  local branches = vim.deepcopy(BRANCHES)
  if state.custom_jql then
    table.insert(branches, 1, { id = 'jql', label = 'JQL: ' .. trunc(state.custom_jql, 30), icon = '󰈲', hl = 'DiagnosticWarn' })
  end

  local group_mode = state.group_by or 'epic'

  for _, b in ipairs(branches) do
    local ckey = branch_cache_key(b.id)
    local is_exp = state.branch_expanded[b.id] == true
    local raw = state.items_by_branch[ckey]
    local local_raw = nil
    if b.id == 'my_tasks' then
      local_raw = state.items_by_branch['local_tasks']
      if local_raw == nil then
        local_raw = require('utils.jira-local').list_active()
        state.items_by_branch['local_tasks'] = local_raw
      end
    end
    local is_loading = state.loading[ckey] == true
    local err = state.errors[ckey]
    local count = raw and #raw or nil
    if b.id == 'my_tasks' then
      local lcnt = local_raw and #local_raw or 0
      if count ~= nil then
        count = count + lcnt
      elseif lcnt > 0 then
        count = lcnt
      end
    end

    local blabel = b.label
    if (b.id == 'board' or b.id == 'backlog') and state.project_key and state.project_key ~= '' then
      blabel = b.label .. ' · ' .. state.project_key
    end

    table.insert(items, {
      idx = #items + 1,
      is_branch = true,
      branch_id = b.id,
      branch_label = blabel,
      branch_icon = b.icon,
      branch_hl = b.hl,
      expanded = is_exp,
      loading = is_loading,
      count = count,
      text = blabel,
    })

    if is_exp then
      if is_loading and not raw and (not local_raw or #local_raw == 0) then
        table.insert(items, {
          idx = #items + 1,
          branch_id = b.id,
          is_header = true,
          header_label = '  󰔟 Loading ' .. blabel .. '...',
          header_hl = 'DiagnosticInfo',
          text = 'Loading ' .. blabel,
        })
      elseif err and (not raw or #raw == 0) and (not local_raw or #local_raw == 0) then
        table.insert(items, {
          idx = #items + 1,
          branch_id = b.id,
          is_header = true,
          header_label = '   ' .. tostring(err),
          header_hl = 'DiagnosticError',
          text = tostring(err),
        })
      else
        local function push_nodes(nodes, depth, group_id, in_group, mark_first, project_fold_id, in_project_fold, proj_key)
          local sorted = M.sort_nodes(nodes, state.sort)
          for idx_n, node in ipairs(sorted) do
            local has_children = node.children and #node.children > 0
            local node_exp = state.expanded[node.key]
            if node_exp == nil then
              node_exp = true
            end
            local is_loc = node.is_local == true or proj_key == 'LOCAL'
            local pkey = node.project_key or (not is_loc and proj_key) or (type(node.key) == 'string' and node.key:match '^([A-Z0-9_]+)%-') or nil
            table.insert(items, {
              idx = #items + 1,
              branch_id = b.id,
              project_fold_id = project_fold_id,
              in_project_fold = in_project_fold == true,
              group_id = group_id,
              in_group = in_group == true,
              is_first_in_branch = mark_first and idx_n == 1 or false,
              key = node.key,
              project_key = pkey,
              summary = node.summary,
              status = node.status,
              priority = node.priority,
              assignee = node.assignee,
              parent = node.parent,
              parent_summary = node.parent_summary,
              labels = node.labels,
              type = node.type,
              created = node.created,
              is_local = is_loc,
              depth = depth,
              has_children = has_children,
              expanded = node_exp,
              text = table.concat({
                node.key or '',
                node.summary or '',
                node.status or '',
                node.priority or '',
                node.assignee or '',
                node.type or '',
              }, ' '),
            })
            if has_children and node_exp then
              push_nodes(node.children, depth + 1, group_id, in_group, false, project_fold_id, in_project_fold, proj_key)
            end
          end
        end

        local function push_grouped(roots, scope_id, project_fold_id, in_project_fold, proj_key, is_local_fold)
          if group_mode == 'none' or #roots == 0 or (is_local_fold and group_mode == 'epic') then
            push_nodes(roots, 1, nil, is_local_fold == true, not in_project_fold, project_fold_id, in_project_fold, proj_key)
            return
          end
          local groups = group_roots(roots, scope_id, group_mode)
          for gi, g in ipairs(groups) do
            local g_exp = state.group_expanded[g.id]
            if g_exp == nil then
              g_exp = true
            end
            local done_cnt, total_cnt = count_tree_progress(g.nodes)
            local epic_iss = g.epic_issue
            local epic_key = g.kind == 'epic' and ((epic_iss and epic_iss.key) or g.epic_key) or nil
            table.insert(items, {
              idx = #items + 1,
              is_group = true,
              is_first_in_branch = gi == 1,
              branch_id = b.id,
              project_fold_id = project_fold_id,
              in_project_fold = in_project_fold == true,
              group_id = g.id,
              group_kind = g.kind,
              group_label = g.label,
              group_hl = g.hl,
              expanded = g_exp,
              has_children = #g.nodes > 0,
              done_count = done_cnt,
              total_count = total_cnt,
              show_progress = group_mode ~= 'status' and total_cnt > 0,
              -- Epic ticket metadata (used by preview/edit/browser; list stays a pure group header)
              key = epic_key,
              project_key = epic_key and (proj_key or epic_key:match '^([A-Z0-9_]+)%-') or nil,
              summary = epic_key and ((epic_iss and epic_iss.summary) or g.epic_summary or g.label) or nil,
              status = epic_iss and epic_iss.status or nil,
              priority = epic_iss and epic_iss.priority or nil,
              assignee = epic_iss and epic_iss.assignee or nil,
              labels = epic_iss and epic_iss.labels or nil,
              created = epic_iss and epic_iss.created or nil,
              type = epic_key and 'Epic' or nil,
              is_local = epic_iss and (epic_iss.is_local or is_local_fold) or false,
              text = epic_key and (epic_key .. ' ' .. g.label) or g.label,
            })
            if g_exp then
              push_nodes(g.nodes, 1, g.id, true, false, project_fold_id, in_project_fold, proj_key)
            end
          end
        end

        if b.id == 'my_tasks' then
          local by_proj = {}
          local proj_order = {}
          local function ensure_proj(pk, pname, is_loc)
            if not by_proj[pk] then
              by_proj[pk] = {
                key = pk,
                name = pname,
                is_local = is_loc == true,
                issues = {},
              }
              table.insert(proj_order, by_proj[pk])
            elseif pname and pname ~= '' and not by_proj[pk].name then
              by_proj[pk].name = pname
            end
            return by_proj[pk]
          end

          for _, iss in ipairs(raw or {}) do
            local pk = iss.project_key or (type(iss.key) == 'string' and iss.key:match '^([A-Z0-9_]+)%-') or 'OTHER'
            local pname = iss.project_name
            if not pname and state.projects_cache then
              for _, cp in ipairs(state.projects_cache) do
                if cp.key == pk then
                  pname = cp.name
                  break
                end
              end
            end
            table.insert(ensure_proj(pk, pname, false).issues, iss)
          end

          if local_raw and #local_raw > 0 then
            local lb = ensure_proj('LOCAL', 'Local Tasks', true)
            for _, liss in ipairs(local_raw) do
              table.insert(lb.issues, liss)
            end
          end

          table.sort(proj_order, function(a, c)
            if a.is_local ~= c.is_local then
              return not a.is_local
            end
            local a_act = a.key == state.project_key
            local c_act = c.key == state.project_key
            if a_act ~= c_act then
              return a_act
            end
            return a.key:lower() < c.key:lower()
          end)

          for pi, pb in ipairs(proj_order) do
            local pf_id = 'my_tasks::proj::' .. pb.key
            local pf_exp = state.project_fold_expanded[pf_id]
            if pf_exp == nil then
              pf_exp = true
            end
            local roots = build_tree(pb.issues)
            local done_cnt, total_cnt = count_tree_progress(roots)
            local show_local_bar = pb.is_local and group_mode == 'epic' and total_cnt > 0
            local plabel = pb.is_local and 'Local'
              or (pb.name and pb.name ~= '' and (pb.key .. ' · ' .. pb.name) or pb.key)
            table.insert(items, {
              idx = #items + 1,
              is_project_fold = true,
              is_first_in_branch = pi == 1,
              branch_id = b.id,
              project_fold_id = pf_id,
              project_key = pb.key,
              project_label = plabel,
              is_local = pb.is_local,
              expanded = pf_exp,
              done_count = done_cnt,
              total_count = total_cnt,
              show_progress = show_local_bar,
              text = plabel,
            })
            if pf_exp then
              push_grouped(roots, b.id .. ':' .. pb.key, pf_id, true, pb.key, pb.is_local)
            end
          end
        else
          local roots = build_tree(raw or {})
          push_grouped(roots, b.id, nil, false, state.project_key, false)
        end
      end
    end
  end

  return items
end

function M.format_picker_item(item, picker)
  ensure_highlights()
  local lbuf = picker and picker.list and picker.list.win and picker.list.win.buf
  if lbuf then
    list_pickers[lbuf] = picker
  end

  if item.is_project then
    local dot = item.is_active and '● ' or '  '
    local ret = {
      { '  ' .. dot, item.is_active and 'DiagnosticOk' or 'Comment' },
      { pad_right(item.project_key or '', 10), item.is_active and 'Title' or 'JiraTopLevel' },
      { item.project_name or '', 'Comment' },
    }
    if item.is_active then
      table.insert(ret, { '  (active)', 'DiagnosticOk' })
    end
    return ret
  end

  if item.is_branch then
    local chev = item.expanded and '▾ ' or '▸ '
    local suffix = item.loading and '  󰔟' or (item.count ~= nil and (' (' .. tostring(item.count) .. ')') or '')
    return {
      { ' ' .. chev, 'Comment' },
      { (item.branch_icon or '●') .. ' ', item.branch_hl or 'Title' },
      { item.branch_label or '', 'JiraBranchTitle' },
      { suffix, 'Comment' },
    }
  end

  if item.is_header then
    return { { '  ' .. (item.header_label or item.text or ''), item.header_hl or 'Comment' } }
  end

  local content_w = get_list_metrics(picker)
  local widths = M.compute_widths(content_w)
  local total_row_w = 0
  for i, w in ipairs(widths) do
    total_row_w = total_row_w + w + (i < #widths and COL_GAP or 0)
  end

  if item.is_project_fold then
    local chev = item.expanded and '▾ ' or '▸ '
    local icon = item.is_local and '󰠮 ' or ' '
    local icon_hl = item.is_local and 'JiraIconImp' or 'Title'
    local count_str = ' (' .. tostring(item.total_count or 0) .. ')'
    local left_chunks = {
      { '   ' .. chev, 'Comment' },
      { icon, icon_hl },
    }
    local left_w = vim.fn.strdisplaywidth('   ' .. chev .. icon)

    local right_w = 0
    local bar_filled, bar_empty, ratio_str
    if item.show_progress then
      bar_filled, bar_empty = render_progress_bar(item.done_count or 0, item.total_count or 0, 12)
      ratio_str = ('  %d/%d'):format(item.done_count or 0, item.total_count or 0)
      right_w = vim.fn.strdisplaywidth(bar_filled .. bar_empty .. ratio_str)
    end

    local max_label_w = math.max(10, total_row_w - left_w - vim.fn.strdisplaywidth(count_str) - (right_w > 0 and (right_w + 2) or 0))
    local txt = trunc(item.project_label or item.project_key or '', max_label_w)
    table.insert(left_chunks, { txt, 'JiraBranchTitle' })
    table.insert(left_chunks, { count_str, 'Comment' })
    left_w = left_w + vim.fn.strdisplaywidth(txt .. count_str)

    if item.show_progress and right_w > 0 then
      local pad = (' '):rep(math.max(2, total_row_w - left_w - right_w))
      table.insert(left_chunks, { pad, 'Normal' })
      if bar_filled ~= '' then
        table.insert(left_chunks, { bar_filled, 'JiraProgressBar' })
      end
      if bar_empty ~= '' then
        table.insert(left_chunks, { bar_empty, 'JiraBarEmpty' })
      end
      table.insert(left_chunks, { ratio_str, 'Comment' })
    end
    return left_chunks
  end

  if item.is_group then
    local chev = item.expanded and '▾ ' or '▸ '
    local lead = item.in_project_fold and '    ' or '   '
    local left_chunks = { { lead .. chev, 'Comment' } }
    local left_w = vim.fn.strdisplaywidth(lead .. chev)
    local count_str = ' (' .. tostring(item.total_count or 0) .. ')'

    local right_w = 0
    local bar_filled, bar_empty, ratio_str
    if item.show_progress then
      bar_filled, bar_empty = render_progress_bar(item.done_count or 0, item.total_count or 0, 12)
      ratio_str = ('  %d/%d'):format(item.done_count or 0, item.total_count or 0)
      right_w = vim.fn.strdisplaywidth(bar_filled .. bar_empty .. ratio_str)
    end

    local max_label_w = math.max(10, total_row_w - left_w - vim.fn.strdisplaywidth(count_str) - (right_w > 0 and (right_w + 2) or 0))
    if item.group_kind == 'status' then
      local pill = ' ' .. trunc(item.group_label or 'Unknown', math.max(6, max_label_w - 2)) .. ' '
      table.insert(left_chunks, { pill, M.get_status_hl(item.group_label) })
      left_w = left_w + vim.fn.strdisplaywidth(pill)
    elseif item.group_kind == 'priority' then
      local pic, plabel = priority_icon_and_label(item.group_label)
      local txt = (pic ~= '' and (pic .. ' ') or '') .. (item.group_label or plabel)
      txt = trunc(txt, max_label_w)
      table.insert(left_chunks, { txt, item.group_hl or 'JiraTopLevel' })
      left_w = left_w + vim.fn.strdisplaywidth(txt)
    elseif item.group_kind == 'assignee' then
      local txt = trunc(' ' .. (item.group_label or 'Unassigned'), max_label_w)
      table.insert(left_chunks, { txt, item.group_hl or 'JiraAssignee' })
      left_w = left_w + vim.fn.strdisplaywidth(txt)
    else
      local icon = item.group_kind == 'epic' and '󰌗 ' or '󰜺 '
      table.insert(left_chunks, { icon, item.group_hl or 'JiraEpicKey' })
      left_w = left_w + vim.fn.strdisplaywidth(icon)
      local txt = trunc(item.group_label or 'No Epic', math.max(6, max_label_w - vim.fn.strdisplaywidth(icon)))
      table.insert(left_chunks, { txt, item.group_kind == 'epic' and 'JiraTopLevel' or 'Comment' })
      left_w = left_w + vim.fn.strdisplaywidth(txt)
    end

    table.insert(left_chunks, { count_str, 'Comment' })
    left_w = left_w + vim.fn.strdisplaywidth(count_str)

    if item.show_progress and right_w > 0 then
      local pad = (' '):rep(math.max(2, total_row_w - left_w - right_w))
      table.insert(left_chunks, { pad, 'Normal' })
      if bar_filled ~= '' then
        table.insert(left_chunks, { bar_filled, 'JiraProgressBar' })
      end
      if bar_empty ~= '' then
        table.insert(left_chunks, { bar_empty, 'JiraBarEmpty' })
      end
      table.insert(left_chunks, { ratio_str, 'Comment' })
    end
    return left_chunks
  end

  -- Task row: strictly aligned to COLUMNS widths
  local task_w, prio_w, age_w, ass_w, status_w = widths[1], widths[2], widths[3], widths[4], widths[5]
  local gap = (' '):rep(COL_GAP)

  local depth = item.depth or 1
  local guide = (item.in_project_fold and item.in_group and '     ')
    or ((item.in_project_fold or item.in_group) and '    ')
    or '  '
  local sub_indent = ('  '):rep(math.max(0, depth - 1))
  local chev = item.has_children and (item.expanded and ' ' or ' ') or ''
  local icon, icon_hl = issue_type_icon(item.type)

  local lead_str = guide .. sub_indent .. chev .. icon .. ' '
  local lead_w = vim.fn.strdisplaywidth(lead_str)
  local sum_budget = math.max(0, task_w - lead_w)
  local summary = pad_cell(item.summary or item.key or '', sum_budget, 'left')
  local task_pad = (' '):rep(math.max(0, task_w - lead_w - vim.fn.strdisplaywidth(summary)))

  local prio_raw = (item.priority and item.priority ~= '' and item.priority ~= 'None') and item.priority or '-'
  local pic = priority_icon_and_label(prio_raw)
  local prio_cell = pad_cell(pic ~= '' and pic or '-', prio_w, 'left')

  local age_days = days_since(item.created)
  local age_cell = pad_cell(format_compact_age(age_days), age_w, 'left')

  local ass_raw = item.is_local and (state.myself_name or 'Me') or (item.assignee or 'Unassigned')
  local ass_cell = pad_cell(M.assignee_initials(ass_raw), ass_w, 'left')

  local status_inner = pad_cell(item.status or 'Unknown', math.max(1, status_w - 2), 'left')
  local status_cell = ' ' .. status_inner .. ' '

  local ret = {
    { guide .. sub_indent .. chev, 'Comment' },
  }
  table.insert(ret, { icon .. ' ', icon_hl })
  if sum_budget > 0 then
    table.insert(ret, { summary, depth == 1 and 'JiraTopLevel' or 'Comment' })
  end
  if task_pad ~= '' then
    table.insert(ret, { task_pad, 'Normal' })
  end
  table.insert(ret, { gap, 'Normal' })
  table.insert(ret, { prio_cell, prio_raw == '-' and 'Comment' or priority_hl(prio_raw) })
  table.insert(ret, { gap, 'Normal' })
  table.insert(ret, { age_cell, (age_days and age_days >= 30) and 'DiagnosticWarn' or 'Comment' })
  table.insert(ret, { gap, 'Normal' })
  table.insert(ret, { ass_cell, ass_raw == 'Unassigned' and 'JiraAssigneeUnassigned' or 'JiraAssignee' })
  table.insert(ret, { gap, 'Normal' })
  table.insert(ret, { status_cell, M.get_status_hl(item.status) })
  return ret
end

local format_picker_item = M.format_picker_item

-------------------------------------------------------------------------------
-- Main Entrypoint: M.open() / M.refresh()
-------------------------------------------------------------------------------

function M.refresh()
  state.items_by_branch = {}
  state.detail_cache = {}
  state.transitions_cache = {}
  require('utils.jira-picker').clear_board_cache()
  if state.project_mode then
    require('utils.jira-picker').fetch_all_projects(function(projects)
      state.projects_cache = projects or {}
      refresh_picker_list()
    end, true)
    return
  end
  fetch_expanded_branches(true)
end

local function enter_project_mode()
  state.project_mode = true
  refresh_picker_list()
  if not state.projects_cache then
    require('utils.jira-picker').fetch_all_projects(function(projects)
      state.projects_cache = projects or {}
      refresh_picker_list()
    end)
  end
end

local function switch_project(project_key, project_name)
  state.project_key = project_key
  state.project_name = project_name
  state.project_mode = false
  state.custom_jql = nil
  require('utils.jira-picker').set_active_projects { project_key }
  M.fetch_users(project_key)
  M.fetch_epics(project_key)
  fetch_expanded_branches(false)
end

local function open_with_project(project_key)
  state.project_key = project_key
  state.project_mode = false
  state.custom_jql = nil
  M.fetch_users(project_key)
  M.fetch_epics(project_key)
  M.fetch_labels()
  M.fetch_priorities()
  M.fetch_myself()

  if picker_alive(state.picker) then
    state.picker:focus 'list'
    update_list_winbar(state.picker)
    fetch_expanded_branches(false)
    return
  end

  local ok_snacks, Snacks = pcall(require, 'snacks')
  if not ok_snacks or not Snacks or not Snacks.picker then
    vim.notify('folke/snacks.nvim is required for Jira Explorer', vim.log.levels.ERROR, { title = 'Jira' })
    return
  end

  local use_alt_nav = vim.g.nav_mode == 'alt_hjkl'
  local resize_left = use_alt_nav and '<M-H>' or '<M-h>'
  local resize_right = use_alt_nav and '<M-L>' or '<M-l>'
  local expand_panel = function()
    if _G.smart_resize_width then
      _G.smart_resize_width(-3)
    end
  end
  local shrink_panel = function()
    if _G.smart_resize_width then
      _G.smart_resize_width(3)
    end
  end

  local width = (_G.RightPanel and _G.RightPanel.get_width and _G.RightPanel.get_width 'jira')
    or math.max(64, math.floor(vim.o.columns * 0.50))

  local open_search = function(p)
    if p.layout and p.layout:is_hidden 'input' then
      p:toggle('input', { enable = true, focus = true })
    else
      p:focus 'input'
    end
    vim.schedule(function()
      if picker_alive(p) then
        vim.cmd 'startinsert!'
      end
    end)
  end

  local close_search = function(p)
    pcall(vim.cmd, 'stopinsert')
    if p.input and p.input.set then
      pcall(function()
        p.input:set('', '')
      end)
    end
    if p.layout and not p.layout:is_hidden 'input' then
      p:toggle('input', { enable = false })
    end
    p:focus 'list'
  end

  local function jump_list_to_match(p, pred)
    local list = p.list
    if not (list and list.win and list.win.win and vim.api.nvim_win_is_valid(list.win.win)) then
      return false
    end
    local count = vim.api.nvim_buf_line_count(list.win.buf)
    for row = 1, count do
      local it = (type(list.get) == 'function' and list:get(row)) or (list.items and list.items[row])
      if it and pred(it) then
        pcall(vim.api.nvim_win_set_cursor, list.win.win, { row, 0 })
        return true
      end
    end
    return false
  end

  local picker = Snacks.picker.pick {
    source = 'jira_explorer',
    title = 'Jira',
    auto_close = false,
    jump = { close = false },
    matcher = { sort_empty = false },
    finder = function()
      return M.build_picker_items()
    end,
    format = format_picker_item,
    preview = function(ctx)
      local item = ctx.item
      if ctx.buf == state.editing_buf then
        local ed = vim.b[ctx.buf].jira_editor
        local non_empty = vim.api.nvim_buf_line_count(ctx.buf) > 1
          or (vim.api.nvim_buf_get_lines(ctx.buf, 0, 1, false)[1] or '') ~= ''
        if non_empty and (state.in_preview_edit or (ed and item and ed.key == item.key and is_preview_dirty(ctx.buf, ed))) then
          return
        end
      end
      if not item or item.is_branch or item.is_project_fold or item.is_header or item.is_project or not item.key then
        vim.bo[ctx.buf].modifiable = false
        local hint = state.project_mode and '_Select a Jira project (`l` / `<CR>`) to switch._'
          or '_Select a ticket and press `l` to browse/edit sections._'
        write_preview_markdown(ctx.buf, ctx.win, { '# Jira Explorer', '', hint }, {}, false)
        return
      end
      vim.bo[ctx.buf].modifiable = false
      local cached = state.detail_cache[item.key]
      local lines, segs = M.render_ticket_markdown(item, cached)
      write_preview_markdown(ctx.buf, ctx.win, lines, segs, false)
      if not cached then
        local target_key = item.key
        fetch_ticket_detail(item, function(detail)
          if picker_alive(state.picker) then
            local cur = state.picker:current()
            if cur and cur.key == target_key then
              local dlines, dsegs = M.render_ticket_markdown(cur, detail)
              write_preview_markdown(ctx.buf, ctx.win, dlines, dsegs, false)
            end
          end
        end)
      end
    end,
    layout = {
      hidden = { 'input' },
      layout = {
        backdrop = false,
        width = width,
        min_width = 48,
        height = 0,
        position = 'right',
        border = 'none',
        box = 'vertical',
        { win = 'list', border = 'none' },
        { win = 'input', height = 1, border = 'top', title = ' Search Tickets ', title_pos = 'left' },
        { win = 'preview', height = 0.48, border = 'top', title = ' Preview ', title_pos = 'left' },
      },
    },
    on_show = function(p)
      state.picker = p
      for _, part in ipairs { p.list, p.input, p.preview } do
        if part and part.win and part.win.buf and vim.api.nvim_buf_is_valid(part.win.buf) then
          vim.b[part.win.buf].panel_zone = 'right'
          vim.b[part.win.buf].panel_type = 'jira'
        end
      end
      local lwin = p.list and p.list.win and p.list.win.win
      if lwin and vim.api.nvim_win_is_valid(lwin) then
        vim.wo[lwin].number = false
        vim.wo[lwin].relativenumber = false
        vim.wo[lwin].statuscolumn = ''
        vim.wo[lwin].foldcolumn = '0'
        vim.wo[lwin].fillchars = 'eob: '
        vim.wo[lwin].cursorline = true
        vim.wo[lwin].scrolloff = 3
        local last_lwin_w = vim.api.nvim_win_get_width(lwin)
        local resize_grp = vim.api.nvim_create_augroup('UserJiraExplorerResize', { clear = true })
        vim.api.nvim_create_autocmd('WinResized', {
          group = resize_grp,
          callback = function()
            if not (picker_alive(p) and vim.api.nvim_win_is_valid(lwin)) then
              pcall(vim.api.nvim_del_augroup_by_id, resize_grp)
              return
            end
            local wins = vim.v.event and vim.v.event.windows or {}
            if not vim.tbl_contains(wins, lwin) then
              return
            end
            local cur_w = vim.api.nvim_win_get_width(lwin)
            if cur_w == last_lwin_w then
              return
            end
            last_lwin_w = cur_w
            vim.schedule(function()
              if picker_alive(p) and vim.api.nvim_win_is_valid(lwin) then
                update_list_winbar(p)
                if not state.in_preview_edit then
                  p:find()
                end
              end
            end)
          end,
        })
      end
      update_list_winbar(p)
      p:focus 'list'
      fetch_expanded_branches(false)
      if _G.RightPanel and _G.RightPanel.ensure_precedence then
        vim.schedule(function()
          _G.RightPanel.ensure_precedence()
          if picker_alive(p) then
            update_list_winbar(p)
            local rw = p.layout and p.layout.root and p.layout.root.win
            if rw and vim.api.nvim_win_is_valid(rw) then
              p.layout._last_sync_w = vim.api.nvim_win_get_width(rw)
              p.layout._last_sync_h = vim.api.nvim_win_get_height(rw)
            end
          end
          pcall(function()
            require('lualine').refresh()
          end)
        end)
      end
    end,
    on_close = function()
      state.picker = nil
    end,
    actions = {
      jira_open_search = open_search,
      jira_close_search = close_search,
      jira_escape = function(p)
        local input_vis = p.layout and not p.layout:is_hidden 'input'
        local has_q = p.input and p.input.get and p.input:get() ~= ''
        if input_vis or has_q then
          close_search(p)
        elseif state.project_mode then
          state.project_mode = false
          refresh_picker_list()
        end
      end,
      jira_open_or_expand = function(p)
        local item = p:current()
        if not item or item.is_header then
          return
        end
        if item.is_project then
          switch_project(item.project_key, item.project_name)
          return
        end
        if item.is_branch then
          local next_exp = not state.branch_expanded[item.branch_id]
          state.branch_expanded[item.branch_id] = next_exp
          if next_exp then
            fetch_branch(item.branch_id, false)
          else
            refresh_picker_list()
          end
          return
        end
        if item.is_project_fold then
          local cur = state.project_fold_expanded[item.project_fold_id]
          if cur == nil then
            cur = true
          end
          state.project_fold_expanded[item.project_fold_id] = not cur
          refresh_picker_list()
          return
        end
        if item.is_group then
          if not item.key then
            local cur = state.group_expanded[item.group_id]
            if cur == nil then
              cur = true
            end
            state.group_expanded[item.group_id] = not cur
            refresh_picker_list()
            return
          end
          if item.has_children and not item.expanded then
            state.group_expanded[item.group_id] = true
            refresh_picker_list()
            return
          end
          -- Expanded (or childless) Epic group header: fall through to open/edit in preview!
        end
        if item.has_children and not item.expanded then
          state.expanded[item.key] = true
          refresh_picker_list()
          return
        end
        if p.layout and p.layout:is_hidden 'preview' then
          p:toggle 'preview'
        end
        if state.detail_cache[item.key] then
          fetch_transitions(item.key)
          enter_preview_browse(p, item, state.detail_cache[item.key], 1)
        else
          fetch_ticket_detail(item, function(detail)
            if picker_alive(p) then
              enter_preview_browse(p, item, detail, 1)
            end
          end)
        end
      end,
      jira_climb_or_projects = function(p)
        if state.project_mode then
          state.project_mode = false
          refresh_picker_list()
          return
        end
        local item = p:current()
        if not item then
          return
        end
        if item.is_branch then
          if state.branch_expanded[item.branch_id] then
            state.branch_expanded[item.branch_id] = false
            refresh_picker_list()
          else
            enter_project_mode()
          end
          return
        end
        if item.is_project_fold then
          local cur = state.project_fold_expanded[item.project_fold_id]
          if cur == nil then
            cur = true
          end
          if cur then
            state.project_fold_expanded[item.project_fold_id] = false
            refresh_picker_list()
          elseif item.branch_id then
            jump_list_to_match(p, function(it) return it.is_branch and it.branch_id == item.branch_id end)
          end
          return
        end
        if item.is_group then
          local cur = state.group_expanded[item.group_id]
          if cur == nil then
            cur = true
          end
          if cur and item.has_children then
            state.group_expanded[item.group_id] = false
            refresh_picker_list()
          elseif item.project_fold_id and jump_list_to_match(p, function(it) return it.is_project_fold and it.project_fold_id == item.project_fold_id end) then
            return
          elseif item.branch_id then
            jump_list_to_match(p, function(it) return it.is_branch and it.branch_id == item.branch_id end)
          end
          return
        end
        if item.has_children and item.expanded then
          state.expanded[item.key] = false
          refresh_picker_list()
          return
        end
        if item.parent and jump_list_to_match(p, function(it) return it.key == item.parent end) then
          return
        end
        if item.group_id and jump_list_to_match(p, function(it) return it.is_group and it.group_id == item.group_id end) then
          return
        end
        if item.project_fold_id and jump_list_to_match(p, function(it) return it.is_project_fold and it.project_fold_id == item.project_fold_id end) then
          return
        end
        if item.branch_id then
          jump_list_to_match(p, function(it) return it.is_branch and it.branch_id == item.branch_id end)
        end
      end,
      jira_browser = action_open_browser,
      jira_new_local = function()
        require('utils.jira-local').prompt_create(function()
          state.branch_expanded.my_tasks = true
          state.project_fold_expanded['my_tasks::proj::LOCAL'] = true
          fetch_branch('local_tasks', true)
        end)
      end,
      jira_new_issue = function()
        ensure_jira_loaded()
        require('jira.create').open(state.project_key)
      end,
      jira_delete_local = function(p)
        local item = p:current()
        if item and item.is_local and item.key then
          require('utils.jira-local').prompt_delete(item.key, function()
            state.detail_cache[item.key] = nil
            fetch_branch('local_tasks', true)
          end)
        end
      end,
      jira_custom_jql = function()
        vim.ui.input({ prompt = 'JQL Query: ', default = state.custom_jql or '' }, function(q)
          if q == nil then
            return
          end
          q = vim.trim(q)
          state.custom_jql = q ~= '' and q or nil
          if state.custom_jql then
            state.branch_expanded.jql = true
            fetch_branch('jql', true)
          else
            refresh_picker_list()
          end
        end)
      end,
      jira_sort_1 = function()
        M.set_sort 'task'
      end,
      jira_sort_2 = function()
        M.set_sort 'priority'
      end,
      jira_sort_3 = function()
        M.set_sort 'age'
      end,
      jira_sort_4 = function()
        M.set_sort 'assignee'
      end,
      jira_sort_5 = function()
        M.set_sort 'status'
      end,
      jira_sort_menu = function()
        local choices = {}
        for i, col in ipairs(COLUMNS) do
          local arrow = ''
          if state.sort and state.sort.id == col.id then
            arrow = state.sort.desc and ' (currently ↓, flip to ↑)' or ' (currently ↑, flip to ↓)'
          end
          table.insert(choices, {
            id = col.id,
            label = ('[%d] %s%s'):format(i, col.menu or col.label, arrow),
          })
        end
        vim.ui.select(choices, {
          prompt = 'Sort tasks by column',
          format_item = function(it)
            return it.label
          end,
        }, function(choice)
          if choice then
            M.set_sort(choice.id)
          end
        end)
      end,
      jira_group_menu = function()
        local choices = {}
        for _, mode in ipairs(GROUP_MODES) do
          local active = state.group_by == mode and '  ● active' or ''
          table.insert(choices, {
            id = mode,
            label = (GROUP_LABELS[mode] or mode) .. active,
          })
        end
        vim.ui.select(choices, {
          prompt = 'Block / group tasks by',
          format_item = function(it)
            return it.label
          end,
        }, function(choice)
          if choice then
            M.set_group_by(choice.id)
          end
        end)
      end,
      jira_group_cycle = function()
        for i, mode in ipairs(GROUP_MODES) do
          if mode == state.group_by then
            M.set_group_by(GROUP_MODES[(i % #GROUP_MODES) + 1])
            return
          end
        end
        M.set_group_by 'epic'
      end,
      jira_help = function()
        open_help_popup()
      end,
      jira_refresh = function()
        M.refresh()
      end,
      jira_close_panel = function(p)
        if state.project_mode then
          state.project_mode = false
          refresh_picker_list()
          return
        end
        if _G.RightPanel and _G.RightPanel.close_and_focus_editor then
          _G.RightPanel.close_and_focus_editor()
        else
          p:close()
        end
      end,
    },
    win = {
      preview = {
        keys = {
          ['<Esc>'] = false,
          ['q'] = false,
          ['i'] = false,
        },
      },
      input = {
        keys = {
          ['<Esc>'] = { 'jira_close_search', mode = { 'n' } },
          [resize_left] = { expand_panel, mode = { 'i', 'n' }, desc = 'Expand Jira Panel' },
          [resize_right] = { shrink_panel, mode = { 'i', 'n' }, desc = 'Shrink Jira Panel' },
        },
      },
      list = {
        keys = {
          ['/'] = 'jira_open_search',
          ['i'] = 'jira_open_search',
          ['<Esc>'] = 'jira_escape',
          ['l'] = { 'jira_open_or_expand', desc = 'Expand / Browse Preview' },
          ['<CR>'] = { 'jira_open_or_expand', desc = 'Expand / Browse Preview' },
          ['h'] = { 'jira_climb_or_projects', desc = 'Collapse / Climb / Switch Project' },
          ['p'] = 'toggle_preview',
          ['n'] = { 'jira_new_local', desc = 'New Local Ticket' },
          ['N'] = { 'jira_new_issue', desc = 'New Jira Issue' },
          ['d'] = { 'jira_delete_local', desc = 'Delete Local Ticket' },
          ['o'] = { 'jira_browser', desc = 'Open in Browser' },
          ['gx'] = { 'jira_browser', desc = 'Open in Browser' },
          ['J'] = { 'jira_custom_jql', desc = 'Custom JQL' },
          ['1'] = { 'jira_sort_1', desc = 'Sort by Task' },
          ['2'] = { 'jira_sort_2', desc = 'Sort by Priority' },
          ['3'] = { 'jira_sort_3', desc = 'Sort by Age' },
          ['4'] = { 'jira_sort_4', desc = 'Sort by Assignee' },
          ['5'] = { 'jira_sort_5', desc = 'Sort by Status' },
          ['s'] = { 'jira_sort_menu', desc = 'Sort Column Menu' },
          ['b'] = { 'jira_group_menu', desc = 'Block / Group By Menu' },
          ['B'] = { 'jira_group_cycle', desc = 'Cycle Block / Group Mode' },
          ['?'] = { 'jira_help', desc = 'Jira Help' },
          ['r'] = { 'jira_refresh', desc = 'Refresh' },
          ['q'] = 'jira_close_panel',
          [resize_left] = { expand_panel, mode = { 'n' }, desc = 'Expand Jira Panel' },
          [resize_right] = { shrink_panel, mode = { 'n' }, desc = 'Shrink Jira Panel' },
        },
      },
    },
  }

  state.picker = picker
end

function M.open(project_key)
  if project_key and project_key ~= '' then
    open_with_project(project_key)
    return
  end
  require('utils.jira-picker').with_target_project(function(p)
    open_with_project(p)
  end)
end

function M.set_sort(col_id, desc)
  if state.sort and state.sort.id == col_id and desc == nil then
    state.sort.desc = not state.sort.desc
  else
    state.sort = { id = col_id, desc = desc == true }
  end
  refresh_picker_list()
end

function M.set_group_by(mode)
  if not GROUP_LABELS[mode] then
    return
  end
  state.group_by = mode
  refresh_picker_list()
end

-- Test helpers for headless verification
function M._set_test_state(patch)
  for k, v in pairs(patch or {}) do
    state[k] = v
  end
end

return M
