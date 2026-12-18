-- lua/utils/layout.lua
-- Unified 3-Zone IDE Layout Engine (Editor | Right Sidebar | Bottom Panel)

local Layout = {}

-------------------------------------------------------------------------------
-- Panel State Tables
-------------------------------------------------------------------------------

local RightPanel = {
  custom_widths = {},
  active_mode = 'explorer', -- 'explorer' | 'dbui' | 'opencode' | 'neogit' | 'dockyard' | 'grugfar' | 'jira'
  has_custom_editor_widths = false,
  has_custom_editor_heights = false,
  has_custom_bottom_widths = false,
}

local BottomPanel = {
  active_mode = 'terminal', -- 'terminal' | 'dbout' | 'qf'
  active_terminal_count = 1,
  custom_height = nil,
  last_dbout_buf = nil,
  dbout_open = false,
  last_qf_buf = nil,
  qf_open = false,
}

local last_editor_win = nil

-------------------------------------------------------------------------------
-- Shared Helpers (Pill Rendering, Focus, Refresh, OpenCode Config)
-------------------------------------------------------------------------------

local lualine_hl_mod = nil

local function get_lualine_hl()
  if lualine_hl_mod == nil then
    local ok, mod = pcall(require, 'lualine.highlight')
    lualine_hl_mod = ok and mod or false
  end
  return lualine_hl_mod or nil
end

--- Resolve mode-aware Lualine pill highlight groups
---@param active_fallback? string
---@param inactive_fallback? string
---@return { active: string, inactive: string, active_cap: string, active_num: string }
function Layout.get_pill_highlights(active_fallback, inactive_fallback)
  local res = {
    active = active_fallback or 'BufferRingActive',
    inactive = inactive_fallback or 'BufferRingInactive',
    active_cap = 'LualinePillCapActive_normal',
    active_num = 'LualinePillNumActive_normal',
  }
  local hl = get_lualine_hl()
  if hl and hl.get_mode_suffix then
    local suffix = hl.get_mode_suffix()
    local a_name = 'lualine_a' .. suffix
    if vim.fn.hlexists(a_name) == 1 then
      res.active = a_name
    end
    local b_name = 'lualine_b' .. suffix
    if vim.fn.hlexists(b_name) == 1 then
      res.inactive = b_name
    end
    local cap_name = 'LualinePillCapActive' .. suffix
    if vim.fn.hlexists(cap_name) == 1 then
      res.active_cap = cap_name
    end
    local num_name = 'LualinePillNumActive' .. suffix
    if vim.fn.hlexists(num_name) == 1 then
      res.active_num = num_name
    end
  end
  return res
end

--- Render a rounded Lualine statusline pill from a list of entries
---@param entries { is_active: boolean, is_empty?: boolean, text: string }[]
---@param active_cap? string
---@return string
function Layout.render_pill(entries, active_cap)
  if #entries == 0 then
    return ''
  end
  active_cap = active_cap or Layout.get_pill_highlights().active_cap
  local left_cap_hl = entries[1].is_active and active_cap or 'LualinePillCap'
  local right_cap_hl = entries[#entries].is_active and active_cap or 'LualinePillCap'

  local parts = {}
  for idx, entry in ipairs(entries) do
    table.insert(parts, entry.text)
    if idx < #entries then
      local next_entry = entries[idx + 1]
      if entry.is_empty or next_entry.is_empty or (not entry.is_active and not next_entry.is_active) then
        table.insert(parts, '%#LualinePillSep#|%*')
      end
    end
  end

  return string.format('%%#%s#%%*%s%%#%s#%%*', left_cap_hl, table.concat(parts, ''), right_cap_hl)
end

local function refresh_lualine(invalidate_tracker)
  pcall(function()
    if invalidate_tracker then
      require('utils.terminal-tracker').invalidate()
    end
    require('lualine').refresh()
  end)
end

local active_opencode_term = nil

local function get_opencode_cmd(session_id)
  local binary = vim.fn.exepath 'opencode'
  if binary == '' then
    local fallback = vim.fn.expand '~/.opencode/bin/opencode'
    if (vim.uv or vim.loop).fs_stat(fallback) then
      binary = fallback
    else
      binary = 'opencode'
    end
  end
  if type(session_id) == 'string' and session_id ~= '' then
    return binary .. ' --session ' .. session_id
  end
  return binary
end

local function get_active_opencode_term()
  if active_opencode_term and active_opencode_term:buf_valid() then
    return active_opencode_term
  end
  active_opencode_term = nil
  if Snacks and Snacks.terminal and Snacks.terminal.get then
    local ok_t, t = pcall(Snacks.terminal.get, get_opencode_cmd(), { create = false })
    if ok_t and t and t:buf_valid() then
      active_opencode_term = t
      return t
    end
  end
  return nil
end

local function destroy_opencode_term()
  local term = get_active_opencode_term()
  active_opencode_term = nil
  if term then
    pcall(function()
      term:destroy()
    end)
    if term.buf and vim.api.nvim_buf_is_valid(term.buf) then
      pcall(vim.api.nvim_buf_delete, term.buf, { force = true })
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.b[buf].panel_type == 'opencode' then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

local function sync_opencode_global_config(agents_dir)
  local oc_dir = vim.fn.expand '~/.config/opencode'
  local cfg_path = oc_dir .. '/opencode.json'
  local skills_dir = agents_dir .. '/skills'
  local rule_paths = {
    agents_dir .. '/rules/ponytail.md',
    agents_dir .. '/rules/caveman.md',
  }

  local cfg = {}
  local ok_read, lines = pcall(vim.fn.readfile, cfg_path)
  if ok_read and lines and #lines > 0 then
    local ok_dec, decoded = pcall(vim.json.decode, table.concat(lines, '\n'))
    if ok_dec and type(decoded) == 'table' then
      cfg = decoded
    end
  end

  local changed = false
  if cfg['$schema'] == nil then
    cfg['$schema'] = 'https://opencode.ai/config.json'
    changed = true
  end
  if cfg.default_agent == nil then
    cfg.default_agent = 'plan'
    changed = true
  end

  -- OpenCode v2 expects `skills = { paths = { ... } }` (not a flat array)
  if type(cfg.skills) ~= 'table' or vim.islist(cfg.skills) then
    cfg.skills = { paths = { skills_dir } }
    changed = true
  else
    cfg.skills.paths = type(cfg.skills.paths) == 'table' and cfg.skills.paths or {}
    local has_skills = false
    for _, p in ipairs(cfg.skills.paths) do
      if vim.fn.expand(p) == skills_dir then
        has_skills = true
        break
      end
    end
    if not has_skills then
      table.insert(cfg.skills.paths, skills_dir)
      changed = true
    end
  end

  cfg.instructions = type(cfg.instructions) == 'table' and cfg.instructions or {}
  for _, rp in ipairs(rule_paths) do
    local has_rule = false
    for _, existing in ipairs(cfg.instructions) do
      if vim.fn.expand(existing) == rp then
        has_rule = true
        break
      end
    end
    if not has_rule then
      table.insert(cfg.instructions, rp)
      changed = true
    end
  end

  if changed then
    pcall(vim.fn.mkdir, oc_dir, 'p')
    local ok_enc, encoded = pcall(vim.json.encode, cfg)
    if ok_enc and encoded then
      pcall(vim.fn.writefile, { encoded }, cfg_path)
      pcall(vim.system, { 'opencode', 'reload' })
    end
  end
end

local function get_opencode_env()
  local cli_config = { tabs = { mode = 'off' } }
  local config_home = vim.env.XDG_CONFIG_HOME or vim.fn.expand '~/.config'
  local cli_path = (vim.env.OPENCODE_CONFIG_DIR or (config_home .. '/opencode')) .. '/cli.json'
  local ok_read, lines = pcall(vim.fn.readfile, cli_path)
  local ok_decode, config = false, nil
  if ok_read then
    ok_decode, config = pcall(vim.json.decode, table.concat(lines, '\n'))
  end
  -- shortcut: JSONC CLI settings cannot be copied here, use a JSONC parser if comments are needed.
  if (not ok_read and not (vim.uv or vim.loop).fs_stat(cli_path)) or (ok_decode and type(config) == 'table') then
    cli_config.plugins = (config and type(config.plugins) == 'table') and config.plugins or {}
    table.insert(cli_config.plugins, vim.fn.stdpath 'config' .. '/opencode/nvim-session')
  else
    vim.notify('Could not read OpenCode CLI plugins; TUI session tracking is unavailable', vim.log.levels.WARN)
  end
  local env = {
    OPENCODE_CLI_CONFIG_CONTENT = vim.json.encode(cli_config),
  }
  local agents_dir = vim.fn.stdpath 'config' .. '/.agents'
  if (vim.uv or vim.loop).fs_stat(agents_dir) then
    sync_opencode_global_config(agents_dir)
    env.OPENCODE_CONFIG_CONTENT = vim.json.encode {
      skills = { paths = { agents_dir .. '/skills' } },
      instructions = {
        agents_dir .. '/rules/ponytail.md',
        agents_dir .. '/rules/caveman.md',
      },
    }
  end
  return env
end

-------------------------------------------------------------------------------
-- Window Classification & Detection Helpers
-------------------------------------------------------------------------------

local function get_explorer_pickers()
  if not (Snacks and Snacks.picker and Snacks.picker.get) then
    return nil
  end
  local ok, pickers = pcall(Snacks.picker.get, { source = 'explorer' })
  return ok and pickers or nil
end

local function get_aws_pickers()
  if not (Snacks and Snacks.picker and Snacks.picker.get) then
    return nil
  end
  local ok, pickers = pcall(Snacks.picker.get, { source = 'aws_explorer' })
  return ok and pickers or nil
end

local function get_jira_pickers()
  if not (Snacks and Snacks.picker and Snacks.picker.get) then
    return nil
  end
  local ok, pickers = pcall(Snacks.picker.get, { source = 'jira_explorer' })
  return ok and pickers or nil
end

local function win_belongs_to_pickers(win, cfg, pickers)
  if not pickers then
    return false
  end
  for _, p in ipairs(pickers) do
    for _, part in ipairs { p.list, p.input, p.preview } do
      if part and part.win and part.win.win == win then
        return true
      end
    end
    local root = p.layout and p.layout.root and p.layout.root.win
    if root and (win == root or (cfg.relative == 'win' and cfg.win == root)) then
      return true
    end
  end
  return false
end

local function get_win_info(win)
  win = win or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(win) then
    return {}
  end

  local buf = vim.api.nvim_win_get_buf(win)
  local ft = vim.bo[buf].filetype
  local bname = vim.api.nvim_buf_get_name(buf):lower()

  -- Check explicit buffer tag first
  local zone = vim.b[buf].panel_zone
  local ptype = vim.b[buf].panel_type

  local cfg = vim.api.nvim_win_get_config(win)
  local is_float = (cfg.relative ~= nil and cfg.relative ~= '')

  local bt = vim.bo[buf].buftype
  local is_snacks_ft = ft:match '^snacks_picker' ~= nil or ft:match '^snacks_layout' ~= nil
  local is_aws = (ptype == 'aws')
    or (is_snacks_ft and win_belongs_to_pickers(win, cfg, get_aws_pickers()))
  local is_jira = (ptype == 'jira')
    or (is_snacks_ft and win_belongs_to_pickers(win, cfg, get_jira_pickers()))
    or (not is_float and ((ft == 'jira-board') or (bname:find('jira: ', 1, true) ~= nil) or (bname:find('jira edit: ', 1, true) ~= nil)))
  local is_explorer = not is_aws
    and not is_jira
    and (
      (ptype == 'explorer')
      or (not is_float and is_snacks_ft)
      -- The docked Explorer sidebar renders its list/input as floats anchored to a split root window,
      -- so floats only count as the Explorer when they belong to the Explorer picker itself
      -- (other floating pickers like <leader>ff must not hijack the Right Panel zone).
      or (is_float and is_snacks_ft and win_belongs_to_pickers(win, cfg, get_explorer_pickers()))
    )
  local is_dbui = not is_float and ((ptype == 'dbui') or (ft == 'dbui' or ft == 'sqmeow-drawer' or bname:find 'sqmeow://drawer' ~= nil))
  local is_opencode = not is_float
    and (
      (ptype == 'opencode')
      or (
        bt ~= ''
        and (
          (ft:match 'opencode' ~= nil and ft ~= 'opencode_ask')
          or (bt == 'terminal' and bname:find ':%S*opencode' ~= nil)
          or (vim.b[buf].snacks_terminal and vim.b[buf].snacks_terminal.cmd and tostring(vim.b[buf].snacks_terminal.cmd):find 'opencode' ~= nil)
        )
      )
    )
  local is_neogit = not is_float
    and ft ~= 'NeogitConsole'
    and ((ptype == 'neogit') or (ft:match '^Neogit' ~= nil) or (ft == 'gitcommit' and (bname:find 'commit_editmsg' ~= nil or bname:find 'merge_msg' ~= nil)))
  local is_dockyard = not is_float
    and ((ptype == 'dockyard') or (ft == 'dockyard' or ft == 'dockyard-logs' or ft == 'dockyard-files' or ft == 'dockyard_popup'))
  local is_grugfar = not is_float and ((ptype == 'grugfar') or (ft == 'grug-far'))

  -- Right panel zone takes absolute precedence over bottom terminal
  if is_explorer or is_aws or is_dbui or is_opencode or is_neogit or is_dockyard or is_grugfar or is_jira or zone == 'right' then
    return {
      win = win,
      buf = buf,
      ft = ft,
      zone = 'right',
      is_explorer = is_explorer,
      is_aws = is_aws,
      is_dbui = is_dbui,
      is_opencode = is_opencode,
      is_neogit = is_neogit,
      is_dockyard = is_dockyard,
      is_grugfar = is_grugfar,
      is_jira = is_jira,
      is_dbout = false,
      is_qf = false,
      is_terminal = false,
      is_editor = false,
    }
  end

  local is_dbout = (ptype == 'dbout')
    or ((ft == 'dbout' or ft == 'sqmeow-result' or bname:find 'sqmeow://result' ~= nil) and ft ~= 'sqmeow-drawer' and not bname:find 'drawer')
  local is_qf = (ptype == 'qf') or (ft == 'qf' or bt == 'quickfix')
  local is_term = not is_float
    and ft ~= 'NeogitConsole'
    and ((ptype == 'terminal') or (ft == 'snacks_terminal' or ft == 'terminal' or bt == 'terminal' or bname:find 'term://' ~= nil))
  local is_terminal = (zone == 'bottom') or is_dbout or is_qf or is_term

  local is_editor = not is_float and not is_terminal and ft ~= 'snacks_dashboard' and ft ~= 'NeogitConsole'

  return {
    win = win,
    buf = buf,
    ft = ft,
    zone = is_terminal and 'bottom' or (is_editor and 'editor' or 'unknown'),
    is_explorer = false,
    is_aws = false,
    is_dbui = false,
    is_opencode = false,
    is_neogit = false,
    is_dockyard = false,
    is_grugfar = false,
    is_jira = false,
    is_dbout = is_dbout,
    is_qf = is_qf,
    is_terminal = is_terminal,
    is_editor = is_editor,
  }
end

local function is_right_panel(info)
  return info ~= nil and (info.is_explorer or info.is_aws or info.is_dbui or info.is_opencode or info.is_neogit or info.is_dockyard or info.is_grugfar or info.is_jira)
end

local function find_win_type(key)
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      if not cfg.relative or cfg.relative == '' then
        local info = get_win_info(win)
        if info[key] then
          return win
        end
      end
    end
  end
  return nil
end

local function get_right_sidebar_win()
  local fallback = nil
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      if not cfg.relative or cfg.relative == '' then
        local info = get_win_info(win)
        if is_right_panel(info) then
          if info.ft == 'NeogitStatus' or info.ft == 'dockyard' or info.ft == 'grug-far' or info.ft == 'jira-board' then
            return win
          end
          fallback = fallback or win
        end
      end
    end
  end
  return fallback
end

local function get_editor_win()
  local cur = vim.api.nvim_get_current_win()
  local cfg = vim.api.nvim_win_get_config(cur)
  if (not cfg.relative or cfg.relative == '') and get_win_info(cur).is_editor then
    last_editor_win = cur
    return cur
  end

  if last_editor_win and vim.api.nvim_win_is_valid(last_editor_win) and vim.api.nvim_win_get_tabpage(last_editor_win) == vim.api.nvim_get_current_tabpage() then
    local lcfg = vim.api.nvim_win_get_config(last_editor_win)
    if (not lcfg.relative or lcfg.relative == '') and get_win_info(last_editor_win).is_editor then
      return last_editor_win
    end
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local wcfg = vim.api.nvim_win_get_config(win)
      if not wcfg.relative or wcfg.relative == '' then
        local info = get_win_info(win)
        if info.is_editor then
          last_editor_win = win
          return win
        end
      end
    end
  end
  return nil
end

local function focus_editor()
  local ed = get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
  end
  return ed
end

-------------------------------------------------------------------------------
-- Right Panel Registry (Single Source of Truth for the 7 Right Panels)
-------------------------------------------------------------------------------

local DEFAULT_RIGHT_PANEL_ORDER = { 'explorer', 'dbui', 'opencode', 'neogit', 'dockyard', 'grugfar', 'jira', 'aws' }

local RIGHT_NARROW_WIDTH = 35
local RIGHT_WIDE_MIN = 64
local RIGHT_WIDE_RATIO = 0.50
local BOTTOM_HEIGHT_RATIO = 0.38

local function narrow_panel_width()
  return RIGHT_NARROW_WIDTH
end

local function wide_panel_width()
  return math.max(RIGHT_WIDE_MIN, math.floor(vim.o.columns * RIGHT_WIDE_RATIO))
end

local RIGHT_PANELS = {
  explorer = {
    info_key = 'is_explorer',
    label = '󰙅',
    default_width = narrow_panel_width,
    winfixbuf = true,
  },
  aws = {
    info_key = 'is_aws',
    label = '󰸏',
    default_width = function()
      local ok, drawer = pcall(require, 'aws-explorer.ui.drawer')
      if ok and drawer.target_width then
        return drawer.target_width()
      end
      return RIGHT_NARROW_WIDTH
    end,
    winfixbuf = true,
  },
  dbui = {
    info_key = 'is_dbui',
    label = '󰆼',
    default_width = narrow_panel_width,
    winfixbuf = true,
  },
  opencode = {
    info_key = 'is_opencode',
    label = '󰚩',
    is_running = function()
      return _G.OpencodePromptRunning == true
    end,
    default_width = wide_panel_width,
    winfixbuf = true,
  },
  neogit = {
    info_key = 'is_neogit',
    label = '󰊢',
    default_width = wide_panel_width,
    winfixbuf = false,
    wrap = true,
    ensure_on_focus = true,
  },
  dockyard = {
    info_key = 'is_dockyard',
    label = '󰡨',
    default_width = wide_panel_width,
    winfixbuf = false,
    ensure_on_focus = true,
  },
  grugfar = {
    info_key = 'is_grugfar',
    label = '󰛔',
    default_width = wide_panel_width,
    winfixbuf = false,
    wrap = true,
    ensure_on_focus = true,
  },
  jira = {
    info_key = 'is_jira',
    label = '',
    default_width = wide_panel_width,
    winfixbuf = false,
  },
}

function RightPanel.get_width(mode)
  local spec = RIGHT_PANELS[mode]
  local custom = RightPanel.custom_widths or {}
  if custom[mode] then
    return custom[mode]
  end
  if spec and spec.default_width then
    return spec.default_width()
  end
  return RIGHT_NARROW_WIDTH
end

local function get_right_panel_order()
  local configured = type(vim.g.right_panels) == 'table' and vim.g.right_panels or DEFAULT_RIGHT_PANEL_ORDER
  local list = {}
  for _, mode in ipairs(configured) do
    if RIGHT_PANELS[mode] then
      table.insert(list, mode)
    end
  end
  return #list > 0 and list or DEFAULT_RIGHT_PANEL_ORDER
end

local function get_right_panel_mode(info)
  if not info then
    return nil
  end
  for mode, spec in pairs(RIGHT_PANELS) do
    if info[spec.info_key] then
      return mode
    end
  end
  return nil
end

-------------------------------------------------------------------------------
-- Layout Geometry, Sizing & Precedence
-------------------------------------------------------------------------------

local function equalize_splits()
  if vim.t.diffview_view_initialized then
    return
  end
  local editor_wins = {}
  local bottom_wins = {}

  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if not cfg.relative or cfg.relative == '' then
        local info = get_win_info(w)
        if info.is_terminal then
          table.insert(bottom_wins, w)
        elseif info.is_editor then
          table.insert(editor_wins, w)
        end
      end
    end
  end

  local function balance_group(wins, has_custom_flag)
    if #wins <= 1 then
      return
    end

    -- Group windows by unique horizontal column position
    local col_map = {}
    local cols = {}
    for _, w in ipairs(wins) do
      local c = vim.api.nvim_win_get_position(w)[2]
      if not col_map[c] then
        col_map[c] = w
        table.insert(cols, c)
      end
    end

    if #cols <= 1 then
      return
    end
    table.sort(cols)

    local n = #cols
    local net_w = 0
    for _, c in ipairs(cols) do
      net_w = net_w + vim.api.nvim_win_get_width(col_map[c])
    end
    if net_w <= 0 then
      return
    end

    if not has_custom_flag then
      local target = math.floor(net_w / n)
      for i = 1, n - 1 do
        pcall(vim.api.nvim_win_set_width, col_map[cols[i]], target)
      end
    else
      for i = 1, n - 1 do
        local w = col_map[cols[i]]
        local r = vim.w[w].custom_split_ratio or (1 / n)
        pcall(vim.api.nvim_win_set_width, w, math.max(12, math.floor(net_w * r)))
      end
    end
  end

  local function balance_heights(wins)
    if #wins <= 1 then
      return
    end
    -- Group windows by column so each vertical stack of horizontal splits is balanced independently
    local stacks = {}
    for _, w in ipairs(wins) do
      if vim.api.nvim_win_is_valid(w) then
        local pos = vim.api.nvim_win_get_position(w)
        local c = pos[2]
        stacks[c] = stacks[c] or {}
        table.insert(stacks[c], { win = w, row = pos[1] })
      end
    end
    for _, stack in pairs(stacks) do
      if #stack > 1 then
        table.sort(stack, function(a, b)
          return a.row < b.row
        end)
        local net_h = 0
        for _, item in ipairs(stack) do
          net_h = net_h + vim.api.nvim_win_get_height(item.win)
        end
        if net_h > 0 then
          if not RightPanel.has_custom_editor_heights then
            local target = math.floor(net_h / #stack)
            for i = 1, #stack - 1 do
              pcall(vim.api.nvim_win_set_height, stack[i].win, target)
            end
          else
            for i = 1, #stack - 1 do
              local w = stack[i].win
              local r = vim.w[w].custom_height_ratio or (1 / #stack)
              pcall(vim.api.nvim_win_set_height, w, math.max(4, math.floor(net_h * r)))
            end
          end
        end
      end
    end
  end

  balance_group(editor_wins, RightPanel.has_custom_editor_widths)
  balance_heights(editor_wins)
  balance_group(bottom_wins, RightPanel.has_custom_bottom_widths)
end

local function get_single_editor_column_bottom_win()
  local col = nil
  local bottom_win = nil
  local max_row = -1
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if not cfg.relative or cfg.relative == '' then
        if get_win_info(w).is_editor then
          local pos = vim.api.nvim_win_get_position(w)
          if col == nil then
            col = pos[2]
          elseif pos[2] ~= col then
            return nil
          end
          if pos[1] > max_row then
            max_row = pos[1]
            bottom_win = w
          end
        end
      end
    end
  end
  return bottom_win
end

-- Temporarily detach an open OpenCode terminal window while a full-width bottom split
-- (`botright` / `wincmd J`) is created, then re-attach it at full height on the far right.
-- Without this, `botright` transiently shrinks OpenCode's PTY height and `wincmd L` restores it
-- within the same tick, which scrolls/crops libvterm's buffer upward without triggering a redraw.
local function with_opencode_preserved(fn)
  local oc_win = find_win_type 'is_opencode'
  if not (oc_win and vim.api.nvim_win_is_valid(oc_win)) then
    return fn()
  end

  local oc_buf = vim.api.nvim_win_get_buf(oc_win)
  local oc_w = vim.api.nvim_win_get_width(oc_win)
  local oc_term = nil
  local active_t = get_active_opencode_term()
  if active_t and active_t.win == oc_win then
    oc_term = active_t
  end

  if oc_term then
    pcall(function()
      oc_term:hide()
    end)
  else
    pcall(vim.api.nvim_win_close, oc_win, true)
  end

  local ok, res = pcall(fn)
  local target_focus = vim.api.nvim_get_current_win()

  if oc_term and oc_term:buf_valid() then
    oc_term.opts.position = 'right'
    oc_term.opts.relative = 'editor'
    oc_term.opts.width = oc_w
    oc_term.opts.enter = false
    pcall(function()
      oc_term:show()
    end)
  elseif oc_buf and vim.api.nvim_buf_is_valid(oc_buf) then
    pcall(vim.cmd, 'botright vertical ' .. oc_w .. 'sbuffer ' .. oc_buf)
    local new_oc_win = vim.api.nvim_get_current_win()
    if vim.api.nvim_win_is_valid(new_oc_win) then
      vim.wo[new_oc_win].winfixwidth = true
      vim.wo[new_oc_win].winfixbuf = true
    end
  end

  if target_focus and vim.api.nvim_win_is_valid(target_focus) then
    pcall(vim.api.nvim_set_current_win, target_focus)
  end

  if not ok then
    error(res)
  end
  return res
end

local function ensure_right_sidebar_precedence()
  if vim.t.diffview_view_initialized then
    return
  end
  local right_wins = {}
  local bottom_wins = {}
  local editor_wins = {}
  local sidebar_w = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) then
      local cfg = vim.api.nvim_win_get_config(w)
      if not cfg.relative or cfg.relative == '' then
        local wi = get_win_info(w)
        if is_right_panel(wi) then
          table.insert(right_wins, w)
          sidebar_w = math.max(sidebar_w, vim.api.nvim_win_get_width(w))
        elseif wi.is_terminal then
          table.insert(bottom_wins, w)
        elseif wi.is_editor then
          table.insert(editor_wins, w)
        end
      end
    end
  end

  -- When the editor is vertically split and there is a single bottom panel,
  -- ensure the bottom panel spans the full width beneath all editor splits
  -- (before the right panel reclaims full-height precedence on the far right).
  if #bottom_wins == 1 and #editor_wins > 1 and #right_wins <= 1 then
    local bot_win = bottom_wins[1]
    local expected_w = vim.o.columns - (#right_wins > 0 and (sidebar_w + 1) or 0)
    if vim.api.nvim_win_is_valid(bot_win) and vim.api.nvim_win_get_width(bot_win) < expected_w - 2 then
      with_opencode_preserved(function()
        local cur = vim.api.nvim_get_current_win()
        local h = vim.api.nvim_win_get_height(bot_win)
        vim.api.nvim_win_call(bot_win, function()
          vim.cmd 'wincmd J'
        end)
        pcall(vim.api.nvim_win_set_height, bot_win, h)
        if vim.api.nvim_win_is_valid(cur) then
          pcall(vim.api.nvim_set_current_win, cur)
        end
      end)
    end
  end

  local r_win = get_right_sidebar_win()
  if r_win and vim.api.nvim_win_is_valid(r_win) then
    vim.api.nvim_win_call(r_win, function()
      -- Only force `wincmd L` when there is a single right-panel window and it is not already
      -- anchored full-height on the far right; if Neogit or Dockyard has a stacked sub-view/popup
      -- split inside the Right Panel, preserve the vertical stack!
      if #right_wins <= 1 then
        local cur_nr = vim.fn.winnr()
        local already_full_right = vim.fn.winnr 'l' == cur_nr and vim.fn.winnr 'k' == cur_nr and vim.fn.winnr 'j' == cur_nr
        if not already_full_right then
          vim.cmd 'wincmd L'
        end
      end
      local mode = get_right_panel_mode(get_win_info(r_win)) or 'explorer'
      local width = RightPanel.get_width(mode)
      if vim.api.nvim_win_get_width(r_win) ~= width then
        vim.cmd('vertical resize ' .. width)
      end
    end)

    for _, w in ipairs(right_wins) do
      if vim.api.nvim_win_is_valid(w) then
        vim.wo[w].winfixwidth = true
        local wi = get_win_info(w)
        if wi.is_neogit or wi.is_grugfar or (wi.is_dockyard and (wi.ft == 'dockyard_popup' or wi.ft == 'dockyard-logs')) then
          vim.wo[w].wrap = true
          vim.wo[w].linebreak = true
          vim.wo[w].breakindent = true
        end
      end
    end

    -- Keep Snacks Explorer, AWS Explorer, and Jira Explorer child floats synced with the docked root width
    for _, list_fn in ipairs { get_explorer_pickers, get_aws_pickers, get_jira_pickers } do
      local pickers = list_fn()
      if pickers then
        for _, p in ipairs(pickers) do
          local root_win = p.layout and p.layout.root and p.layout.root.win
          if p.layout and p.layout.update and root_win and vim.api.nvim_win_is_valid(root_win) then
            local cur_w = vim.api.nvim_win_get_width(root_win)
            local cur_h = vim.api.nvim_win_get_height(root_win)
            local pbuf = p.preview and p.preview.win and p.preview.win.buf
            local jira_busy = pbuf
              and vim.api.nvim_buf_is_valid(pbuf)
              and vim.b[pbuf].jira_editor ~= nil
              and (vim.bo[pbuf].modified or vim.bo[pbuf].modifiable or vim.fn.mode():sub(1, 1) == 'i')
            if not jira_busy and (p.layout._last_sync_w ~= cur_w or p.layout._last_sync_h ~= cur_h) then
              p.layout._last_sync_w = cur_w
              p.layout._last_sync_h = cur_h
              pcall(function()
                p.layout:update()
              end)
            end
          end
        end
      end
    end
  end
  equalize_splits()
end

local function reset_window_layout()
  if vim.t.diffview_view_initialized then
    return
  end
  local default_bot_height = math.floor(vim.o.lines * BOTTOM_HEIGHT_RATIO)

  RightPanel.custom_widths = {}
  RightPanel.has_custom_editor_widths = false
  RightPanel.has_custom_editor_heights = false
  RightPanel.has_custom_bottom_widths = false
  BottomPanel.custom_height = nil

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      vim.w[win].custom_split_ratio = nil
      vim.w[win].custom_height_ratio = nil
      local cfg = vim.api.nvim_win_get_config(win)
      if (not cfg.relative or cfg.relative == '') and get_win_info(win).is_terminal then
        pcall(vim.api.nvim_win_set_height, win, default_bot_height)
      end
    end
  end

  ensure_right_sidebar_precedence()
  vim.notify('Window layout reset & balanced', vim.log.levels.INFO, { title = 'Layout' })
end

local function prepare_nav()
  local m = vim.api.nvim_get_mode().mode
  if m:match '^[it]' then
    vim.cmd 'stopinsert'
  end
end

local function focus_panel_win(win)
  if not (win and vim.api.nvim_win_is_valid(win)) then
    return
  end
  vim.api.nvim_set_current_win(win)
  local buf = vim.api.nvim_win_get_buf(win)
  if vim.bo[buf].buftype == 'terminal' then
    -- Schedule startinsert after any deferred stopinsert from prepare_nav() finishes
    vim.schedule(function()
      if vim.api.nvim_win_is_valid(win) and vim.api.nvim_get_current_win() == win and vim.bo[vim.api.nvim_win_get_buf(win)].buftype == 'terminal' then
        vim.cmd 'startinsert'
      end
    end)
  end
end

local function try_wincmd(dir)
  local cur_winnr = vim.fn.winnr()
  vim.cmd('wincmd ' .. dir)
  return vim.fn.winnr() ~= cur_winnr
end

-------------------------------------------------------------------------------
-- Unified Right-Side Panel Manager
-------------------------------------------------------------------------------

function RightPanel.close_all()
  local closed = false

  -- Close Snacks File Explorer & AWS Explorer pickers if open
  -- Close child floats (preview, list, input) before `p:close()` closes the docked root split,
  -- preventing Neovim from briefly flashing orphaned floats at column 0 (left side).
  for _, list_fn in ipairs { get_explorer_pickers, get_aws_pickers, get_jira_pickers } do
    local pickers = list_fn()
    if pickers and #pickers > 0 then
      for _, p in ipairs(pickers) do
        for _, part in ipairs { p.preview, p.input, p.list } do
          local pw = part and part.win and part.win.win
          if pw and vim.api.nvim_win_is_valid(pw) then
            pcall(vim.cmd, ('noautocmd call nvim_win_close(%d, v:true)'):format(pw))
          end
        end
        pcall(function()
          p:close()
        end)
        closed = true
      end
    end
  end

  -- Close visible Jira Board / Viewer / Editor windows if open
  local ok_js, jstate = pcall(require, 'jira.board.state')
  if ok_js and jstate then
    if jstate.win and vim.api.nvim_win_is_valid(jstate.win) then
      pcall(vim.api.nvim_win_close, jstate.win, true)
      jstate.win = nil
      closed = true
    end
    if jstate.buf and vim.api.nvim_buf_is_valid(jstate.buf) then
      pcall(vim.api.nvim_buf_delete, jstate.buf, { force = true })
      jstate.buf = nil
    end
    if jstate.dim_win and vim.api.nvim_win_is_valid(jstate.dim_win) then
      pcall(vim.api.nvim_win_close, jstate.dim_win, true)
      jstate.dim_win = nil
    end
  end
  local ok_is, istate = pcall(require, 'jira.issue.state')
  if ok_is and istate then
    if istate.win and vim.api.nvim_win_is_valid(istate.win) then
      pcall(vim.api.nvim_win_close, istate.win, true)
      istate.win = nil
      closed = true
    end
    if istate.buf and vim.api.nvim_buf_is_valid(istate.buf) then
      pcall(vim.api.nvim_buf_delete, istate.buf, { force = true })
      istate.buf = nil
    end
  end

  -- Close Database Explorer Drawer (sqmeow)
  local ok_v, view_api = pcall(require, 'sqmeow.api.view')
  if ok_v and view_api and view_api.close_drawer then
    pcall(view_api.close_drawer)
  end

  -- Close visible OpenCode terminal without killing background session
  local opencode_term = get_active_opencode_term()
  if opencode_term and opencode_term.win and vim.api.nvim_win_is_valid(opencode_term.win) then
    pcall(function()
      opencode_term:hide()
    end)
    closed = true
  end

  -- Close visible Neogit status buffer and any Neogit sub-buffers cleanly
  if package.loaded['neogit.buffers.status'] then
    pcall(function()
      local status = require 'neogit.buffers.status'
      local inst = status.instance and status.instance()
      if inst and inst.buffer and inst.buffer:is_visible() then
        inst:close()
        closed = true
      end
    end)
  end

  -- Close visible Dockyard LogLens & main UI cleanly
  if package.loaded['dockyard.ui.loglens'] then
    pcall(function()
      require('dockyard.ui.loglens').close()
    end)
  end
  if package.loaded['dockyard.ui'] then
    pcall(function()
      local dy_ui = require 'dockyard.ui'
      if dy_ui.is_open and dy_ui.is_open() then
        dy_ui.close()
        closed = true
      end
    end)
  end

  -- Fallback: check all open windows in current tab for any lingering right-side panels or auxiliary floats
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      local ft = vim.bo[buf].filetype
      local bname = vim.api.nvim_buf_get_name(buf):lower()
      local info = get_win_info(win)
      if is_right_panel(info) or ft == 'grug-far-help' or ft == 'grug-far-history' then
        pcall(vim.api.nvim_win_close, win, true)
        closed = true
      end
      if ft == 'gitcommit' and (bname:find 'commit_editmsg' ~= nil or bname:find 'merge_msg' ~= nil) then
        pcall(vim.api.nvim_buf_delete, buf, { force = true })
      end
    end
  end

  equalize_splits()
  return closed
end

local function ensure_explorer_git_ready(cwd)
  local ok, git = pcall(require, 'snacks.explorer.git')
  if ok and git and git.update then
    pcall(git.update, cwd or vim.fn.getcwd(), { untracked = true })
  end
end

local function schedule_precedence_and_lualine()
  vim.schedule(function()
    ensure_right_sidebar_precedence()
    refresh_lualine()
  end)
end

local function apply_grugfar_prefills(prefills)
  pcall(function()
    local inst = require('grug-far').get_instance 'right_panel'
    if inst then
      inst:update_input_values(prefills, false)
      inst:search()
    end
  end)
end

local function style_deferred_right_win(info_key, panel_type, on_styled)
  local function apply()
    local win = find_win_type(info_key)
    if win and vim.api.nvim_win_is_valid(win) then
      local buf = vim.api.nvim_win_get_buf(win)
      vim.b[buf].panel_zone = 'right'
      vim.b[buf].panel_type = panel_type
      vim.bo[buf].buflisted = false
      vim.wo[win].spell = false
      vim.wo[win].wrap = true
      vim.wo[win].linebreak = true
      vim.wo[win].breakindent = true
      vim.wo[win].winfixbuf = false
      vim.wo[win].winfixwidth = true
      ensure_right_sidebar_precedence()
      on_styled(win)
      refresh_lualine()
      return true
    end
    return false
  end

  if not apply() then
    vim.schedule(function()
      if not apply() then
        vim.defer_fn(apply, 60)
      end
    end)
  end
end

local RIGHT_PANEL_OPENERS = {
  explorer = function()
    focus_editor()
    ensure_explorer_git_ready()
    local width_opt = RightPanel.get_width 'explorer'
    if Snacks and Snacks.explorer then
      Snacks.explorer {
        hidden = true,
        ignored = true,
        layout = { layout = { position = 'right', width = width_opt } },
        jump = { close = false },
      }
    end
    schedule_precedence_and_lualine()
  end,

  aws = function()
    focus_editor()
    local ok_lazy, lazy = pcall(require, 'lazy')
    if ok_lazy and lazy.load then
      pcall(lazy.load, { plugins = { 'aws-explorer.nvim' } })
    end
    vim.schedule(function()
      local ok_aws, aws_exp = pcall(require, 'aws-explorer')
      if ok_aws and aws_exp and aws_exp.open then
        aws_exp.open()
      end
      schedule_precedence_and_lualine()
    end)
  end,

  dbui = function()
    if _G.DatabaseUtils and _G.DatabaseUtils.open_drawer then
      _G.DatabaseUtils.open_drawer()
    elseif vim.fn.exists ':Sqmeow' == 2 then
      vim.cmd 'Sqmeow drawer'
    end
    schedule_precedence_and_lualine()
  end,

  opencode = function(opts)
    local focus = not (opts and opts.focus == false)
    local restart = type(opts) == 'table' and opts.restart == true
    local session_id = type(opts) == 'table' and opts.session_id or nil
    local ed = focus_editor()
    local width_opt = RightPanel.get_width 'opencode'
    if restart then
      destroy_opencode_term()
    end
    local term = (not restart and not session_id) and get_active_opencode_term() or nil
    if not term and Snacks and Snacks.terminal and Snacks.terminal.get then
      term = Snacks.terminal.get(get_opencode_cmd(session_id), {
        create = true,
        start_insert = false,
        auto_insert = true,
        env = get_opencode_env(),
        win = {
          position = 'right',
          width = width_opt,
          relative = 'editor',
          enter = false,
          wo = { winbar = '', winfixwidth = true, winfixbuf = true },
          on_buf = function(t)
            vim.b[t.buf].panel_zone = 'right'
            vim.b[t.buf].panel_type = 'opencode'
          end,
        },
      })
      active_opencode_term = term
    end
    if term then
      if focus then
        term:show():focus()
        vim.cmd 'startinsert'
      else
        term:show()
        if ed and vim.api.nvim_win_is_valid(ed) then
          vim.api.nvim_set_current_win(ed)
        end
      end
      if term.buf and vim.api.nvim_buf_is_valid(term.buf) then
        vim.b[term.buf].panel_zone = 'right'
        vim.b[term.buf].panel_type = 'opencode'
      end
    end
    vim.schedule(function()
      ensure_right_sidebar_precedence()
      local cur_win = vim.api.nvim_get_current_win()
      local cur_cfg = vim.api.nvim_win_is_valid(cur_win) and vim.api.nvim_win_get_config(cur_win) or {}
      local in_float = cur_cfg.relative and cur_cfg.relative ~= ''
      if not focus and not in_float and ed and vim.api.nvim_win_is_valid(ed) and cur_win ~= ed then
        pcall(vim.api.nvim_set_current_win, ed)
      end
      refresh_lualine()
    end)
  end,

  neogit = function(on_ready)
    focus_editor()
    local ok, neogit = pcall(require, 'neogit')
    if ok and neogit and neogit.open then
      neogit.open { kind = 'vsplit' }
    else
      vim.cmd 'Neogit kind=vsplit'
    end

    style_deferred_right_win('is_neogit', 'neogit', function(ng_win)
      local cur_buf = vim.api.nvim_get_current_buf()
      local cur_ft = vim.api.nvim_buf_is_valid(cur_buf) and vim.bo[cur_buf].filetype or ''
      if cur_ft ~= 'NeogitPopup' and cur_ft ~= 'gitcommit' and cur_ft ~= 'NeogitRebaseTodo' then
        vim.api.nvim_set_current_win(ng_win)
      end
      if on_ready then
        local cb = on_ready
        on_ready = nil
        vim.schedule(cb)
      end
    end)
  end,

  dockyard = function()
    focus_editor()
    pcall(function()
      require('lazy').load { plugins = { 'dockyard.nvim' } }
    end)
    local ok_dy, dy_ui = pcall(require, 'dockyard.ui')
    if ok_dy and dy_ui and dy_ui.open then
      dy_ui.open()
    else
      vim.cmd 'Dockyard'
    end
    schedule_precedence_and_lualine()
  end,

  grugfar = function(opts)
    opts = opts or {}
    local has_prefills = opts.prefills ~= nil and next(opts.prefills) ~= nil
    focus_editor()
    pcall(function()
      require('lazy').load { plugins = { 'grug-far.nvim' } }
    end)

    local ok_gf, grug = pcall(require, 'grug-far')
    if ok_gf and grug then
      local reused = false
      if grug.has_instance and grug.has_instance 'right_panel' then
        local ok_inst, inst = pcall(grug.get_instance, 'right_panel')
        local buf = ok_inst and inst and inst.get_buf and inst:get_buf() or nil
        local is_valid_buf = buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_line_count(buf) > 2 and inst._is_ready == true
        if is_valid_buf and inst.open then
          if inst._context and inst._context.options then
            inst._context.options.windowCreationCommand = 'botright vsplit | setlocal nowinfixbuf'
          end
          inst:open()
          pcall(function()
            require 'grug-far.render'(buf, inst._context)
          end)
          if has_prefills and inst.update_input_values then
            inst:update_input_values(opts.prefills, false)
            inst:search()
          end
          reused = true
        else
          if ok_inst and inst and inst.close then
            pcall(function()
              inst:close()
            end)
          end
          if buf and vim.api.nvim_buf_is_valid(buf) then
            pcall(vim.api.nvim_buf_delete, buf, { force = true })
          end
          pcall(function()
            require('grug-far.instances').remove_instance 'right_panel'
          end)
        end
      end
      if not reused then
        grug.open(vim.tbl_deep_extend('force', { instanceName = 'right_panel', windowCreationCommand = 'botright vsplit | setlocal nowinfixbuf' }, opts))
      end
    else
      vim.cmd 'GrugFar'
    end

    style_deferred_right_win('is_grugfar', 'grugfar', function(gf_win)
      vim.api.nvim_set_current_win(gf_win)
    end)
  end,

  jira = function()
    focus_editor()
    pcall(function()
      require('lazy').load { plugins = { 'jira.nvim' } }
    end)
    require('utils.jira-explorer').open()
  end,
}

local function open_right_panel(mode, no_toggle, extra)
  local spec = RIGHT_PANELS[mode]
  if not spec then
    return
  end

  local focus = not (mode == 'opencode' and type(extra) == 'table' and extra.focus == false)
  local restart = mode == 'opencode' and type(extra) == 'table' and extra.restart == true
  local has_prefills = mode == 'grugfar' and type(extra) == 'table' and extra.prefills ~= nil and next(extra.prefills) ~= nil
  local on_ready = mode == 'neogit' and type(extra) == 'function' and extra or nil

  local info = get_win_info()
  if not restart and info[spec.info_key] then
    if no_toggle or has_prefills then
      if mode == 'opencode' and focus then
        vim.cmd 'startinsert'
      elseif has_prefills then
        apply_grugfar_prefills(extra.prefills)
      elseif on_ready then
        vim.schedule(on_ready)
      end
      return
    end
    RightPanel.close_all()
    focus_editor()
    return
  end

  local existing = not restart and find_win_type(spec.info_key) or nil
  if existing and vim.api.nvim_win_is_valid(existing) then
    RightPanel.active_mode = mode
    if mode == 'opencode' then
      if focus then
        focus_panel_win(existing)
      end
    else
      vim.api.nvim_set_current_win(existing)
    end
    if has_prefills then
      apply_grugfar_prefills(extra.prefills)
    end
    if spec.ensure_on_focus then
      ensure_right_sidebar_precedence()
    end
    refresh_lualine()
    if on_ready then
      vim.schedule(on_ready)
    end
    return
  end

  RightPanel.close_all()
  RightPanel.active_mode = mode
  RIGHT_PANEL_OPENERS[mode](extra)
end

function RightPanel.close_and_focus_editor()
  RightPanel.close_all()
  focus_editor()
end

function RightPanel.open_explorer(no_toggle)
  open_right_panel('explorer', no_toggle)
end
function RightPanel.open_aws(no_toggle)
  open_right_panel('aws', no_toggle)
end
function RightPanel.open_dbui(no_toggle)
  open_right_panel('dbui', no_toggle)
end
function RightPanel.open_opencode(no_toggle, opts)
  open_right_panel('opencode', no_toggle, opts)
end
function RightPanel.open_neogit(no_toggle, on_ready)
  open_right_panel('neogit', no_toggle, on_ready)
end
function RightPanel.open_dockyard(no_toggle)
  open_right_panel('dockyard', no_toggle)
end
function RightPanel.open_grugfar(no_toggle, opts)
  open_right_panel('grugfar', no_toggle, opts)
end
function RightPanel.open_jira(no_toggle)
  open_right_panel('jira', no_toggle)
end

function RightPanel.open_slot(slot_idx)
  prepare_nav()
  local mode = get_right_panel_order()[slot_idx]
  if mode then
    open_right_panel(mode, true)
  end
end

function RightPanel.lualine_component()
  local hls = Layout.get_pill_highlights('BufferRingActive', 'BufferRingInactive')

  local detected = get_right_panel_mode(get_win_info(vim.api.nvim_get_current_win()))
  if detected then
    RightPanel.active_mode = detected
  end
  local cur_mode = RightPanel.active_mode or 'explorer'

  local order = get_right_panel_order()
  local entries = {}
  local num_slots = #order
  for idx, mode in ipairs(order) do
    local spec = RIGHT_PANELS[mode]
    local is_active = (mode == cur_mode)
    local running = spec.is_running and spec.is_running() or false
    local group = is_active and hls.active or (running and 'TerminalTrackerRunning' or hls.inactive)
    local num_group = is_active and hls.active_num or 'LualinePillSep'
    local left_pad = (idx == 1) and '' or ' '
    local right_pad = (idx == num_slots) and '' or ' '
    table.insert(entries, {
      is_active = is_active,
      text = string.format('%%#%s#%s%d %%*%%#%s#%s%s%%*', num_group, left_pad, idx, group, spec.label, right_pad),
    })
  end

  return Layout.render_pill(entries, hls.active_cap)
end

function RightPanel.toggle_active()
  local info = get_win_info()

  -- 1. If currently inside any right panel: close it!
  if is_right_panel(info) then
    RightPanel.close_all()
    focus_editor()
    return
  end

  -- 2. If a right panel is already visible on screen: focus into it!
  local visible_right = get_right_sidebar_win()
  if visible_right and vim.api.nvim_win_is_valid(visible_right) then
    focus_panel_win(visible_right)
    return
  end

  -- 3. Otherwise: open the currently active right-side tool
  local mode = RightPanel.active_mode
  open_right_panel(RIGHT_PANELS[mode] and mode or 'explorer')
end

RightPanel.get_editor_win = get_editor_win
RightPanel.get_opencode_cmd = get_opencode_cmd
RightPanel.get_opencode_env = get_opencode_env
RightPanel.ensure_precedence = ensure_right_sidebar_precedence
RightPanel.equalize_splits = equalize_splits

-------------------------------------------------------------------------------
-- Unified Bottom-Panel Manager (Persistent Terminals | SQL Results | Quickfix)
-------------------------------------------------------------------------------

local function close_dbout_win(explicit)
  if explicit then
    BottomPanel.dbout_open = false
    if BottomPanel.last_dbout_buf and vim.api.nvim_buf_is_valid(BottomPanel.last_dbout_buf) then
      vim.b[BottomPanel.last_dbout_buf].bottom_order_seq = nil
    end
  end

  local ok_v, view_api = pcall(require, 'sqmeow.api.view')
  if ok_v and view_api and view_api.close then
    pcall(view_api.close)
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local info = get_win_info(win)
      if info.is_dbout then
        if explicit then
          vim.b[info.buf].bottom_order_seq = nil
        end
        pcall(vim.api.nvim_win_close, win, true)
      end
    end
  end
end

local function close_qf_win(explicit)
  if explicit then
    BottomPanel.qf_open = false
    if BottomPanel.last_qf_buf and vim.api.nvim_buf_is_valid(BottomPanel.last_qf_buf) then
      vim.b[BottomPanel.last_qf_buf].bottom_order_seq = nil
    end
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local info = get_win_info(win)
      if info.is_qf then
        if explicit then
          vim.b[info.buf].bottom_order_seq = nil
        end
        pcall(vim.api.nvim_win_close, win, true)
      end
    end
  end
end

local function hide_terminal_if_visible()
  if Snacks and Snacks.terminal and Snacks.terminal.list then
    local ok, list = pcall(Snacks.terminal.list)
    if ok and type(list) == 'table' then
      local cur_tab = vim.api.nvim_get_current_tabpage()
      for _, t in ipairs(list) do
        if t and t.win and vim.api.nvim_win_is_valid(t.win) and vim.api.nvim_win_get_tabpage(t.win) == cur_tab and vim.b[t.buf].panel_zone == 'bottom' then
          pcall(function()
            t:hide()
          end)
        end
      end
    end
  end

  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local info = get_win_info(win)
      if info.is_terminal and not info.is_dbout and not info.is_qf then
        pcall(vim.api.nvim_win_close, win, true)
      end
    end
  end
end

local function get_visible_terminal_info()
  for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(win) then
      local info = get_win_info(win)
      if info.is_terminal and not info.is_dbout and not info.is_qf then
        local st = vim.b[info.buf].snacks_terminal
        return win, info.buf, (st and st.id) or 1
      end
    end
  end
  return nil, nil, nil
end

function BottomPanel.close_all(explicit)
  hide_terminal_if_visible()
  close_dbout_win(explicit)
  close_qf_win(explicit)
  equalize_splits()
  refresh_lualine(true)
end

function BottomPanel.open_terminal(count, no_toggle)
  local explicit = (count and count > 0 and count) or (vim.v.count > 0 and vim.v.count) or nil
  if explicit then
    BottomPanel.active_terminal_count = explicit
  end
  local target_count = BottomPanel.active_terminal_count or 1

  close_dbout_win(false)
  close_qf_win(false)
  BottomPanel.active_mode = 'terminal'

  local vis_win, _, vis_id = get_visible_terminal_info()

  -- If the requested terminal is already visible and no explicit count was given: toggle/hide it
  if vis_win and vis_id == target_count and not explicit and not no_toggle then
    hide_terminal_if_visible()
    focus_editor()
    refresh_lualine(true)
    return
  end

  if vis_win and vis_id ~= target_count then
    hide_terminal_if_visible()
  end

  local single_ed = get_single_editor_column_bottom_win()
  local target_height = BottomPanel.custom_height or math.floor(vim.o.lines * BOTTOM_HEIGHT_RATIO)
  local ed = single_ed or get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
  end

  local win_opts = {
    position = 'bottom',
    relative = single_ed and 'win' or 'editor',
    win = single_ed or nil,
    height = target_height,
    wo = {
      winbar = '',
      winfixheight = true,
      winfixbuf = true,
    },
  }

  local target_term
  local function show_terminal()
    if not (Snacks and Snacks.terminal and Snacks.terminal.get) then
      return
    end
    target_term = Snacks.terminal.get(nil, {
      count = target_count,
      create = true,
      win = win_opts,
    })
    if target_term then
      target_term.opts.relative = single_ed and 'win' or 'editor'
      target_term.opts.win = single_ed or nil
      target_term.opts.height = target_height
      target_term:show()
      if target_term.buf and vim.api.nvim_buf_is_valid(target_term.buf) then
        vim.b[target_term.buf].panel_zone = 'bottom'
        vim.b[target_term.buf].panel_type = 'terminal'
      end
    end
  end

  if single_ed then
    show_terminal()
  else
    with_opencode_preserved(show_terminal)
  end

  ensure_right_sidebar_precedence()

  if target_term and target_term.win and vim.api.nvim_win_is_valid(target_term.win) then
    vim.api.nvim_set_current_win(target_term.win)
  end
  vim.cmd 'startinsert'
  vim.schedule(function()
    if target_term and target_term.win and vim.api.nvim_win_is_valid(target_term.win) then
      vim.api.nvim_set_current_win(target_term.win)
      vim.cmd 'startinsert'
    end
  end)

  refresh_lualine(true)
end

function BottomPanel.split_terminal(count)
  local cur_win = vim.api.nvim_get_current_win()
  local info = get_win_info(cur_win)

  if not info.is_terminal then
    local bot_win = find_win_type 'is_terminal'
    if bot_win and vim.api.nvim_win_is_valid(bot_win) then
      vim.api.nvim_set_current_win(bot_win)
    else
      BottomPanel.open_terminal(count)
      return
    end
  end

  local max_id = 1
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) then
      local st = vim.b[vim.api.nvim_win_get_buf(w)].snacks_terminal
      if st and st.id then
        max_id = math.max(max_id, st.id)
      end
    end
  end
  local target_count = (count and count > 0 and count) or (max_id + 1)

  if Snacks and Snacks.terminal and Snacks.terminal.open then
    Snacks.terminal.open(nil, {
      count = target_count,
      win = {
        position = 'bottom',
        relative = 'editor',
        height = BottomPanel.custom_height or BOTTOM_HEIGHT_RATIO,
        wo = {
          winbar = '',
          winfixheight = true,
          winfixbuf = true,
        },
        on_buf = function(term)
          vim.b[term.buf].panel_zone = 'bottom'
          vim.b[term.buf].panel_type = 'terminal'
        end,
      },
    })
  end

  RightPanel.has_custom_bottom_widths = false
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) and get_win_info(w).is_terminal then
      vim.w[w].custom_split_ratio = nil
    end
  end

  BottomPanel.active_terminal_count = target_count
  BottomPanel.active_mode = 'terminal'

  vim.cmd 'startinsert'
  vim.schedule(function()
    ensure_right_sidebar_precedence()
    refresh_lualine(true)
  end)
end

--- Open a dedicated command terminal (e.g. EC2 SSM/SSH session) as a new slot in the Bottom Panel.
---@param cmd string|string[]
---@param opts? { env?: table<string, string>, title?: string }
---@return table|nil
function BottomPanel.open_cmd_terminal(cmd, opts)
  opts = opts or {}
  close_dbout_win(false)
  close_qf_win(false)
  BottomPanel.active_mode = 'terminal'

  local max_id = 0
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(b) then
      local st = vim.b[b].snacks_terminal
      if st and st.id and st.id > max_id then
        max_id = st.id
      end
    end
  end
  local target_count = max_id + 1

  local vis_win = get_visible_terminal_info()
  if vis_win then
    hide_terminal_if_visible()
  end

  local single_ed = get_single_editor_column_bottom_win()
  local target_height = BottomPanel.custom_height or math.floor(vim.o.lines * BOTTOM_HEIGHT_RATIO)
  local ed = single_ed or get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
  end

  local term_handle
  local function show_cmd_term()
    if not (Snacks and Snacks.terminal and Snacks.terminal.open) then
      return
    end
    term_handle = Snacks.terminal.open(cmd, {
      count = target_count,
      env = opts.env,
      interactive = true,
      win = {
        position = 'bottom',
        relative = single_ed and 'win' or 'editor',
        win = single_ed or nil,
        height = target_height,
        wo = {
          winbar = '',
          winfixheight = true,
          winfixbuf = true,
        },
        on_buf = function(term)
          if term and term.buf and vim.api.nvim_buf_is_valid(term.buf) then
            vim.b[term.buf].panel_zone = 'bottom'
            vim.b[term.buf].panel_type = 'terminal'
            if opts.title then
              vim.b[term.buf].aws_terminal_title = opts.title
            end
          end
        end,
      },
    })
  end

  if single_ed then
    show_cmd_term()
  else
    with_opencode_preserved(show_cmd_term)
  end

  BottomPanel.active_terminal_count = target_count
  ensure_right_sidebar_precedence()

  if term_handle and term_handle.win and vim.api.nvim_win_is_valid(term_handle.win) then
    vim.api.nvim_set_current_win(term_handle.win)
  end
  vim.cmd 'startinsert'
  vim.schedule(function()
    if term_handle and term_handle.win and vim.api.nvim_win_is_valid(term_handle.win) then
      vim.api.nvim_set_current_win(term_handle.win)
      vim.cmd 'startinsert'
    end
    refresh_lualine(true)
  end)

  return term_handle
end

function BottomPanel.open_dbout(no_toggle)
  local info = get_win_info()
  if not no_toggle and info.is_dbout then
    close_dbout_win(false)
    focus_editor()
    return
  end

  local ok_v, view_api = pcall(require, 'sqmeow.api.view')
  if not ok_v then
    pcall(function()
      require('lazy').load { plugins = { 'sqmeow.nvim' } }
    end)
    ok_v, view_api = pcall(require, 'sqmeow.api.view')
  end
  if not ok_v then
    ok_v, view_api = pcall(require, 'sqmeow.api')
  end
  if ok_v and view_api and view_api.open then
    hide_terminal_if_visible()
    close_qf_win(false)
    BottomPanel.active_mode = 'dbout'
    BottomPanel.dbout_open = true
    with_opencode_preserved(function()
      view_api.open()
    end)

    local res_win = nil
    local ok_res, res_mod = pcall(require, 'sqmeow.ui.result')
    if ok_res and res_mod.window then
      res_win = res_mod.window()
    end
    if not (res_win and vim.api.nvim_win_is_valid(res_win)) then
      res_win = find_win_type 'is_dbout'
    end
    if res_win and vim.api.nvim_win_is_valid(res_win) then
      vim.api.nvim_set_current_win(res_win)
      vim.wo[res_win].spell = false
      vim.wo[res_win].winfixheight = true
      vim.wo[res_win].winfixbuf = true
      if BottomPanel.custom_height then
        pcall(vim.api.nvim_win_set_height, res_win, BottomPanel.custom_height)
      end
    end

    vim.schedule(function()
      ensure_right_sidebar_precedence()
      refresh_lualine(true)
    end)
    return
  end

  local dbout_buf = BottomPanel.last_dbout_buf
  if not (dbout_buf and vim.api.nvim_buf_is_valid(dbout_buf)) then
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_is_valid(buf) and (vim.bo[buf].filetype == 'dbout' or vim.bo[buf].filetype == 'sqmeow-result') then
        dbout_buf = buf
        BottomPanel.last_dbout_buf = buf
        break
      end
    end
  end

  if not dbout_buf or not vim.api.nvim_buf_is_valid(dbout_buf) then
    vim.notify('No query output available yet. Run a query with <leader>br', vim.log.levels.INFO, { title = 'Database' })
    return
  end

  hide_terminal_if_visible()
  close_qf_win(false)
  BottomPanel.active_mode = 'dbout'
  BottomPanel.dbout_open = true
  local single_ed = get_single_editor_column_bottom_win()
  local ed = single_ed or get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
  end

  local results_height = BottomPanel.custom_height or math.floor(vim.o.lines * BOTTOM_HEIGHT_RATIO)
  if single_ed then
    vim.cmd('belowright ' .. results_height .. 'split')
  else
    with_opencode_preserved(function()
      vim.cmd('botright ' .. results_height .. 'split')
    end)
  end
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, dbout_buf)
  vim.wo[win].winfixheight = true
  vim.wo[win].winfixbuf = true
  ensure_right_sidebar_precedence()
  refresh_lualine(true)
end

function BottomPanel.open_qf(no_toggle)
  local info = get_win_info()
  if not no_toggle and info.is_qf then
    close_qf_win(false)
    focus_editor()
    return
  end

  hide_terminal_if_visible()
  close_dbout_win(false)
  BottomPanel.active_mode = 'qf'
  BottomPanel.qf_open = true

  local single_ed = get_single_editor_column_bottom_win()
  local ed = single_ed or get_editor_win()
  if ed and vim.api.nvim_win_is_valid(ed) then
    vim.api.nvim_set_current_win(ed)
  end

  local qf_height = BottomPanel.custom_height or math.floor(vim.o.lines * BOTTOM_HEIGHT_RATIO)
  if single_ed then
    vim.cmd('belowright copen ' .. qf_height)
  else
    with_opencode_preserved(function()
      vim.cmd('botright copen ' .. qf_height)
    end)
  end
  local win = vim.api.nvim_get_current_win()
  local buf = vim.api.nvim_win_get_buf(win)
  vim.b[buf].panel_zone = 'bottom'
  vim.b[buf].panel_type = 'qf'
  BottomPanel.last_qf_buf = buf
  vim.wo[win].winfixheight = true
  vim.wo[win].winfixbuf = true
  ensure_right_sidebar_precedence()
  refresh_lualine(true)
end

function BottomPanel.open_slot(slot_idx)
  local tracker_ok, tracker = pcall(require, 'utils.terminal-tracker')
  local items = {}
  if tracker_ok and tracker.get_terminals then
    tracker.invalidate()
    items = tracker.get_terminals()
  end

  local target = items[slot_idx]
  if target then
    if target.kind == 'dbout' then
      if vim.api.nvim_get_mode().mode == 't' then
        vim.cmd 'stopinsert'
      end
      BottomPanel.open_dbout(true)
      return
    elseif target.kind == 'qf' then
      if vim.api.nvim_get_mode().mode == 't' then
        vim.cmd 'stopinsert'
      end
      BottomPanel.open_qf(true)
      return
    else
      BottomPanel.open_terminal(target.id, true)
      return
    end
  end

  -- Pressing an empty slot number spawns a new terminal with the lowest unused ID
  local used_ids = {}
  for _, it in ipairs(items) do
    if it.kind == 'terminal' and type(it.id) == 'number' then
      used_ids[it.id] = true
    end
  end
  local new_id = 1
  while used_ids[new_id] do
    new_id = new_id + 1
  end
  BottomPanel.open_terminal(new_id, true)
end

function BottomPanel.toggle_active(count)
  local explicit_count = (count and count > 0 and count) or (vim.v.count > 0 and vim.v.count) or nil
  if explicit_count then
    BottomPanel.open_slot(explicit_count)
    return
  end
  local target_count = BottomPanel.active_terminal_count or 1

  local info = get_win_info()

  -- 1. If currently inside dbout / sqmeow-result, hide it
  if info.is_dbout then
    close_dbout_win(false)
    focus_editor()
    return
  end

  -- 1b. If currently inside quickfix, hide it
  if info.is_qf then
    close_qf_win(false)
    focus_editor()
    return
  end

  -- 2. If currently inside a terminal:
  if info.is_terminal then
    hide_terminal_if_visible()
    focus_editor()
    return
  end

  -- 3. If currently in an explorer/sidebar, focus existing bottom output or open it
  local existing_bot = find_win_type 'is_terminal'
  if existing_bot and vim.api.nvim_win_is_valid(existing_bot) then
    focus_panel_win(existing_bot)
    return
  end

  -- 4. If in editor and dbout or qf mode is active
  if BottomPanel.active_mode == 'dbout' and BottomPanel.dbout_open and BottomPanel.last_dbout_buf and vim.api.nvim_buf_is_valid(BottomPanel.last_dbout_buf) then
    BottomPanel.open_dbout(true)
    return
  end
  if BottomPanel.active_mode == 'qf' and BottomPanel.qf_open then
    BottomPanel.open_qf(true)
    return
  end

  -- 5. Otherwise, toggle the persistent Snacks terminal with target_count
  BottomPanel.open_terminal(target_count)
end

BottomPanel.hide_terminal = hide_terminal_if_visible
BottomPanel.close_dbout = close_dbout_win
BottomPanel.close_qf = close_qf_win
BottomPanel.ensure_precedence = ensure_right_sidebar_precedence

-------------------------------------------------------------------------------
-- Spatial Navigation Functions
-------------------------------------------------------------------------------

local function smart_navigate_right()
  prepare_nav()
  local cur_win = vim.api.nvim_get_current_win()
  local info = get_win_info(cur_win)

  -- 1. If currently inside any right panel: close it and return to editor
  if is_right_panel(info) then
    RightPanel.close_all()
    focus_editor()
    return
  end

  -- 2. Check if there is a window to the right
  local target_winnr = vim.fn.winnr 'l'
  if target_winnr ~= vim.fn.winnr() then
    local target_win = vim.fn.win_getid(target_winnr)
    local target_info = get_win_info(target_win)

    if info.is_editor and target_info.is_editor then
      vim.api.nvim_set_current_win(target_win)
      return
    end

    if (info.is_terminal and target_info.is_terminal) or is_right_panel(target_info) then
      focus_panel_win(target_win)
      return
    end
  end

  -- 3. We are at the rightmost boundary: toggle/focus the active right panel
  RightPanel.toggle_active()
end

local function smart_navigate_left()
  prepare_nav()
  local cur_win = vim.api.nvim_get_current_win()
  local info = get_win_info(cur_win)

  -- 1. If inside any right-side panel, jump directly back into the Code Editor
  if is_right_panel(info) then
    focus_editor()
    return
  end

  -- 2. Check if there is a window to the left
  local target_winnr = vim.fn.winnr 'h'
  if target_winnr ~= vim.fn.winnr() then
    local target_win = vim.fn.win_getid(target_winnr)
    local target_info = get_win_info(target_win)

    if info.is_editor and target_info.is_editor then
      vim.api.nvim_set_current_win(target_win)
      return
    end

    if info.is_terminal and target_info.is_terminal then
      focus_panel_win(target_win)
      return
    end
  end

  -- 3. If in bottom panel and at leftmost boundary: cycle to next bottom panel item!
  if info.is_terminal then
    local tracker_ok, tracker = pcall(require, 'utils.terminal-tracker')
    if tracker_ok and tracker.get_terminals then
      local terms = tracker.get_terminals()
      if #terms > 1 then
        local next_slot = 1
        for i, t in ipairs(terms) do
          if t.buf == info.buf then
            next_slot = (i % #terms) + 1
            break
          end
        end
        BottomPanel.open_slot(next_slot)
        return
      end
    end
    return
  end

  try_wincmd 'h'
end

local function smart_navigate_up()
  prepare_nav()
  local info = get_win_info(vim.api.nvim_get_current_win())

  if info.is_terminal then
    focus_editor()
    return
  end

  try_wincmd 'k'
end

local function smart_navigate_down()
  prepare_nav()
  local cur_win = vim.api.nvim_get_current_win()
  local info = get_win_info(cur_win)
  local count = vim.v.count > 0 and vim.v.count or nil

  -- If inside a stacked Right Panel (e.g. Neogit Commit Editor above NeogitStatus, or Dockyard above LogLens/Detail), step down within the Right Panel first
  if info.is_neogit or info.is_dockyard then
    local target_winnr = vim.fn.winnr 'j'
    if target_winnr ~= vim.fn.winnr() then
      local target_win = vim.fn.win_getid(target_winnr)
      local tinfo = get_win_info(target_win)
      if tinfo.is_neogit or tinfo.is_dockyard then
        vim.api.nvim_set_current_win(target_win)
        return
      end
    end
  end

  -- If inside an Editor split with another horizontal Editor split below it, step down to that Editor split first
  if info.is_editor then
    local target_winnr = vim.fn.winnr 'j'
    if target_winnr ~= vim.fn.winnr() then
      local target_win = vim.fn.win_getid(target_winnr)
      if get_win_info(target_win).is_editor then
        vim.api.nvim_set_current_win(target_win)
        return
      end
    end
  end

  if info.is_terminal then
    BottomPanel.toggle_active(count)
    return
  end

  local bot_win = find_win_type 'is_terminal'
  if bot_win and vim.api.nvim_win_is_valid(bot_win) then
    if count then
      BottomPanel.open_terminal(count)
    else
      focus_panel_win(bot_win)
    end
    return
  end

  BottomPanel.toggle_active(count)
end

-------------------------------------------------------------------------------
-- Window Resizing (<M-H/J/K/L> & <C-w>=)
-------------------------------------------------------------------------------

local function record_split_ratios(info_key)
  vim.schedule(function()
    local wins = {}
    local total_w = 0
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(w) and get_win_info(w)[info_key] then
        table.insert(wins, w)
        total_w = total_w + vim.api.nvim_win_get_width(w)
      end
    end
    if total_w > 0 then
      for _, w in ipairs(wins) do
        vim.w[w].custom_split_ratio = vim.api.nvim_win_get_width(w) / total_w
      end
    end
  end)
end

local function smart_resize_width(delta)
  local cur_win = vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(cur_win) then
    return
  end

  local info = get_win_info(cur_win)
  local right_mode = get_right_panel_mode(info)
  if right_mode then
    delta = -delta
  end

  local new_w = math.max(12, vim.api.nvim_win_get_width(cur_win) + delta)
  pcall(vim.api.nvim_win_set_width, cur_win, new_w)
  local actual_w = vim.api.nvim_win_get_width(cur_win)

  RightPanel.custom_widths = RightPanel.custom_widths or {}
  if right_mode then
    RightPanel.custom_widths[right_mode] = actual_w
  elseif info.is_editor then
    RightPanel.has_custom_editor_widths = true
    record_split_ratios 'is_editor'
  elseif info.is_terminal then
    RightPanel.has_custom_bottom_widths = true
    record_split_ratios 'is_terminal'
  end
end

local function smart_resize_height(delta)
  local cur_win = vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(cur_win) then
    return
  end

  local info = get_win_info(cur_win)
  local new_h = math.max(4, vim.api.nvim_win_get_height(cur_win) + delta)
  pcall(vim.api.nvim_win_set_height, cur_win, new_h)

  if info.is_terminal then
    BottomPanel.custom_height = vim.api.nvim_win_get_height(cur_win)
  elseif info.is_editor then
    RightPanel.has_custom_editor_heights = true
    local col = vim.api.nvim_win_get_position(cur_win)[2]
    vim.schedule(function()
      local stack = {}
      local total_h = 0
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
        if vim.api.nvim_win_is_valid(w) then
          local cfg = vim.api.nvim_win_get_config(w)
          if (not cfg.relative or cfg.relative == '') and get_win_info(w).is_editor and vim.api.nvim_win_get_position(w)[2] == col then
            table.insert(stack, w)
            total_h = total_h + vim.api.nvim_win_get_height(w)
          end
        end
      end
      if total_h > 0 and #stack > 1 then
        for _, w in ipairs(stack) do
          vim.w[w].custom_height_ratio = vim.api.nvim_win_get_height(w) / total_h
        end
      end
    end)
  end
end

-------------------------------------------------------------------------------
-- Window Split Actions
-------------------------------------------------------------------------------

local function editor_split(direction)
  local info = get_win_info(vim.api.nvim_get_current_win())
  if info.is_terminal and direction == 'vertical' then
    BottomPanel.split_terminal()
    return
  end

  focus_editor()
  if direction == 'horizontal' then
    RightPanel.has_custom_editor_heights = false
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(w) and get_win_info(w).is_editor then
        vim.w[w].custom_height_ratio = nil
      end
    end
    vim.cmd 'split'
  else
    RightPanel.has_custom_editor_widths = false
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(w) and get_win_info(w).is_editor then
        vim.w[w].custom_split_ratio = nil
      end
    end
    vim.cmd 'vsplit'
  end
  ensure_right_sidebar_precedence()
end

local function smart_close_window(fallback_close_fn)
  local cur_win = vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(cur_win) then
    return
  end
  local info = get_win_info(cur_win)

  if is_right_panel(info) then
    RightPanel.close_all()
    focus_editor()
    return
  end

  if info.is_terminal then
    local bot_wins = {}
    for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      if vim.api.nvim_win_is_valid(w) and get_win_info(w).is_terminal then
        table.insert(bot_wins, w)
      end
    end
    if #bot_wins > 1 then
      pcall(vim.api.nvim_win_close, cur_win, true)
    else
      BottomPanel.close_all()
    end
    focus_editor()
    return
  end

  local editor_count = 0
  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if vim.api.nvim_win_is_valid(w) and get_win_info(w).is_editor then
      editor_count = editor_count + 1
    end
  end

  if editor_count > 1 then
    pcall(vim.api.nvim_win_close, cur_win, false)
    ensure_right_sidebar_precedence()
  elseif fallback_close_fn then
    fallback_close_fn()
  end
end

-------------------------------------------------------------------------------
-- Session Stability Helpers
-------------------------------------------------------------------------------

local TRANSIENT_FT = {
  ['sqmeow-drawer'] = true,
  ['sqmeow-result'] = true,
  ['sqmeow-erd'] = true,
  ['sqmeow-explain'] = true,
  ['sqmeow-output'] = true,
  dbui = true,
  dbout = true,
  snacks_dashboard = true,
  snacks_terminal = true,
  dockyard = true,
  ['dockyard-logs'] = true,
  ['dockyard-files'] = true,
  dockyard_popup = true,
  ['grug-far'] = true,
  ['grug-far-help'] = true,
  ['grug-far-history'] = true,
  ['jira-board'] = true,
}

local function is_database_or_transient_buf(buf)
  if not vim.api.nvim_buf_is_valid(buf) then
    return false
  end
  local ft = vim.bo[buf].filetype
  if TRANSIENT_FT[ft] or ft:match '^Neogit' ~= nil or ft:match '^Diffview' ~= nil then
    return true
  end
  local bname = vim.api.nvim_buf_get_name(buf)
  if
    (bname:match '^%[Preview:' or bname:match '^%[Alter:' or bname:match '^%[Routine:' or vim.b[buf].is_preview_buffer) and vim.bo[buf].buftype == 'nofile'
  then
    return true
  end
  if bname:find '/db_ui/' ~= nil or bname:match '%.sqlite%d?$' or bname:match '%.db$' then
    return true
  end
  return false
end

local function cleanup_panels_before_save()
  RightPanel.close_all()
  BottomPanel.close_all()

  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(win) then
      local cfg = vim.api.nvim_win_get_config(win)
      if cfg.relative ~= '' then
        pcall(vim.api.nvim_win_close, win, true)
      else
        local buf = vim.api.nvim_win_get_buf(win)
        if is_database_or_transient_buf(buf) and #vim.api.nvim_list_wins() > 1 then
          pcall(vim.api.nvim_win_close, win, true)
        end
      end
    end
  end

  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if is_database_or_transient_buf(buf) then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
end

local function get_real_editor_bufs()
  local real_bufs = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_valid(buf) and vim.bo[buf].buflisted and vim.bo[buf].buftype == '' and vim.api.nvim_buf_get_name(buf) ~= '' then
      if not is_database_or_transient_buf(buf) then
        table.insert(real_bufs, buf)
      end
    end
  end
  return real_bufs
end

-------------------------------------------------------------------------------
-- Autocommand Setup
-------------------------------------------------------------------------------

local function setup_autocmds()
  local layout_lock_group = vim.api.nvim_create_augroup('UserLayoutLock', { clear = true })

  vim.api.nvim_create_autocmd({ 'WinEnter', 'BufWinEnter' }, {
    group = layout_lock_group,
    callback = function()
      local win = vim.api.nvim_get_current_win()
      if not vim.api.nvim_win_is_valid(win) then
        return
      end
      local cfg = vim.api.nvim_win_get_config(win)
      if (not cfg.relative or cfg.relative == '') and get_win_info(win).is_editor then
        last_editor_win = win
        vim.wo[win].winfixbuf = false
        vim.wo[win].winfixwidth = false
        vim.wo[win].winfixheight = false
      end
    end,
    desc = 'Track last focused non-floating editor window for multi-split navigation',
  })

  vim.api.nvim_create_autocmd({ 'FileType', 'BufWinEnter' }, {
    group = layout_lock_group,
    pattern = '*',
    callback = function(args)
      local buf = args.buf
      if not vim.api.nvim_buf_is_valid(buf) then
        return
      end

      local ft = vim.bo[buf].filetype
      if ft == 'snacks_picker_preview' or ft == 'snacks_picker_input' then
        vim.bo[buf].buflisted = false
        return
      end

      local win = vim.fn.bufwinid(buf)
      if not (win and win ~= -1 and vim.api.nvim_win_is_valid(win)) then
        return
      end

      local cfg = vim.api.nvim_win_get_config(win)
      if cfg.relative and cfg.relative ~= '' then
        return
      end

      local info = get_win_info(win)
      local right_mode = get_right_panel_mode(info)

      if right_mode or is_right_panel(info) then
        vim.bo[buf].buflisted = false
        local spec = right_mode and RIGHT_PANELS[right_mode] or nil
        vim.wo[win].winfixbuf = spec and spec.winfixbuf or false
        vim.wo[win].winfixwidth = true

        if right_mode == 'neogit' or right_mode == 'dockyard' or right_mode == 'grugfar' or right_mode == 'jira' then
          vim.b[buf].panel_zone = 'right'
          vim.b[buf].panel_type = right_mode
          vim.wo[win].spell = false
          RightPanel.active_mode = right_mode

          local should_wrap = (spec and spec.wrap) or (right_mode == 'jira' and ft ~= 'jira-board')
          if right_mode == 'jira' then
            vim.wo[win].wrap = should_wrap
          end
          if should_wrap then
            vim.wo[win].wrap = true
            vim.wo[win].linebreak = true
            vim.wo[win].breakindent = true
          end

          vim.schedule(function()
            if vim.api.nvim_win_is_valid(win) then
              if right_mode == 'jira' then
                vim.wo[win].wrap = should_wrap
              elseif spec and spec.wrap then
                vim.wo[win].wrap = true
                vim.wo[win].linebreak = true
                vim.wo[win].breakindent = true
              end
            end
            ensure_right_sidebar_precedence()
            refresh_lualine()
          end)
        end
      elseif info.is_dbout then
        vim.bo[buf].buflisted = false
        vim.b[buf].panel_zone = 'bottom'
        vim.b[buf].panel_type = 'dbout'
        BottomPanel.last_dbout_buf = buf
        BottomPanel.dbout_open = true
        BottomPanel.active_mode = 'dbout'
        hide_terminal_if_visible()
        close_qf_win(false)
        if vim.api.nvim_win_is_valid(win) then
          vim.wo[win].winfixbuf = true
          vim.wo[win].winfixheight = true
          vim.schedule(ensure_right_sidebar_precedence)
        end
      elseif info.is_qf then
        vim.bo[buf].buflisted = false
        vim.b[buf].panel_zone = 'bottom'
        vim.b[buf].panel_type = 'qf'
        BottomPanel.last_qf_buf = buf
        BottomPanel.qf_open = true
        BottomPanel.active_mode = 'qf'
        hide_terminal_if_visible()
        close_dbout_win(false)
        if vim.api.nvim_win_is_valid(win) then
          vim.wo[win].winfixbuf = true
          vim.wo[win].winfixheight = true
          vim.schedule(ensure_right_sidebar_precedence)
        end
      elseif info.is_terminal then
        vim.bo[buf].buflisted = false
        vim.wo[win].winfixbuf = true
        vim.wo[win].winfixheight = true
      elseif info.is_editor then
        vim.wo[win].winfixbuf = false
        vim.wo[win].winfixwidth = false
        vim.wo[win].winfixheight = false
      end
    end,
  })

  local layout_pass_pending = false
  local layout_pass_needs_precedence = false
  local function schedule_layout_pass(full_precedence)
    if full_precedence then
      layout_pass_needs_precedence = true
    end
    if layout_pass_pending then
      return
    end
    layout_pass_pending = true
    vim.schedule(function()
      local do_precedence = layout_pass_needs_precedence
      layout_pass_pending = false
      layout_pass_needs_precedence = false
      if vim.v.exiting ~= vim.NIL and vim.v.exiting ~= nil then
        return
      end
      if vim.t.diffview_view_initialized then
        return
      end

      local editor_win = get_editor_win()
      if not editor_win then
        local non_editor_exists = false
        for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
          if vim.api.nvim_win_is_valid(w) then
            local cfg = vim.api.nvim_win_get_config(w)
            if not cfg.relative or cfg.relative == '' then
              local info = get_win_info(w)
              if is_right_panel(info) or info.is_terminal then
                non_editor_exists = true
                break
              end
            end
          end
        end

        if non_editor_exists then
          vim.cmd 'topleft split'
          local new_win = vim.api.nvim_get_current_win()
          vim.wo[new_win].winfixbuf = false
          vim.wo[new_win].winfixwidth = false
          vim.wo[new_win].winfixheight = false
          vim.cmd 'enew'
          ensure_right_sidebar_precedence()
          return
        end
      end

      if do_precedence then
        ensure_right_sidebar_precedence()
      else
        equalize_splits()
      end
    end)
  end

  vim.api.nvim_create_autocmd('WinNew', {
    group = layout_lock_group,
    callback = function()
      if vim.v.exiting ~= vim.NIL and vim.v.exiting ~= nil or vim.t.diffview_view_initialized then
        return
      end
      local new_win = vim.api.nvim_get_current_win()
      local cfg = vim.api.nvim_win_is_valid(new_win) and vim.api.nvim_win_get_config(new_win) or nil
      if cfg and cfg.relative and cfg.relative ~= '' then
        return
      end
      local info = vim.api.nvim_win_is_valid(new_win) and get_win_info(new_win) or nil
      local is_panel = info and (is_right_panel(info) or info.is_terminal)
      schedule_layout_pass(is_panel)
    end,
    desc = 'Auto-equalize splits and enforce panel geometry when a new window opens',
  })

  vim.api.nvim_create_autocmd('WinClosed', {
    group = layout_lock_group,
    callback = function()
      if vim.v.exiting ~= vim.NIL and vim.v.exiting ~= nil or vim.t.diffview_view_initialized then
        return
      end
      schedule_layout_pass(true)
    end,
    desc = 'Prevent sidebars from overtaking screen when editor windows close and auto-equalize splits',
  })

  vim.api.nvim_create_autocmd('VimResized', {
    group = layout_lock_group,
    callback = function()
      if vim.t.diffview_view_initialized then
        return
      end
      schedule_layout_pass(true)
    end,
    desc = 'Auto-equalize splits and enforce sidebar geometry on terminal resize',
  })

  local session_stability_group = vim.api.nvim_create_augroup('UserSessionStability', { clear = true })

  vim.api.nvim_create_autocmd('User', {
    pattern = 'PersistenceSavePre',
    group = session_stability_group,
    callback = cleanup_panels_before_save,
  })

  vim.api.nvim_create_autocmd('VimLeavePre', {
    group = session_stability_group,
    callback = function()
      cleanup_panels_before_save()
      local real_bufs = get_real_editor_bufs()
      if #real_bufs == 0 then
        pcall(function()
          require('persistence').stop()
        end)
      end
    end,
  })

  vim.api.nvim_create_autocmd('User', {
    pattern = 'PersistenceLoadPost',
    group = session_stability_group,
    callback = function()
      vim.schedule(function()
        for _, win in ipairs(vim.api.nvim_list_wins()) do
          if vim.api.nvim_win_is_valid(win) then
            local buf = vim.api.nvim_win_get_buf(win)
            if is_database_or_transient_buf(buf) then
              if #vim.api.nvim_list_wins() > 1 then
                pcall(vim.api.nvim_win_close, win, true)
              end
              pcall(vim.api.nvim_buf_delete, buf, { force = true })
            end
          end
        end

        local real_bufs = get_real_editor_bufs()
        if #real_bufs > 0 then
          for _, win in ipairs(vim.api.nvim_list_wins()) do
            if vim.api.nvim_win_is_valid(win) then
              local b = vim.api.nvim_win_get_buf(win)
              local ft = vim.bo[b].filetype
              local bname = vim.api.nvim_buf_get_name(b)
              if ft == 'snacks_dashboard' then
                if #vim.api.nvim_list_wins() > 1 then
                  pcall(vim.api.nvim_win_close, win, true)
                else
                  pcall(vim.api.nvim_win_set_buf, win, real_bufs[1])
                end
              elseif bname == '' and not vim.bo[b].modified and vim.bo[b].buftype == '' then
                pcall(vim.api.nvim_win_set_buf, win, real_bufs[1])
              end
            end
          end
        end
      end)
    end,
  })

  -- Track active terminal instance automatically when entering a terminal buffer
  vim.api.nvim_create_autocmd({ 'BufEnter', 'TermOpen' }, {
    group = layout_lock_group,
    callback = function(args)
      local st = vim.b[args.buf].snacks_terminal
      local is_opencode = tostring(st and st.cmd or ''):find 'opencode' or vim.b[args.buf].panel_type == 'opencode'
      if is_opencode then
        vim.b[args.buf].panel_zone = 'right'
        vim.b[args.buf].panel_type = 'opencode'
      elseif st and st.id then
        vim.b[args.buf].panel_zone = 'bottom'
        vim.b[args.buf].panel_type = 'terminal'
        BottomPanel.active_terminal_count = st.id
        BottomPanel.active_mode = 'terminal'
      end
    end,
  })
end

-------------------------------------------------------------------------------
-- Module Exports & Global Bridges
-------------------------------------------------------------------------------

Layout.RightPanel = RightPanel
Layout.BottomPanel = BottomPanel
Layout.get_win_info = get_win_info
Layout.get_editor_win = get_editor_win
Layout.get_right_sidebar_win = get_right_sidebar_win
Layout.equalize_splits = equalize_splits
Layout.reset_window_layout = reset_window_layout
Layout.editor_split = editor_split
Layout.smart_close_window = smart_close_window
Layout.navigate_right = smart_navigate_right
Layout.navigate_left = smart_navigate_left
Layout.navigate_up = smart_navigate_up
Layout.navigate_down = smart_navigate_down
Layout.resize_width = smart_resize_width
Layout.resize_height = smart_resize_height
Layout.cleanup_panels_before_save = cleanup_panels_before_save
Layout.get_real_editor_bufs = get_real_editor_bufs

-- Global backward-compatibility bridges
_G.RightPanel = RightPanel
_G.BottomPanel = BottomPanel
_G.smart_resize_width = smart_resize_width

-- Initialize autocommands immediately upon load
setup_autocmds()

return Layout
