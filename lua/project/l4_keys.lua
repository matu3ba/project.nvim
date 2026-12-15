---layer 4: key bindings and api
-- uses slot based marking and selection

local l1_proj = require 'project.l1_proj'
local l2_pl = require 'project.l2_pl'
local l3_eval = require 'project.l3_eval'

local M = {}

local slot_keys = { 'j', 'k', 'l', 'u', 'i', 'o' }

---@return string projecthash
---@return string root_dir
local function current_project()
  -- if file, return bufpath, else ''
  -- local bufname = vim.bo[0].buftype == '' and vim.api.nvim_buf_get_name(0) or ''
  local editor_cwd = vim.fn.getcwd()
  local root = l1_proj.get_project_root(editor_cwd)
  local abs_root = l1_proj.norm_abspath(root)
  local projecthash = vim.fn.sha256(abs_root):sub(1, 16)
  return projecthash, abs_root
end

---@param slot integer 1..6
M.mark_file = function(slot)
  if vim.bo[0].buftype ~= '' then return end
  local path = l1_proj.norm_abspath(vim.api.nvim_buf_get_name(0))
  if path == '' then return end

  local projecthash, root = current_project()
  l1_proj.add_project(root)
  if l2_pl.get_payload(projecthash, slot) == nil then l2_pl.read_project_payloads(projecthash) end
  l2_pl.set_payload(projecthash, slot, { ty = 'file', path = path })
  l2_pl.write_payload(projecthash, slot)
end

---@param slot integer 1..6
M.nav_file = function(slot)
  local projecthash, _root = current_project()
  if l2_pl.get_payload(projecthash, slot) == nil then l2_pl.read_project_payloads(projecthash) end
  l3_eval.exec(projecthash, slot)
end

---@param projecthash string
---@param slot integer 1..6
---@param cwd string cwd for project and term
---@param opts? { focus?: boolean }
---@return integer? bufnr
---@return integer? chan
---@return string|ProcEntry? info Error message on failure, or debug info table if already running
M.ensure_term = function(projecthash, slot, cwd, opts)
  local term_slot = slot + 6
  if l2_pl.get_payload(projecthash, term_slot) == nil then l2_pl.read_project_payloads(projecthash) end
  if not l2_pl.get_payload(projecthash, term_slot) then
    l1_proj.add_project(cwd)
    l2_pl.set_payload(projecthash, term_slot, { ty = 'term', cwd = cwd })
    l2_pl.write_payload(projecthash, term_slot)
  end

  local status, info = l3_eval.exec(projecthash, term_slot, opts)
  if status ~= 0 and status ~= 4 then return nil, nil, info end

  local entry, running = l3_eval.get_proc(projecthash, term_slot)
  if not running or not entry or not entry.buf then return nil, nil, 'error: Terminal unavailable.' end
  return entry.buf, entry.job_id, info
end

---@param projecthash string Project_hash
---@param slot integer 1..6
---@param cwd string Project and shell dir
M.goto_term = function(projecthash, slot, cwd) M.ensure_term(projecthash, slot, cwd, { focus = true }) end

---Fast command dispatch using pre-resolved `projecthash` (no `current_project()` or payload I/O).
---Assumes `M.ensure_term(slot)` has already been called once for this terminal.
---@param projecthash string
---@param slot integer 1..6
---@param cmd string|string[]
---@param opts? { focus?: boolean, newline?: boolean }
---@return boolean ok
---@return string? err
M.term_cmd = function(projecthash, slot, cmd, opts)
  -- opts = opts or {}
  local entry, running = l3_eval.get_proc(projecthash, slot + 6)
  if not running or not entry or entry.job_id <= 0 or not entry.buf or not vim.api.nvim_buf_is_valid(entry.buf) then return false, 'error: Terminal not running.' end

  if opts and opts.focus and entry.buf and vim.api.nvim_buf_is_valid(entry.buf) then vim.api.nvim_set_current_buf(entry.buf) end

  local data ---@type string
  if type(cmd) == 'string' then
    data = cmd
  else
    data = table.concat(cmd, '\n')
  end
  if data == '' then return true, nil end

  local has_trailing_nl = data:match '\r?\n$' ~= nil
  local send_nl = (opts == nil or opts.newline ~= false) and not has_trailing_nl
  local ok, err = pcall(vim.api.nvim_buf_call, entry.buf, function()
    vim.api.nvim_paste(data, false, -1)
    if send_nl then vim.fn.chansend(entry.job_id, '\r') end
  end)

  if not ok then return false, 'error: Failed to send command to terminal: ' .. tostring(err) end
  return true, nil
end

---@param motion_type 'line'|'char'|'block'
---@return string[]
local function get_operator_lines(motion_type)
  local s_pos = vim.api.nvim_buf_get_mark(0, '[')
  local e_pos = vim.api.nvim_buf_get_mark(0, ']')
  local s_row, s_col = s_pos[1], s_pos[2]
  local e_row, e_col = e_pos[1], e_pos[2]
  if s_row == 0 or e_row == 0 then return {} end

  if motion_type == 'line' then return vim.api.nvim_buf_get_lines(0, s_row - 1, e_row, false) end

  local raw_lines = vim.api.nvim_buf_get_lines(0, s_row - 1, e_row, false)
  if #raw_lines == 0 then return {} end

  if motion_type == 'char' then
    local last_idx = #raw_lines
    local last_line = raw_lines[last_idx]
    assert(last_line)
    local end_1b = e_col + 1
    local clamped_end = end_1b <= #last_line and (end_1b + vim.str_utf_end(last_line, end_1b)) or #last_line
    return vim.api.nvim_buf_get_text(0, s_row - 1, s_col, e_row - 1, clamped_end, {})
  end

  local min_col = math.min(s_col, e_col)
  local max_col_1b = math.max(s_col, e_col) + 1
  local block = {}
  for i, line in ipairs(raw_lines) do
    local start_1b = min_col + 1
    if start_1b <= #line then start_1b = start_1b + vim.str_utf_start(line, start_1b) end
    local char_end = max_col_1b <= #line and (max_col_1b + vim.str_utf_end(line, max_col_1b)) or #line
    block[i] = line:sub(start_1b, char_end)
  end
  return block
end

---@param projecthash string Project_hash
---@param slot integer 1..6
---@param cwd string Path to cwd for term creation
---@return fun(motion_type: 'line'|'char'|'block')
local function make_send_lines_op(projecthash, slot, cwd)
  return function(motion_type)
    local lines = get_operator_lines(motion_type)
    if #lines == 0 or (#lines == 1 and vim.trim(lines[1]) == '') then return end

    if not M.term_cmd(projecthash, slot, lines) then
      local _bufnr, _chan, _proc_entry = M.ensure_term(projecthash, slot, cwd)
      M.term_cmd(projecthash, slot, lines)
    end
  end
end

---@param slot integer 1..6
---@param is_visual boolean
local function trigger_send_lines(slot, is_visual)
  local projecthash, root_dir = current_project()
  local _proc_entry, running = l3_eval.get_proc(projecthash, slot + 6)
  if not running then
    local _bufnr, _chan, _proc_entry = M.ensure_term(projecthash, slot, root_dir)
  end

  vim.go.operatorfunc = make_send_lines_op(projecthash, slot, root_dir)

  if is_visual then
    vim.api.nvim_feedkeys('g@', 'nx', false)
  else
    vim.api.nvim_feedkeys('g@_', 'nx', false)
  end
end

---@param text string
---@param root string
---@return table? payload
local function parse_proc_payload(text, root)
  local trimmed = vim.trim(text)
  if trimmed == '' then return nil end

  if trimmed:sub(1, 1) == '{' then
    local ok, decoded = pcall(vim.json.decode, trimmed)
    if ok and type(decoded) == 'table' then
      decoded.ty = decoded.ty or 'proc'
      if decoded.cwd == nil then decoded.cwd = root end
      return decoded
    end
    -- vim.notify('Invalid JSON payload: ' .. tostring(decoded), vim.log.levels.ERROR)
    return nil
  end

  local argv = vim.split(trimmed, '%s+', { trimempty = true })
  if #argv == 0 then return nil end
  return { ty = 'proc', cmd = argv, cwd = root }
end

---@param slot integer 1..6
---@param projecthash string
---@param root string
---@return fun(motion_type: 'line'|'char'|'block')
local function make_spawn_proc_op(slot, projecthash, root)
  local proc_slot = slot + 12
  return function(motion_type)
    local lines = get_operator_lines(motion_type)
    if #lines == 0 or (#lines == 1 and vim.trim(lines[1]) == '') then return end

    local payload = parse_proc_payload(table.concat(lines, ' '), root)
    if not payload then return end

    local entry, running = l3_eval.get_proc(projecthash, proc_slot)
    if running and entry then
      vim.notify(string.format('Slot %d already running (pid=%d)', proc_slot, entry.pid), vim.log.levels.WARN)
      return
    end

    l1_proj.add_project(root)
    if l2_pl.get_payload(projecthash, proc_slot) == nil then l2_pl.read_project_payloads(projecthash) end
    l2_pl.set_payload(projecthash, proc_slot, payload)
    l2_pl.write_payload(projecthash, proc_slot)
    local status, err = l3_eval.exec(projecthash, proc_slot)
    if status ~= 0 then vim.notify(tostring(err), vim.log.levels.ERROR) end
  end
end

---@param slot integer 1..6
---@param is_visual boolean
local function trigger_spawn_proc(slot, is_visual)
  local projecthash, root = current_project()
  vim.go.operatorfunc = make_spawn_proc_op(slot, projecthash, root)

  if is_visual then
    vim.api.nvim_feedkeys('g@', 'nx', false)
  else
    vim.api.nvim_feedkeys('g@_', 'nx', false)
  end
end

-- assume: M.setup() is only called once.
M.setup = function()
  local opts = { silent = true }
  for slot, key in ipairs(slot_keys) do
    vim.keymap.set('n', '<leader>' .. key, function() M.nav_file(slot) end, opts)
    vim.keymap.set('n', '<leader>m' .. key, function() M.mark_file(slot) end, opts)
    vim.keymap.set('n', '<leader>c' .. key, function()
      local proj_hash, proj_dir = current_project()
      M.goto_term(proj_hash, slot, proj_dir)
    end, opts)
    -- stores selection in docs relative to cursor position, so dot repeat
    -- breaks if cursor is moved in or out of document
    vim.keymap.set('n', ';' .. key, function() trigger_send_lines(slot, false) end, opts)
    vim.keymap.set('x', ';' .. key, function() trigger_send_lines(slot, true) end, opts)
    vim.keymap.set('n', ',' .. key, function() trigger_spawn_proc(slot, false) end, opts)
    vim.keymap.set('x', ',' .. key, function() trigger_spawn_proc(slot, true) end, opts)
  end
end

return M
