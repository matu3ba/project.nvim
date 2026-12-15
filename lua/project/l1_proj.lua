---layer 1: project handling with file path handling, operations and consistency
---ensures corresponding file projects with content and corresponding filepaths exist
--- $cat ~/.local/state/nvim-master/projects.txt
--- deadbeefdeadbeef:/home/user/dotfiles
--- bbbbbbbbbbbbbbbb:/home/user/my/zig
--- $ls ~/.local/state/nvim-master/project_*
--- ~/.local/state/nvim-master/project_deadbeefdeadbeef.txt
--- ~/.local/state/nvim-master/project_bbbbbbbbbbbbbbbb.txt

local l0_io = require 'project.l0_io'

local M = {}

-- Return project root.
---@param filepath string Path to file or directory.
M.get_project_root = function(filepath)
  assert(type(filepath) == 'string', 'filepath must be a string')
  local dir
  if filepath == '' then
    dir = vim.uv.cwd()
  else
    local abs = vim.fs.abspath(filepath)
    dir = vim.fn.isdirectory(abs) == 1 and abs or vim.fs.dirname(abs)
  end

  local function run(cmd)
    local ok, obj = pcall(function() return vim.system(cmd, { text = true, cwd = dir }):wait() end)
    return (ok and obj and obj.code == 0 and obj.stdout) and vim.trim(obj.stdout) or ''
  end
  local jj = run { 'jj', 'root' }
  if jj ~= '' then return vim.fs.abspath(jj) end
  local git = run { 'git', 'rev-parse', '--show-toplevel' }
  if git ~= '' then return vim.fs.abspath(git) end
  return dir
end

-- Return normalized the absolute path of path.
-- Does not work on with UNC paths on Windows.
-- UNC paths must be handled seperately.
---@param path string Path to file or directory.
---@return string
M.norm_abspath = function(path) return vim.fs.normalize(vim.fs.abspath(path)) end

-- Return projects filepath.
M.projects_filepath = function() return vim.fs.joinpath(vim.fn.stdpath 'state', '/projects.txt') end

-- Return project filepath to configuration.
---@param root_dir string Directory filepath of project.
M.project_filepath = function(root_dir)
  -- print(string.len(root_dir)) -- debug
  -- print(string.byte(root_dir, 1)) -- debug
  local state_dir = vim.fn.stdpath 'state'
  return vim.fs.joinpath(state_dir, 'project_' .. vim.fn.sha256(root_dir):sub(1, 16) .. '.txt')
end

-- Return project filepath directly from 16-char projecthash.
---@param projecthash string
M.project_filepath_by_hash = function(projecthash) return vim.fn.stdpath 'state' .. '/project_' .. projecthash .. '.txt' end

--- Return list of projects or nil, if projects file can not be read.
--- return string? Optional list of projects
M.list_projects = function()
  local buf, _err = l0_io.read_file(M.projects_filepath())
  if buf == nil then
    return nil -- no such directory
  end
  -- print("buf:", buf) -- debug
  local projects = ''
  local records, _state, start_offset = l0_io.records(buf, 0)
  for _next_offset, offset_sha, len_sha, offset_path, len_path in records, buf, start_offset do
    local raw_sha = string.sub(buf, offset_sha + 1, offset_sha + len_sha)
    local raw_path = string.sub(buf, offset_path + 1, offset_path + len_path)
    projects = projects .. raw_sha .. ':' .. raw_path .. '\n'
    -- print(string.format('SHA: %s | Path: %s (Bytes: %d-%d)', raw_sha, raw_path, offset_path, offset_path + len_path)) -- debug
  end
  return projects
end

-- Add project.
---@param root_dir string Path to root directory
M.add_project = function(root_dir)
  assert(vim.fs.abspath(root_dir) == root_dir, 'root_dir must be absolute path')

  local projects_filepa = M.projects_filepath()
  if not vim.uv.fs_stat(projects_filepa) then l0_io.write_file(projects_filepa, '') end

  local projecthash = vim.fn.sha256(root_dir):sub(1, 16)
  local buf, err1 = l0_io.read_file(projects_filepa)
  assert(err1 == nil, string.format("can not open '%s': '%s'", M.projects_filepath(), err1))
  local records, _state, start_offset = l0_io.records(buf, 0)
  local next_offset = 0
  for _next_offset, offset_sha, len_sha, offset_path, len_path in records, buf, start_offset do
    local raw_sha = string.sub(buf, offset_sha + 1, offset_sha + len_sha)
    local raw_path = string.sub(buf, offset_path + 1, offset_path + len_path)
    if projecthash == raw_sha then
      assert(root_dir == raw_path)
      return 1 -- error.project_entry_already_existing
    end
    next_offset = _next_offset
    -- print(string.format('SHA: %s | Path: %s (Bytes: %d-%d)', raw_sha, raw_path, offset_path, offset_path + len_path)) -- debug
  end

  local fd, err2 = io.open(M.projects_filepath(), 'a+b')
  assert(fd, string.format("can not open '%s': '%s'", M.projects_filepath(), err2))
  -- workaround emmylua-analyzer-rust regression from 0.25.1 likely fixed already
  ---@type fun(fd: file, offset: integer, sha: string, payload: string): integer
  local write, writer_fd, offset = l0_io.writer(fd, next_offset)
  offset = write(writer_fd, offset, projecthash, root_dir)
  writer_fd:close()

  local proj_file = M.project_filepath(root_dir)
  local proj_fd = io.open(proj_file, 'w+b')
  if not proj_fd then
    return 2 -- error.project_file_already_existing
  end
  proj_fd:close()

  return 0 -- ok
end

-- Remove project
---@param root_dir string Path to root directory
M.rem_project = function(root_dir)
  assert(vim.fs.abspath(root_dir) == root_dir, 'root_dir must be absolute path')

  local projecthash = vim.fn.sha256(root_dir):sub(1, 16)
  local buf, err = l0_io.read_file(M.projects_filepath())
  assert(err == nil)

  local found = false
  local new_buf = ''
  local next, buf_iter, start_offset = l0_io.records(buf, 0)
  for _next_offset, offset_sha, len_sha, offset_path, len_path in next, buf_iter, start_offset do
    local raw_sha = string.sub(buf, offset_sha + 1, offset_sha + len_sha)
    local raw_path = string.sub(buf, offset_path + 1, offset_path + len_path)
    if projecthash == raw_sha then
      assert(root_dir == raw_path)
      found = true
    else
      new_buf = new_buf .. raw_sha .. ':' .. raw_path .. '\n'
    end
    -- print(string.format('SHA: %s | Path: %s (Bytes: %d-%d)', raw_sha, raw_path, offset_path, offset_path + len_path)) -- debug
  end
  if not found then
    return 1 -- error.project_entry_not_found
  end
  local fd = io.open(M.projects_filepath(), 'w+b')
  assert(fd, string.format("cannot open '%s'", M.projects_filepath()))
  fd:write(new_buf)
  fd:close()

  local proj_file = M.project_filepath(root_dir)
  if vim.uv.fs_stat(proj_file) then
    os.remove(proj_file)
  else
    return 2 -- error.project_file_not_existing
  end
  return 0 -- ok
end

--- Unified consistency check and repair.
---@param fix boolean true = unlink/rewrite to restore consistency, false = read-only check
---@return integer status (0 = consistent/repaired, 1 = inconsistent)
---@return string? err
local function reconcile_projects(fix)
  local proj_items = {}
  local dirty_projects = false
  local projects_path = M.projects_filepath()
  local projects_exists = vim.uv.fs_stat(projects_path) ~= nil

  if projects_exists then
    local content = l0_io.read_file(projects_path) or ''
    if content ~= '' then
      local next_fn, buf, offset = l0_io.records(content, 0)
      for _, off_sha, len_sha, off_path, len_path in next_fn, buf, offset do
        if not off_sha then
          dirty_projects = true
        else
          local projecthash = string.sub(buf, off_sha + 1, off_sha + len_sha)
          local path = string.sub(buf, off_path + 1, off_path + len_path)
          if path ~= '' and vim.fn.sha256(path):sub(1, 16) == projecthash then
            proj_items[projecthash] = path
          else
            dirty_projects = true
          end
        end
      end
    end
  end

  local proj_files = {}
  local state_dir = vim.fn.stdpath 'state'
  local handle = vim.uv.fs_scandir(state_dir)
  if handle then
    while true do
      local name, ftype = vim.uv.fs_scandir_next(handle)
      if not name then break end
      if ftype == 'file' and vim.startswith(name, 'project_') then
        local fullpath = state_dir .. '/' .. name
        local projecthash = (#name == 28 and name:sub(-4) == '.txt') and name:sub(9, 24) or ''
        if projecthash:match '^[0-9a-f]+$' then
          proj_files[projecthash] = fullpath
        else
          if not fix then return 1, 'error: Non-conform file ' .. name end
          vim.uv.fs_unlink(fullpath)
        end
      end
    end
  end

  if dirty_projects and not fix then return 1, 'error: Malformed entries in projects.txt.' end
  if not projects_exists and next(proj_files) ~= nil and not fix then return 1, 'error: Orphaned project files without projects.txt.' end

  for projecthash, fullpath in pairs(proj_files) do
    if not proj_items[projecthash] then
      if not fix then return 1, 'error: Orphaned project file for ' .. projecthash end
      vim.uv.fs_unlink(fullpath)
    end
  end

  for projecthash in pairs(proj_items) do
    if not proj_files[projecthash] then
      if not fix then return 1, 'error: Missing project file for ' .. projecthash end
      proj_items[projecthash] = nil
      dirty_projects = true
    end
  end

  if fix and dirty_projects and projects_exists then
    local out = {}
    local hashes = vim.tbl_keys(proj_items)
    table.sort(hashes)
    for _, projecthash in ipairs(hashes) do
      out[#out + 1] = projecthash .. ':' .. proj_items[projecthash]
    end
    l0_io.write_file(projects_path, table.concat(out, '\n'))
  end

  return 0
end

M.check_proj_consistency = function() return reconcile_projects(false) end

M.ensure_proj_consistency = function() return reconcile_projects(true) end

return M
