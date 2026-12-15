---layer 3: evaluate json
-- use cases of project plugins
-- 1 root + workspaces; 2 env + vars; 3 exec, tasks + launching; 4 ui, ux, state persistence
---planned project payload
-- {"opt_ns":"opt_namespace:name", ..}
-- {"opt_ns":"opt_namespace:name", "ty":"file/fn/term/proc", ..}

---implemented project payload
-- {"path":"absolute_path_file", "ty":"file"}
-- {"cwd":"absolute_path_dir", "ty":"term", "cmd"?: string|string[]}
-- {"cwd":"absolute_path_dir", "ty":"proc", "cmd": string|string[]}
-- {"ty":"fn", "fn": function|string, "args"?: any[]}

local l2_pl = require 'project.l2_pl'

---@class ProcEntry
---@field pid integer OS process ID
---@field job_id integer Neovim channel/job ID (0 if spawned via vim.system)
---@field sys? vim.SystemObj Present when spawned via vim.system (ty="proc")
---@field buf? integer Terminal buffer ID (present only when ty="term")
local procs = {} ---@type table<string, ProcEntry> key -> ProcEntry

local M = {}

---@param cmd string|string[]
---@return string[]
local function to_shell_argv(cmd)
  if type(cmd) == 'table' then return cmd end
  local argv = { vim.o.shell }
  for _, flag in ipairs(vim.split(vim.o.shellcmdflag, '%s+', { trimempty = true })) do
    argv[#argv + 1] = flag
  end
  argv[#argv + 1] = cmd
  return argv
end

---@param entry? ProcEntry
---@return boolean
local function is_running(entry)
  if not entry then return false end
  if entry.buf ~= nil and not vim.api.nvim_buf_is_valid(entry.buf) then return false end
  if entry.sys then return not entry.sys:is_closing() end
  if entry.job_id > 0 then return vim.fn.jobwait({ entry.job_id }, 0)[1] == -1 end
  return false
end

---Shared spawn routine for both `term` (PTY + buffer) and `proc` (vim.system).
---@param payload table
---@param key string
---@param is_term boolean
---@return integer status (0 = spawned, 1 = error, 4 = already running)
---@return string|ProcEntry? info Error string on status 1, or active `ProcEntry` on status 4
local function spawn_process(payload, key, is_term)
  local existing = procs[key]
  if is_running(existing) then return 4, existing end

  local cmd = payload.cmd
  if cmd == nil or cmd == '' then
    if not is_term then return 1, 'error: Missing "cmd" for ty="proc".' end
    cmd = vim.o.shell
  elseif type(cmd) ~= 'string' and type(cmd) ~= 'table' then
    return 1, 'error: Invalid "cmd".'
  end

  if payload.cwd ~= nil and type(payload.cwd) ~= 'string' then return 1, 'error: Invalid "cwd".' end

  if is_term then
    if existing and existing.buf and vim.api.nvim_buf_is_valid(existing.buf) then vim.api.nvim_buf_delete(existing.buf, { force = true }) end
    local buf = vim.api.nvim_create_buf(true, false)

    assert(type(cmd) == 'string' or type(cmd) == 'table')
    ---@type string|string[]
    local exec_cmd = cmd
    local job_id = vim.api.nvim_buf_call(buf, function() return vim.fn.jobstart(exec_cmd, { term = true, cwd = payload.cwd }) end)

    if job_id <= 0 then
      if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
      return 1, 'error: Failed to start terminal job.'
    end

    local ok_pid, pid = pcall(vim.fn.jobpid, job_id)
    procs[key] = {
      pid = ok_pid and pid or -1,
      job_id = job_id,
      buf = buf,
    }
    return 0, 'ok'
  end

  local ok_sys, sys_or_err = pcall(vim.system, to_shell_argv(cmd), { cwd = payload.cwd })
  if not ok_sys or not sys_or_err then return 1, 'error: Failed to spawn process: ' .. tostring(sys_or_err) end

  ---@type vim.SystemObj
  local sys = sys_or_err
  procs[key] = {
    pid = sys.pid,
    job_id = 0,
    sys = sys,
  }
  return 0
end

---@type table<string, fun(payload: table, key: string, opts?: table): integer, string|ProcEntry?>
local handlers = {
  file = function(payload)
    if type(payload.path) ~= 'string' or payload.path == '' then return 1, 'error: Missing "path" for ty="file".' end
    local ok, err = pcall(vim.cmd.edit, vim.fn.fnameescape(payload.path))
    if not ok then return 1, 'error: ' .. tostring(err) end
    return 0
  end,

  term = function(payload, key, opts)
    local focus = opts ~= nil and opts.focus == true
    local status, info = spawn_process(payload, key, true)
    if (status == 0 or status == 4) and focus then
      local entry = procs[key]
      if entry and entry.buf and vim.api.nvim_buf_is_valid(entry.buf) then vim.api.nvim_set_current_buf(entry.buf) end
    end
    return status, info
  end,

  proc = function(payload, key) return spawn_process(payload, key, false) end,

  fn = function(payload)
    local target = payload.fn
    local args = type(payload.args) == 'table' and payload.args or {}

    if type(target) == 'function' then
      local ok, err = pcall(target, unpack(args))
      if not ok then return 1, 'error: ' .. tostring(err) end
      return 0
    end

    if type(target) == 'string' and target ~= '' then
      local mod_name, fn_name = target:match '^(.+)%.([^.]+)$'
      if not mod_name or not fn_name then return 1, 'error: Invalid fn string (expected "module.func").' end

      local ok, err = pcall(function()
        local mod = require(mod_name)
        mod[fn_name](unpack(args))
      end)
      if not ok then return 1, 'error: ' .. tostring(err) end
      return 0
    end

    return 1, 'error: Invalid "fn" for ty="fn".'
  end,
}

---@param projecthash string
---@param line_number integer 1-based (1..6 = file, 7..12 = term, 13..18 = proc, 19..24 = fn)
---@param opts? { focus?: boolean }
---@return integer status (0 = ok/spawned, 1 = handler/exec error, 2 = invalid payload, 3 = unknown ty, 4 = already running)
---@return string|ProcEntry? info Error message on 1..3, or active `ProcEntry` (with `.pid`, `.job_id`, `.buf`) on status 4
M.exec = function(projecthash, line_number, opts)
  local payload, err = l2_pl.get_payload(projecthash, line_number)
  if not payload then return 1, err or 'error: Empty slot.' end
  if type(payload) ~= 'table' or type(payload.ty) ~= 'string' or payload.ty == '' then return 2, 'error: Invalid payload or missing "ty".' end
  local handler = handlers[payload.ty]
  if not handler then return 3, 'error: Unknown ty: ' .. payload.ty end
  return handler(payload, projecthash .. ':' .. line_number, opts)
end

---@param projecthash string
---@param line_number integer
---@return ProcEntry? entry
---@return boolean running
M.get_proc = function(projecthash, line_number)
  local key = projecthash .. ':' .. line_number
  local entry = procs[key]
  return entry, is_running(entry)
end

---Caller-controlled cleanup of a tracked process/terminal slot.
---@param projecthash string
---@param line_number integer
M.clear_slot = function(projecthash, line_number) procs[projecthash .. ':' .. line_number] = nil end

return M
