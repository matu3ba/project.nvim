---layer 2: dod-ish payload tracking in projects (idea: hash-based and index-based access)
-- stores and loads json content of projects based on line
--- $ls ~/.local/state/nvim-master/project_deadbeefdeadbeef.txt
--- ~/.local/state/nvim-master/project_deadbeefdeadbeef.txt
--- $cat ~/.local/state/nvim-master/project_deadbeefdeadbeef.txt
--- {"path":"/home/user/my/project.nvim/lua/project/l2_pl.lua","ty":"file"}
--- ..
--- {"cwd":"/home/user/my/project.nvim/","ty":"cmd"}

local projecthash_to_id = {} ---@type table<string, integer>
local projectid_counter = 0
local projectid_line_to_payload = {} ---@type table<integer, table<integer, any>>

local l0_io = require 'project.l0_io'
local l1_proj = require 'project.l1_proj'

local M = {}

M.empty_context = function()
  return {
    projecthash_to_id = {},
    projectid_counter = 0,
    projectid_line_to_payload = {},
  }
end

M.get_context = function()
  return {
    projecthash_to_id = projecthash_to_id,
    projectid_counter = projectid_counter,
    projectid_line_to_payload = projectid_line_to_payload,
  }
end

M.reset = function()
  projecthash_to_id = {}
  projectid_counter = 0
  projectid_line_to_payload = {}
end

---@return integer projectid
local function get_or_create_project_id(projecthash)
  if not projecthash_to_id[projecthash] then
    projectid_counter = projectid_counter + 1
    projecthash_to_id[projecthash] = projectid_counter
    projectid_line_to_payload[projectid_counter] = {}
  end
  return projecthash_to_id[projecthash]
end

M.set_payload = function(projecthash, line_number, payload)
  local projectid = get_or_create_project_id(projecthash)
  projectid_line_to_payload[projectid][line_number] = payload
  return 0
end

--- json?
--- false: "error: No project entry."/empty payload
M.get_payload = function(projecthash, line_number)
  local projectid = projecthash_to_id[projecthash]
  if not projectid then return nil, 'error: No project entry.' end
  local payload = projectid_line_to_payload[projectid][line_number]
  if payload == nil then return false, 'error: Empty payload.' end
  return payload
end

--- 0 "ok"
--- 1 "error: No project entry."
M.rem_payload = function(projecthash, line_number)
  local projectid = projecthash_to_id[projecthash]
  if not projectid then return 1 end
  projectid_line_to_payload[projectid][line_number] = nil
  return 0
end

---@param projecthash string
---@return integer status (0 = ok, 1 = error, 3 = write error)
---@return string? err
M.write_project_payloads = function(projecthash)
  local projectid = projecthash_to_id[projecthash]
  if not projectid then return 1, 'error: No project entry.' end

  local line_map = projectid_line_to_payload[projectid]
  local max_line = 0
  for line_num in pairs(line_map) do
    if line_num > max_line then max_line = line_num end
  end

  local out = {}
  for i = 1, max_line do
    if line_map[i] == nil then
      out[i] = ''
    else
      local ok, encoded = pcall(vim.json.encode, line_map[i])
      if not ok then return 1, 'error: Encode failed at line ' .. i end
      out[i] = encoded
    end
  end

  local st, err = l0_io.write_file(l1_proj.project_filepath_by_hash(projecthash), table.concat(out, '\n'))
  return st ~= 0 and (2 + st) or 0, err
end

M.write_payload = function(projecthash, line_number)
  if not M.get_payload(projecthash, line_number) then return 1, 'error: Empty payload.' end
  return M.write_project_payloads(projecthash)
end

---@return integer status (0 = ok, >0 = error)
---@return string? err
M.write_all_projects_payloads = function()
  for projecthash in pairs(projecthash_to_id) do
    local st, err = M.write_project_payloads(projecthash)
    if st ~= 0 then return st, err end
  end
  return 0
end

---@param projecthash string
---@param target_line integer?
---@return integer status (0 = ok, 1 = error, 3 = read error)
---@return string? err
local function read_lines(projecthash, target_line)
  local content, read_err = l0_io.read_file(l1_proj.project_filepath_by_hash(projecthash))
  if not content then return 3, read_err end
  if content == '' then return 1, 'error: Empty project file.' end

  local projectid = get_or_create_project_id(projecthash)
  if not target_line then projectid_line_to_payload[projectid] = {} end

  local idx = 0
  for line in vim.gsplit(content, '\n', { plain = true }) do
    idx = idx + 1
    if not target_line or idx == target_line then
      if line == '' then
        if target_line then return 1, 'error: Empty payload line.' end
      else
        local ok, decoded = pcall(vim.json.decode, line)
        if not ok then return 1, 'error: Decode failed at line ' .. idx end
        projectid_line_to_payload[projectid][idx] = decoded
      end
      if target_line then return 0 end
    end
  end

  return target_line and 1 or 0, target_line and 'error: Line out of bounds.' or nil
end

M.read_payload = function(projecthash, line_number) return read_lines(projecthash, line_number) end
M.read_project_payloads = function(projecthash) return read_lines(projecthash, nil) end

---@return integer status (0 = ok, >0 = error)
---@return string? err
M.read_all_projects_payloads = function()
  local content, read_err = l0_io.read_file(l1_proj.projects_filepath())
  if not content then return 1, read_err end
  if content == '' then return 0 end

  local next_fn, buf, offset = l0_io.records(content, 0)
  for _, off_sha, len_sha in next_fn, buf, offset do
    local projecthash = string.sub(buf, off_sha + 1, off_sha + len_sha)
    if vim.uv.fs_stat(l1_proj.project_filepath_by_hash(projecthash)) then
      local st, err = M.read_project_payloads(projecthash)
      if st ~= 0 then return st, err end
    end
  end
  return 0
end

return M
