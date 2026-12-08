-- lua/utils/jira-local.lua
-- Global personal local tickets (LOCAL-1, LOCAL-2, ...) merged into Jira "My Tasks"
-- with full parity: status transitions, creation age, Markdown description, and comments.

local M = {}

M.DATA_FILE = vim.fn.stdpath('data') .. '/jira-local.json'
M.STATUSES = { 'To Do', 'In Progress', 'Blocked', 'Done' }
M.PRIORITIES = { 'Medium', 'High', 'Highest', 'Low' }
M.TYPES = { 'Task', 'Bug', 'Story' }

local store_corrupt = false

local function load_store()
  if vim.fn.filereadable(M.DATA_FILE) == 0 then
    store_corrupt = false
    return { next_id = 1, tickets = {} }
  end
  local ok, lines = pcall(vim.fn.readfile, M.DATA_FILE)
  local ok_json, data = false, nil
  if ok and lines and #lines > 0 then
    ok_json, data = pcall(vim.json.decode, table.concat(lines, '\n'))
  end
  if not ok or not lines or #lines == 0 or not ok_json or type(data) ~= 'table' then
    if not store_corrupt then
      store_corrupt = true
      local backup = M.DATA_FILE .. '.corrupt.' .. tostring(os.time())
      pcall(vim.uv.fs_copyfile, M.DATA_FILE, backup)
      vim.notify(
        'Corrupt local tickets file backed up to ' .. backup .. '; writes disabled until fixed.',
        vim.log.levels.ERROR,
        { title = 'Jira Local' }
      )
    end
    return { next_id = 1, tickets = {} }
  end
  store_corrupt = false
  data.next_id = tonumber(data.next_id) or 1
  data.tickets = type(data.tickets) == 'table' and data.tickets or {}
  return data
end

local function save_store(data)
  if store_corrupt then
    vim.notify('Refusing to overwrite corrupt local tickets file: ' .. M.DATA_FILE, vim.log.levels.ERROR, { title = 'Jira Local' })
    return false
  end
  local dir = vim.fn.fnamemodify(M.DATA_FILE, ':h')
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, 'p')
  end
  local tmp = M.DATA_FILE .. '.tmp.' .. tostring(vim.fn.getpid())
  local ok_w, err_w = pcall(vim.fn.writefile, { vim.json.encode(data) }, tmp)
  if not ok_w then
    vim.notify('Failed to write local tickets temp file: ' .. tostring(err_w), vim.log.levels.ERROR, { title = 'Jira Local' })
    return false
  end
  local ok_r, err_r = vim.uv.fs_rename(tmp, M.DATA_FILE)
  if not ok_r then
    pcall(vim.uv.fs_unlink, tmp)
    vim.notify('Failed to save local tickets: ' .. tostring(err_r), vim.log.levels.ERROR, { title = 'Jira Local' })
    return false
  end
  return true
end

function M.is_local_key(key)
  return type(key) == 'string' and key:match('^LOCAL%-%d+$') ~= nil
end

function M.list_active()
  local data = load_store()
  local active = {}
  for _, t in ipairs(data.tickets) do
    if t.status ~= 'Done' then
      table.insert(active, {
        key = t.key,
        summary = t.summary or '',
        status = t.status or 'To Do',
        priority = t.priority or 'Medium',
        assignee = 'Me',
        type = t.type or 'Task',
        created = t.created,
        is_local = true,
        children = {},
        expanded = true,
      })
    end
  end
  return active
end

function M.get(key)
  local data = load_store()
  for _, t in ipairs(data.tickets) do
    if t.key == key then
      return t
    end
  end
  return nil
end

function M.create(summary, opts)
  opts = opts or {}
  local data = load_store()
  local key = 'LOCAL-' .. tostring(data.next_id)
  data.next_id = data.next_id + 1
  local ticket = {
    key = key,
    summary = vim.trim(summary or ''),
    description = opts.description or '',
    status = opts.status or 'To Do',
    priority = opts.priority or 'Medium',
    type = opts.type or 'Task',
    assignee = 'Me',
    created = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    comments = {},
  }
  table.insert(data.tickets, 1, ticket)
  save_store(data)
  return ticket
end

function M.update(key, patch)
  local data = load_store()
  for _, t in ipairs(data.tickets) do
    if t.key == key then
      for k, v in pairs(patch) do
        t[k] = v
      end
      save_store(data)
      return t
    end
  end
  return nil
end

function M.set_status(key, status)
  return M.update(key, { status = status })
end

function M.add_comment(key, body)
  local data = load_store()
  for _, t in ipairs(data.tickets) do
    if t.key == key then
      t.comments = type(t.comments) == 'table' and t.comments or {}
      table.insert(t.comments, {
        id = tostring(os.time()) .. '-' .. tostring(#t.comments + 1),
        author = 'Me',
        created = os.date('!%Y-%m-%dT%H:%M:%SZ'),
        body = body,
      })
      save_store(data)
      return t
    end
  end
  return nil
end

function M.edit_comment(key, comment_id, body)
  local data = load_store()
  for _, t in ipairs(data.tickets) do
    if t.key == key then
      for _, c in ipairs(t.comments or {}) do
        if c.id == comment_id then
          c.body = body
          c.updated = os.date('!%Y-%m-%dT%H:%M:%SZ')
          save_store(data)
          return t
        end
      end
    end
  end
  return nil
end

function M.delete(key)
  local data = load_store()
  for i, t in ipairs(data.tickets) do
    if t.key == key then
      table.remove(data.tickets, i)
      save_store(data)
      return true
    end
  end
  return false
end

function M.prompt_create(on_created)
  vim.ui.input({ prompt = 'New Local Ticket Summary: ' }, function(summary)
    if not summary or vim.trim(summary) == '' then
      return
    end
    vim.ui.select(M.PRIORITIES, { prompt = 'Priority:' }, function(priority)
      if not priority then
        return
      end
      vim.ui.select(M.TYPES, { prompt = 'Type:' }, function(ttype)
        if not ttype then
          return
        end
        local ticket = M.create(summary, { priority = priority, type = ttype })
        vim.notify('Created local ticket ' .. ticket.key, vim.log.levels.INFO, { title = 'Jira Local' })
        if on_created then
          on_created(ticket)
        end
      end)
    end)
  end)
end

function M.prompt_status(key, on_updated)
  vim.ui.select(M.STATUSES, { prompt = 'Select Status for ' .. key .. ':' }, function(choice)
    if not choice then
      return
    end
    M.set_status(key, choice)
    vim.notify('Updated ' .. key .. ' to ' .. choice, vim.log.levels.INFO, { title = 'Jira Local' })
    if on_updated then
      on_updated(choice)
    end
  end)
end

function M.prompt_delete(key, on_deleted)
  vim.ui.select({ 'No', 'Yes' }, { prompt = 'Delete local ticket ' .. key .. '?' }, function(choice)
    if choice ~= 'Yes' then
      return
    end
    if M.delete(key) then
      vim.notify('Deleted local ticket ' .. key, vim.log.levels.INFO, { title = 'Jira Local' })
      if on_deleted then
        on_deleted()
      end
    end
  end)
end

return M
