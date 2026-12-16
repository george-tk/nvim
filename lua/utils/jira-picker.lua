-- lua/utils/jira-picker.lua
-- Multi-project discovery, state management, and Snacks.picker integration for letieu/jira.nvim

local M = {}

M.STATE_FILE = vim.fn.stdpath('state') .. '/jira_active_projects.json'
M.CACHE_FILE = vim.fn.stdpath('state') .. '/jira_projects_cache.json'
M.COMPLETED_WINDOW_DAYS = 14
local board_id_cache = {} -- project_key -> number | false (no agile board)
M.BOARD_STATUS_ORDER = {
  ['Kanban: 28Oct-9Dec'] = 1,
  ['To Do'] = 2,
  ['In Progress'] = 3,
  ['Review'] = 4,
  ['Confirm working in PRD'] = 5,
  ['Done'] = 6,
  ['Closed'] = 7,
}

local cached_active_projects = nil

--- Load active project keys from state file
---@return string[]
function M.get_active_projects()
  if cached_active_projects then
    return cached_active_projects
  end

  if vim.fn.filereadable(M.STATE_FILE) == 1 then
    local f = io.open(M.STATE_FILE, 'r')
    if f then
      local content = f:read('*a')
      f:close()
      local ok, data = pcall(vim.json.decode, content)
      if ok and type(data) == 'table' then
        cached_active_projects = data
        return data
      end
    end
  end

  cached_active_projects = {}
  return cached_active_projects
end

--- Save active project keys to state file
---@param keys string[]
function M.set_active_projects(keys)
  cached_active_projects = keys
  local dir = vim.fn.fnamemodify(M.STATE_FILE, ':h')
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, 'p')
  end

  local f = io.open(M.STATE_FILE, 'w')
  if f then
    f:write(vim.json.encode(keys))
    f:close()
  end
end

--- Resolve HTTP auth curl config stdin for Jira REST API using jira.nvim auth
---@return string|nil auth_stdin, string|nil base_url, string|nil err
function M.get_request_auth()
  local ok_auth, auth_mod = pcall(require, 'jira.common.auth')
  if not ok_auth then
    return nil, nil, 'jira.nvim is not loaded'
  end

  local auth = auth_mod.get_auth()
  local base = (auth.base or ''):gsub('/+$', '')
  if base == '' then
    return nil, nil, 'Missing Jira base URL. Please run :Jira auth login'
  end

  local auth_header
  if auth_mod.is_bearer(auth.type) then
    if not auth.token or auth.token == '' then
      return nil, nil, 'Missing Jira token. Please run :Jira auth login'
    end
    auth_header = 'Authorization: Bearer ' .. auth.token
  else
    if not auth.email or auth.email == '' or not auth.token or auth.token == '' then
      return nil, nil, 'Missing Jira email or API token. Please run :Jira auth login'
    end
    local encoded = vim.base64.encode(auth.email .. ':' .. auth.token)
    auth_header = 'Authorization: Basic ' .. encoded
  end

  local escaped = auth_header:gsub('\\', '\\\\'):gsub('"', '\\"')
  return 'header = "' .. escaped .. '"\n', base, nil
end
local get_request_auth = M.get_request_auth

local function non_nil(value)
  if value == vim.NIL or type(value) == 'userdata' then
    return nil
  end
  return value
end

local function parse_jira_time(value)
  value = non_nil(value)
  if not value or value == '' then
    return nil
  end

  local year, month, day, hour, minute, second = value:match('^(%d+)%-(%d+)%-(%d+)T(%d+):(%d+):(%d+)')
  if not year then
    return nil
  end

  local tz_offset
  if value:match('Z$') then
    tz_offset = 0
  else
    local sign, offset_hour, offset_minute = value:match('([+-])(%d%d):?(%d%d)$')
    if not sign then
      return nil
    end
    tz_offset = (sign == '-' and -1 or 1) * (tonumber(offset_hour) * 3600 + tonumber(offset_minute) * 60)
  end

  local local_ts = os.time({
    year = tonumber(year),
    month = tonumber(month),
    day = tonumber(day),
    hour = tonumber(hour),
    min = tonumber(minute),
    sec = tonumber(second),
  })
  if not local_ts then
    return nil
  end
  local lsign, lh, lm = tostring(os.date('%z', local_ts)):match('^([+-])(%d%d)(%d%d)$')
  local local_offset = lsign and ((lsign == '-' and -1 or 1) * (tonumber(lh) * 3600 + tonumber(lm) * 60)) or 0
  return local_ts + local_offset - tz_offset
end

local function status_category(issue)
  local f = non_nil(issue.fields) or {}
  local status = non_nil(f.status)
  local category = status and non_nil(status.statusCategory)
  return (category and non_nil(category.name)) or ''
end

local function issue_type_name(issue)
  local f = non_nil(issue.fields) or {}
  local issue_type = non_nil(f.issuetype)
  return (issue_type and non_nil(issue_type.name)) or ''
end

local function is_recent_completed(issue)
  if status_category(issue) ~= 'Done' then
    return true
  end

  local f = non_nil(issue.fields) or {}
  local latest = 0
  for _, key in ipairs({ 'statuscategorychangedate', 'resolutiondate', 'updated' }) do
    local timestamp = parse_jira_time(f[key])
    if timestamp and timestamp > latest then
      latest = timestamp
    end
  end

  return latest >= os.time() - (M.COMPLETED_WINDOW_DAYS * 24 * 60 * 60)
end

local function filter_work_issues(issues)
  local filtered = {}
  for _, issue in ipairs(issues) do
    local issue_type = issue_type_name(issue)
    if issue_type ~= 'Epic' and issue_type ~= 'Subtask' and is_recent_completed(issue) then
      table.insert(filtered, issue)
    end
  end
  return filtered
end

local function priority_rank(priority)
  local p = (priority or ''):lower()
  if p == 'highest' then return 1 end
  if p == 'high' then return 2 end
  if p == 'medium' then return 3 end
  if p == 'low' then return 4 end
  if p == 'lowest' then return 5 end
  return 6
end

local function status_rank(status)
  return M.BOARD_STATUS_ORDER[status or ''] or 99
end

local function request_agile_page(base, auth_stdin, endpoint, start_at, callback)
  local fields = 'summary,status,assignee,priority,parent,issuetype,labels,created,updated,statuscategorychangedate,resolutiondate,timespent,timeoriginalestimate'
  local url = base .. endpoint .. '?startAt=' .. start_at .. '&maxResults=100&fields=' .. fields
  local cmd = {
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-H', 'Content-Type: application/json',
    '-K', '-',
    url,
  }

  vim.system(cmd, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code ~= 0 or not obj.stdout or obj.stdout == '' then
        callback(nil, 'Failed to fetch Jira Agile issues (curl exit ' .. tostring(obj.code) .. ')')
        return
      end

      local ok, data = pcall(vim.json.decode, obj.stdout)
      if not ok or type(data) ~= 'table' then
        callback(nil, 'Invalid JSON response from Jira Agile endpoint')
        return
      end

      if data.errorMessages and #data.errorMessages > 0 then
        callback(nil, table.concat(data.errorMessages, '\n'))
        return
      end

      callback(data, nil)
    end)
  end)
end

local function agile_endpoint(board_id, kind)
  if kind == 'backlog' then
    return '/rest/agile/1.0/board/' .. tostring(board_id) .. '/backlog'
  end
  return '/rest/agile/1.0/board/' .. tostring(board_id) .. '/issue'
end

--- Dynamically discover and cache the primary Agile board ID for a Jira project.
---@param project_key string
---@param callback fun(board_id: number|nil, err: string|nil)
---@param force? boolean
function M.resolve_board_id(project_key, callback, force)
  if not project_key or project_key == '' then
    callback(nil, 'Missing Jira project key')
    return
  end
  if not force and board_id_cache[project_key] ~= nil then
    local cached = board_id_cache[project_key]
    callback(cached ~= false and cached or nil, nil)
    return
  end

  local auth_stdin, base, err = get_request_auth()
  if err then
    callback(nil, err)
    return
  end

  local url = base .. '/rest/agile/1.0/board?projectKeyOrId=' .. project_key .. '&maxResults=50'
  vim.system({
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-K', '-',
    url,
  }, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code ~= 0 or not obj.stdout or obj.stdout == '' then
        callback(nil, 'Failed to discover Agile boards for ' .. project_key)
        return
      end
      local ok, data = pcall(vim.json.decode, obj.stdout)
      if not ok or type(data) ~= 'table' or type(data.values) ~= 'table' then
        board_id_cache[project_key] = false
        callback(nil, nil)
        return
      end

      local chosen = nil
      for _, b in ipairs(data.values) do
        local loc = non_nil(b.location)
        local loc_key = type(loc) == 'table' and non_nil(loc.projectKey) or nil
        if b.id and (loc_key == project_key) and (b.type == 'kanban' or b.type == 'scrum') then
          chosen = tonumber(b.id)
          break
        end
      end
      if not chosen then
        for _, b in ipairs(data.values) do
          if b.id and (b.type == 'kanban' or b.type == 'scrum') then
            chosen = tonumber(b.id)
            break
          end
        end
      end
      if not chosen and data.values[1] and data.values[1].id then
        chosen = tonumber(data.values[1].id)
      end

      board_id_cache[project_key] = chosen or false
      callback(chosen, nil)
    end)
  end)
end

function M.clear_board_cache(project_key)
  if project_key then
    board_id_cache[project_key] = nil
  else
    board_id_cache = {}
  end
end

function M._set_board_id_cache(project_key, board_id)
  board_id_cache[project_key] = board_id
end

local function fetch_endpoint(base, auth_stdin, endpoint, callback)
  local all = {}
  local function fetch_page(start_at)
    request_agile_page(base, auth_stdin, endpoint, start_at, function(data, page_err)
      if page_err then
        callback({}, page_err)
        return
      end

      local issues = non_nil(data.issues) or {}
      for _, issue in ipairs(issues) do
        table.insert(all, issue)
      end

      local total = tonumber(data.total) or #all
      if data.isLast == true or #issues == 0 or #all >= total then
        callback(all, nil)
        return
      end

      fetch_page(#all)
    end)
  end

  fetch_page(0)
end

local function fetch_jql_board_fallback(project_key, callback)
  local ok_api, api = pcall(require, 'jira.jira-api.api')
  if not ok_api or not api then
    callback({}, 'No Agile board found for ' .. project_key)
    return
  end
  local jql = ('project = "%s" AND statusCategory != Done ORDER BY updated DESC'):format(project_key)
  local fields = {
    'summary', 'status', 'assignee', 'priority', 'parent', 'issuetype',
    'labels', 'created', 'updated', 'statuscategorychangedate', 'resolutiondate',
    'timespent', 'timeoriginalestimate',
  }
  api.search_issues(jql, nil, 200, fields, function(result, err)
    vim.schedule(function()
      if err then
        callback({}, err)
        return
      end
      local issues = (result and type(result.issues) == 'table') and result.issues or {}
      callback(filter_work_issues(issues), nil)
    end)
  end, project_key)
end

local function fetch_agile_issues(kind, project_key, callback)
  local auth_stdin, base, err = get_request_auth()
  if err then
    callback({}, err)
    return
  end

  M.resolve_board_id(project_key, function(board_id, resolve_err)
    if resolve_err then
      callback({}, resolve_err)
      return
    end

    if not board_id then
      if kind == 'backlog' then
        callback({}, 'No Agile backlog for ' .. tostring(project_key))
      else
        fetch_jql_board_fallback(project_key, callback)
      end
      return
    end

    if kind == 'backlog' then
      fetch_endpoint(base, auth_stdin, agile_endpoint(board_id, 'backlog'), function(issues, fetch_err)
        if fetch_err then
          callback({}, fetch_err)
          return
        end
        callback(filter_work_issues(issues), nil)
      end)
      return
    end

    fetch_endpoint(base, auth_stdin, agile_endpoint(board_id, 'issue'), function(board_issues, board_err)
      if board_err then
        callback({}, board_err)
        return
      end

      fetch_endpoint(base, auth_stdin, agile_endpoint(board_id, 'backlog'), function(backlog_issues, backlog_err)
        if backlog_err then
          -- Kanban boards without a separate backlog return 400 on /backlog; show all board issues
          callback(filter_work_issues(board_issues), nil)
          return
        end

        local backlog_keys = {}
        for _, issue in ipairs(backlog_issues) do
          backlog_keys[issue.key] = true
        end

        local on_board = {}
        for _, issue in ipairs(board_issues) do
          if not backlog_keys[issue.key] then
            table.insert(on_board, issue)
          end
        end

        callback(filter_work_issues(on_board), nil)
      end)
    end)
  end)
end

local function to_board_issue(issue)
  local f = non_nil(issue.fields) or {}
  local status = non_nil(f.status)
  local parent = non_nil(f.parent)
  local epic = non_nil(f.epic)
  local priority = non_nil(f.priority)
  local assignee = non_nil(f.assignee)
  local issuetype = non_nil(f.issuetype)
  local labels = non_nil(f.labels)
  local parent_key = (parent and non_nil(parent.key)) or (epic and non_nil(epic.key)) or nil
  local parent_summary = (parent and parent.fields and non_nil(parent.fields.summary))
    or (epic and (non_nil(epic.name) or non_nil(epic.summary)))
    or nil
  return {
    key = issue.key,
    summary = non_nil(f.summary) or '',
    status = (status and non_nil(status.name)) or 'Unknown',
    parent = parent_key,
    parent_summary = parent_summary,
    priority = (priority and non_nil(priority.name)) or 'None',
    assignee = (assignee and (non_nil(assignee.displayName) or non_nil(assignee.name))) or 'Unassigned',
    time_spent = non_nil(f.timespent),
    time_estimate = non_nil(f.timeoriginalestimate),
    type = (issuetype and non_nil(issuetype.name)) or 'Task',
    created = non_nil(f.created),
    labels = (type(labels) == 'table') and labels or {},
  }
end

--- Fetch all accessible Jira projects via REST API (with local disk cache)
---@param callback fun(projects: table[], err: string|nil)
---@param force_refresh? boolean
function M.fetch_all_projects(callback, force_refresh)
  if not force_refresh and vim.fn.filereadable(M.CACHE_FILE) == 1 then
    local f = io.open(M.CACHE_FILE, 'r')
    if f then
      local content = f:read('*a')
      f:close()
      local ok, cached = pcall(vim.json.decode, content)
      if ok and type(cached) == 'table' and #cached > 0 then
        callback(cached, nil)
        return
      end
    end
  end

  local auth_stdin, base, err = get_request_auth()
  if err then
    callback({}, err)
    return
  end

  local api_version = '3'
  local ok_cfg, cfg = pcall(require, 'jira.common.config')
  if ok_cfg and cfg.options and cfg.options.jira and cfg.options.jira.api_version then
    api_version = tostring(cfg.options.jira.api_version)
  end

  local url = base .. '/rest/api/' .. api_version .. '/project'
  local cmd = {
    'curl', '-s', '-L', '--max-time', '10',
    '-H', 'Accept: application/json',
    '-H', 'Content-Type: application/json',
    '-K', '-',
    url,
  }

  vim.system(cmd, { text = true, stdin = auth_stdin }, function(obj)
    vim.schedule(function()
      if obj.code ~= 0 or not obj.stdout or obj.stdout == '' then
        callback({}, 'Failed to fetch projects from Jira (curl exit ' .. tostring(obj.code) .. ')')
        return
      end

      local ok_json, data = pcall(vim.json.decode, obj.stdout)
      if not ok_json or type(data) ~= 'table' then
        callback({}, 'Invalid JSON response from Jira project endpoint')
        return
      end

      -- If Jira returns errorMessages table
      if data.errorMessages and #data.errorMessages > 0 then
        callback({}, table.concat(data.errorMessages, '\n'))
        return
      end

      local projects = {}
      for _, p in ipairs(data) do
        if p and p.key then
          table.insert(projects, {
            key = p.key,
            name = p.name or p.key,
            id = p.id,
            category = p.projectCategory and p.projectCategory.name or nil,
          })
        end
      end

      table.sort(projects, function(a, b) return a.key < b.key end)

      -- Write to disk cache
      if #projects > 0 then
        local cache_dir = vim.fn.fnamemodify(M.CACHE_FILE, ':h')
        if vim.fn.isdirectory(cache_dir) == 0 then
          vim.fn.mkdir(cache_dir, 'p')
        end
        local cf = io.open(M.CACHE_FILE, 'w')
        if cf then
          cf:write(vim.json.encode(projects))
          cf:close()
        end
      end

      callback(projects, nil)
    end)
  end)
end

--- Open multi-select project picker using Snacks.picker
---@param on_selected? fun(keys: string[])
function M.select_projects(on_selected)
  local ok_snacks, Snacks = pcall(require, 'snacks')
  if not ok_snacks or not Snacks.picker then
    vim.notify('Snacks.picker is required for Jira project selection', vim.log.levels.ERROR)
    return
  end

  M.fetch_all_projects(function(all_projects, err)
    if err and (#all_projects == 0) then
      vim.notify('Jira: ' .. err, vim.log.levels.WARN, { title = 'Jira Projects' })
      -- Fallback: prompt for manual project keys
      vim.ui.input({ prompt = 'Enter Jira Project Keys (comma separated): ' }, function(input)
        if input and input ~= '' then
          local keys = {}
          for k in input:gmatch('[%w_-]+') do
            table.insert(keys, k:upper())
          end
          if #keys > 0 then
            M.set_active_projects(keys)
            vim.notify('Active Jira projects set: ' .. table.concat(keys, ', '), vim.log.levels.INFO)
            if on_selected then on_selected(keys) end
          end
        end
      end)
      return
    end

    local current_active = M.get_active_projects()
    local selected_map = {}
    for _, k in ipairs(current_active) do
      selected_map[k] = true
    end

    local items = {}
    for _, p in ipairs(all_projects) do
      table.insert(items, {
        key = p.key,
        name = p.name,
        category = p.category,
        text = p.key .. ' ' .. p.name .. (p.category and (' ' .. p.category) or ''),
      })
    end

    local function toggle_item(picker, item)
      local current = item or (picker and picker.current and picker:current())
      if not current or not current.key then return end
      selected_map[current.key] = not selected_map[current.key]
      if picker and picker.list and picker.list.update then
        picker.list:update({ force = true })
      elseif picker and picker.update then
        picker:update({ force = true })
      end
    end

    local function refresh_projects(picker)
      if picker and picker.close then
        picker:close()
      end
      M.fetch_all_projects(function()
        M.select_projects(on_selected)
      end, true)
    end

    local function toggle_bottom()
      vim.cmd('stopinsert')
      if _G.BottomPanel and _G.BottomPanel.toggle_active then
        _G.BottomPanel.toggle_active()
      end
    end

    Snacks.picker({
      title = 'Jira Projects — M-x / C-x Toggle · M-r Refresh · M-l / <CR> Save',
      items = items,
      layout = {
        preset = 'default',
      },
      actions = {
        toggle_project = toggle_item,
        refresh_projects = refresh_projects,
        toggle_bottom = toggle_bottom,
      },
      win = {
        input = {
          keys = {
            ['<M-x>'] = { 'toggle_project', mode = { 'i', 'n' }, desc = 'Toggle Project' },
            ['<C-x>'] = { 'toggle_project', mode = { 'i', 'n' }, desc = 'Toggle Project' },
            ['<M-Space>'] = { 'toggle_project', mode = { 'i', 'n' }, desc = 'Toggle Project' },
            ['<C-Space>'] = { 'toggle_project', mode = { 'i', 'n' }, desc = 'Toggle Project' },
            ['<M-r>'] = { 'refresh_projects', mode = { 'i', 'n' }, desc = 'Refresh Projects' },
            ['<C-j>'] = { 'toggle_bottom', mode = { 'i', 'n' } },
          },
        },
        list = {
          keys = {
            ['<Space>'] = { 'toggle_project', mode = { 'n' }, desc = 'Toggle Project' },
            ['x'] = { 'toggle_project', mode = { 'n' }, desc = 'Toggle Project' },
            ['<M-x>'] = { 'toggle_project', mode = { 'n' }, desc = 'Toggle Project' },
            ['<C-x>'] = { 'toggle_project', mode = { 'n' }, desc = 'Toggle Project' },
            ['r'] = { 'refresh_projects', mode = { 'n' }, desc = 'Refresh Projects' },
            ['<M-r>'] = { 'refresh_projects', mode = { 'n' }, desc = 'Refresh Projects' },
            ['<C-j>'] = { 'toggle_bottom', mode = { 'n' } },
          },
        },
      },
      format = function(item)
        local is_checked = selected_map[item.key] == true
        local check_str = is_checked and ' [x] ' or ' [ ] '
        local check_hl = is_checked and 'DiagnosticOk' or 'Comment'
        return {
          { check_str, check_hl },
          { string.format('%-8s', item.key), 'Special' },
          { ' ' .. item.name, 'Normal' },
          item.category and { ' (' .. item.category .. ')', 'Comment' } or { '' },
        }
      end,
      confirm = function(picker, item)
        picker:close()

        local final_keys = {}
        for _, it in ipairs(items) do
          if selected_map[it.key] then
            table.insert(final_keys, it.key)
          end
        end

        -- If nothing explicitly checked, take item currently under cursor
        if #final_keys == 0 and item and item.key then
          table.insert(final_keys, item.key)
        end

        M.set_active_projects(final_keys)
        vim.notify('Active Jira projects set: ' .. (#final_keys > 0 and table.concat(final_keys, ', ') or 'None'), vim.log.levels.INFO)
        if on_selected then
          on_selected(final_keys)
        end
      end,
    })
  end)
end

--- Execute action with a single target project (1-vs-many routing gate)
---@param action_fn fun(project_key: string)
function M.with_target_project(action_fn)
  local active = M.get_active_projects()

  if #active == 1 then
    action_fn(active[1])
    return
  end

  if #active > 1 then
    local items = {}
    for _, k in ipairs(active) do
      table.insert(items, { key = k, text = k })
    end

    local ok_snacks, Snacks = pcall(require, 'snacks')
    if ok_snacks and Snacks.picker then
      Snacks.picker({
        title = 'Select Jira Project',
        items = items,
        layout = { preset = 'select' },
        format = function(item)
          return {
            { '  ', 'Special' },
            { item.key, 'Title' },
          }
        end,
        confirm = function(picker, item)
          picker:close()
          if item and item.key then
            action_fn(item.key)
          end
        end,
      })
      return
    end

    vim.ui.select(active, { prompt = 'Select Jira Project: ' }, function(choice)
      if choice then action_fn(choice) end
    end)
    return
  end

  -- If 0 projects selected, prompt project selection first
  vim.notify('No active Jira projects selected. Please select your projects.', vim.log.levels.WARN, { title = 'Jira' })
  M.select_projects(function(keys)
    if #keys > 0 then
      action_fn(keys[1])
    end
  end)
end

local function issue_item_compare(a, b)
  local priority_a = priority_rank(a.priority)
  local priority_b = priority_rank(b.priority)
  if priority_a ~= priority_b then
    return priority_a < priority_b
  end
  return a.key < b.key
end

local function board_item_compare(a, b)
  local status_a = status_rank(a.status)
  local status_b = status_rank(b.status)
  if status_a ~= status_b then
    return status_a < status_b
  end
  return issue_item_compare(a, b)
end

function M.get_kanban_issues(kind, project_key, callback)
  if type(project_key) == 'function' then
    callback = project_key
    local active = M.get_active_projects()
    project_key = active[1]
  end
  fetch_agile_issues(kind, project_key, function(raw_issues, err)
    if err then
      callback(nil, err)
      return
    end

    local issues = {}
    for _, issue in ipairs(raw_issues) do
      table.insert(issues, to_board_issue(issue))
    end
    table.sort(issues, board_item_compare)
    callback(issues, nil)
  end)
end

--- Prompt for an issue key (or inspect word under cursor) and open issue details
function M.show_issue_details()
  local cword = vim.fn.expand('<cword>')
  local default_key = ''
  if cword and cword:match('^%a[%a%d]+%-%d+$') then
    default_key = cword:upper()
  end

  vim.ui.input({ prompt = 'Open Jira Issue: ', default = default_key }, function(input)
    if input and input ~= '' then
      local key = input:upper():match('[%a%d]+%-%d+') or input:upper()
      require('jira.issue').open(key)
    end
  end)
end

return M
