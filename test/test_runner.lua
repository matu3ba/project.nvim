-- Usage
-- * nvim --headless --clean -l test/test_runner.lua
-- * DEBUG=1 nvim --headless --clean -l test/test_runner.lua
-- * find . -name "*.lua" | entr -c nvim --headless --clean -l test/test_runner.lua

--=imports
--=tests_state
--=functions
--=tests_setup
--=tests_exec
--=tests_result

-- No convention in neovim how to do debug logs, log redirection etc.
local is_debug = os.getenv 'DEBUG' == '1' or os.getenv 'NVIM_LOG_LEVEL' == 'debug'
-- for every directory listed in 'runtimepath' neovim searches <entry>/lua/?.lua and <entry>/lua/?/init.lua
local cwd0, err0, err_name0 = vim.uv.cwd()
assert(cwd0 and err0 == nil, string.format('%s: %s', err0, err_name0))
vim.opt.rtp:prepend(cwd0)

local l0_io = require 'project.l0_io'
local l1_proj = require 'project.l1_proj'
local l2_pl = require 'project.l2_pl'
local l3_eval = require 'project.l3_eval'
local l4_keys = require 'project.l4_keys'

--=tests_state
local failures = 0

--=functions
local function debug_print(str)
  if is_debug then print(str) end
end

local function assert_eq(expected, actual, desc)
  if expected ~= actual then
    print(string.format("❌ FAIL: '%s | Exp: '%q' | Act: '%q'", desc, expected, actual))
    failures = failures + 1
  else
    debug_print(string.format('✅ PASS: %s', desc))
  end
end

local function assert_deep_eq(expected, actual, desc)
  if not vim.deep_equal(expected, actual) then
    print(string.format("❌ FAIL: '%s' | Exp: '%s' | Act: '%s'", desc, vim.inspect(expected), vim.inspect(actual)))
    failures = failures + 1
  else
    debug_print(string.format('✅ PASS: %s', desc))
  end
end

---@return string orig_cwd
---@return string proj_dir
---@return string proj_hash
local function enter_temp_project()
  local orig_cwd = assert(vim.uv.cwd())
  local proj_dir = vim.fn.tempname()
  assert(vim.uv.fs_mkdir(proj_dir, 448))
  vim.cmd.cd(vim.fn.fnameescape(proj_dir))

  local abs_root = l1_proj.norm_abspath(l1_proj.get_project_root(proj_dir))
  local proj_hash = vim.fn.sha256(abs_root):sub(1, 16)
  return orig_cwd, abs_root, proj_hash
end

---@param orig_cwd string
---@param proj_dir string
---@param proj_hash string
local function leave_temp_project(orig_cwd, proj_dir, proj_hash)
  vim.cmd.cd(vim.fn.fnameescape(orig_cwd))
  for slot = 1, 6 do
    for _, offset in ipairs { 6, 12 } do
      local entry = l3_eval.get_proc(proj_hash, slot + offset)
      if entry then
        if entry.job_id and entry.job_id > 0 then
          pcall(vim.fn.jobstop, entry.job_id)
          pcall(vim.fn.jobwait, { entry.job_id }, 200)
        end
        if entry.sys and not entry.sys:is_closing() then pcall(function() entry.sys:kill(9) end) end
        if entry.buf and vim.api.nvim_buf_is_valid(entry.buf) then vim.api.nvim_buf_delete(entry.buf, { force = true }) end
        l3_eval.clear_slot(proj_hash, slot + offset)
      end
    end
  end
  vim.fs.rm(proj_dir, { recursive = true })
end

---@param path string
---@param expected string
---@param timeout_ms? integer
---@return boolean
local function wait_file_eq(path, expected, timeout_ms)
  return (
    vim.wait(timeout_ms or 1500, function()
      local st = vim.uv.fs_stat(path)
      if not st or st.size ~= #expected then return false end
      return l0_io.read_file(path) == expected
    end, 25)
  )
end

local function test_project_l0_io1()
  debug_print 'test project.l0_io 1..'
  local tmp_dir = vim.uv.os_tmpdir()
  local tmp_path = tmp_dir .. '/nv_tmp_' .. vim.uv.hrtime() .. '.tmp'
  local tmp_fd, err = io.open(tmp_path, 'w+b')
  assert(tmp_fd, string.format("❌ FAIL: '%s' on creating '%s'", err, tmp_path))
  local content = [[
0123456789abcde0:C:\code
1123456789abcde1:/home/testme/
2123456789abcde2:/]]
  tmp_fd:write(content)
  local expect_shas = { '0123456789abcde0', '1123456789abcde1', '2123456789abcde2' }
  local expect_paths = { [[C:\code]], '/home/testme/', '/' }
  local expect_sha_bytes = { { 0, 15 }, { 25, 40 }, { 56, 71 } }
  local expect_path_bytes = { { 17, 23 }, { 42, 54 }, { 73, 73 } }
  local next, fd, init_offset = l0_io.naive_records(tmp_fd, 0)
  local line_i = 0
  for _pos, offset_sha, len_sha, offset_path, len_path in next, fd, init_offset do
    line_i = line_i + 1
    tmp_fd:seek('set', offset_sha)
    local raw_sha = tmp_fd:read(len_sha)
    tmp_fd:seek('set', offset_path)
    local raw_path = tmp_fd:read(len_path)
    assert_eq(expect_shas[line_i], raw_sha, 'unexected sha')
    assert_eq(expect_paths[line_i], raw_path, 'unexected path')
    ---@cast expect_sha_bytes any
    ---@cast expect_path_bytes any
    assert_eq(expect_sha_bytes[line_i][1], offset_sha, 'unexected file offset of sha start')
    assert_eq(expect_sha_bytes[line_i][2], offset_sha + len_sha - 1, 'unexected file offset of sha end')
    assert_eq(expect_path_bytes[line_i][1], offset_path, 'unexected file offset of path start')
    assert_eq(expect_path_bytes[line_i][2], offset_path + len_path - 1, 'unexected file offset of path end')

    debug_print(string.format("SHA: '%s' | Path: '%s' (Bytes: [%d-%d] [%d-%d])", raw_sha, raw_path, offset_sha, offset_sha + len_sha - 1, offset_path, offset_path + len_path - 1))
  end
  tmp_fd:close()
  pcall(vim.uv.fs_unlink, tmp_path)

  debug_print 'test project.l0_io 1 done'
end

local function test_project_l0_io2()
  debug_print 'test project.l0_io 2..'
  local tmp_path = vim.uv.os_tmpdir() .. '/nv_tmp_' .. vim.uv.hrtime() .. '.tmp'
  local tmp_fd = assert(io.open(tmp_path, 'w+b'))

  ---@class CaseData
  ---@field sha string
  ---@field data table
  ---@field sha_s? integer
  ---@field sha_e? integer
  ---@field json_s? integer
  ---@field json_e? integer
  ---@field json_str? string

  ---@type CaseData[]
  local cases = {
    { sha = '0123456789abcde0', data = {} },
    { sha = '1123456789abcde1', data = { ['0'] = { { 1, 'init.lua' }, { 2, 'main.c' } }, ['1'] = { { 3, 'term1' } } } },
    { sha = '2123456789abcde2', data = { ['0'] = { { 1, { 'src/core.lua', '/home' } } }, ['1'] = { { 2, { 'term2', '/home' } } } } },
  }

  -- encode json and calculate byte offsets
  local current_offset = 0
  for _, c in ipairs(cases) do
    c.json_str = vim.json.encode(c.data)
    c.sha_s = current_offset
    c.sha_e = c.sha_s + #c.sha - 1
    c.json_s = c.sha_e + 2 -- +1 for ':'
    c.json_e = c.json_s + #c.json_str - 1
    current_offset = c.json_e + 2 -- +1 for '\n'
  end

  local lines = {}
  for _, c in ipairs(cases) do
    table.insert(lines, string.format('%s:%s', c.sha, c.json_str))
  end
  tmp_fd:write(table.concat(lines, '\n'))
  tmp_fd:flush()

  local next, fd, init_offset = l0_io.naive_records(tmp_fd, 0)
  local line_i = 0

  for _pos, o_sha, l_sha, o_json, l_json in next, fd, init_offset do
    line_i = line_i + 1
    local c = assert(cases[line_i], 'iterates beyond expected test cases')

    tmp_fd:seek('set', o_sha)
    assert_eq(c.sha, tmp_fd:read(l_sha), 'unexpected sha')

    tmp_fd:seek('set', o_json)
    local raw_json = tmp_fd:read(l_json)
    assert_eq(c.json_str, raw_json, 'unexpected json string')

    assert_eq(c.sha_s, o_sha, 'sha start offset mismatch')
    assert_eq(c.sha_e, o_sha + l_sha - 1, 'sha end offset mismatch')
    assert_eq(c.json_s, o_json, 'json start offset mismatch')
    assert_eq(c.json_e, o_json + l_json - 1, 'json end offset mismatch')

    assert_deep_eq(c.data, vim.json.decode(raw_json), string.format "json data structure mismatch: ''")

    debug_print(string.format("SHA: '%s' | JSON: '%s' (Bytes: [%d-%d] [%d-%d])", c.sha, raw_json, o_sha, o_sha + l_sha - 1, o_json, o_json + l_json - 1))
  end

  assert_eq(#cases, line_i, 'all test cases completed')
  tmp_fd:close()
  pcall(vim.uv.fs_unlink, tmp_path)

  debug_print 'test project.l0_io 2 done'
end

local function test_project_l0_io3()
  debug_print 'test project.l0_io 3..'

  local buffer = [[
0123456789abcde0:C:\code
1123456789abcde1:/home/testme/
2123456789abcde2:/]]
  local expect_shas = { '0123456789abcde0', '1123456789abcde1', '2123456789abcde2' }
  local expect_paths = { [[C:\code]], '/home/testme/', '/' }
  local expect_sha_bytes = { { 0, 15 }, { 25, 40 }, { 56, 71 } }
  local expect_path_bytes = { { 17, 23 }, { 42, 54 }, { 73, 73 } }
  local next, buf, init_offset = l0_io.records(buffer, 0)
  local line_i = 0
  for _pos, offset_sha, len_sha, offset_path, len_path in next, buf, init_offset do
    line_i = line_i + 1
    local raw_sha = string.sub(buffer, offset_sha + 1, offset_sha + len_sha)
    local raw_path = string.sub(buffer, offset_path + 1, offset_path + len_path)

    assert_eq(expect_shas[line_i], raw_sha, 'unexected sha')
    assert_eq(expect_paths[line_i], raw_path, 'unexected path')
    ---@cast expect_sha_bytes any
    ---@cast expect_path_bytes any
    assert_eq(expect_sha_bytes[line_i][1], offset_sha, 'unexected file offset of sha start')
    assert_eq(expect_sha_bytes[line_i][2], offset_sha + len_sha - 1, 'unexected file offset of sha end')
    assert_eq(expect_path_bytes[line_i][1], offset_path, 'unexected file offset of path start')
    assert_eq(expect_path_bytes[line_i][2], offset_path + len_path - 1, 'unexected file offset of path end')

    debug_print(string.format("SHA: '%s' | Path: '%s' (Bytes: [%d-%d] [%d-%d])", raw_sha, raw_path, offset_sha, offset_sha + len_sha - 1, offset_path, offset_path + len_path - 1))
  end

  debug_print 'test project.l0_io 3 done'
end

local function test_project_l1_proj1()
  debug_print 'test project.l1_proj (stateless) 1..'

  local cwd = vim.uv.cwd()
  assert(cwd)
  assert_eq(cwd, l1_proj.get_project_root(cwd), 'get_project_root() cwd')
  assert_eq(cwd, l1_proj.get_project_root '.', 'get_project_root() .')
  -- no idea why at some point i got vim.fn.sha256("/"):sub(1, 16) = 27fbb3026c337e8b
  -- this feels scary and hopefully there are no abi problems..
  assert_eq('8a5edab282632443', vim.fn.sha256('/'):sub(1, 16), "vim.fn.sha256 '/' ")
  assert_eq('e3b0c44298fc1c14', vim.fn.sha256(''):sub(1, 16), 'vim.fn.sha256 "" ')
  assert_eq('28f709d79730058e', vim.fn.sha256('C:\\'):sub(1, 16), 'vim.fn.sha256 "C:\\" ')
  assert_eq(vim.fn.stdpath 'state' .. '/projects.txt', l1_proj.projects_filepath(), 'project_filepath()')
  assert_eq(vim.fn.stdpath 'state' .. '/project_' .. '8a5edab282632443.txt', l1_proj.project_filepath '/', 'project_filepath("/")')

  debug_print 'test project.l1_proj (stateless) 1 done'
end

local function test_project_l1_proj2()
  debug_print 'test project.l1_proj (some projects) 2..'

  local expected_projects = ''
  pcall(vim.uv.fs_unlink, l1_proj.projects_filepath())
  assert_eq(nil, l1_proj.list_projects(), 'list_projects() at start no projects directory')
  local fd = vim.uv.fs_open(l1_proj.projects_filepath(), 'a', 438) -- 438 = octal 0666 (standard permissions)
  if fd then vim.uv.fs_close(fd) end
  -- debug_print(string.format("created '%s'", l1_proj.projects_filepath()))

  expected_projects = [[
2824684de3d1a193:/etc
]]
  assert_eq(0, l1_proj.add_project '/etc', "add_project('/etc') return 0")

  assert_eq(expected_projects, l1_proj.list_projects(), 'list_projects() after adding /etc')
  assert_eq(1, l1_proj.add_project '/etc', "add_project('/etc') again return 1")
  assert_eq(expected_projects, l1_proj.list_projects(), 'list_projects() after adding /etc')

  expected_projects = ''
  assert_eq(0, l1_proj.rem_project '/etc', "rem_project('/etc') return 0")
  assert_eq(expected_projects, l1_proj.list_projects(), 'list_projects() after removing /etc')
  assert_eq(1, l1_proj.rem_project '/etc', "rem_project('/etc') again return 1")

  assert_eq(0, l1_proj.add_project '/etc', "add_project('/etc') return 0")
  assert_eq(0, l1_proj.add_project '/home', "add_project('/home') return 0")
  assert_eq(1, l1_proj.add_project '/etc', "add_project('/etc') return 0")
  expected_projects = [[
2824684de3d1a193:/etc
2cc974af6afc822c:/home
]]
  assert_eq(expected_projects, l1_proj.list_projects(), 'list_projects() after adding /etc /home /etc')
  assert_eq(0, l1_proj.rem_project '/home', "rem_project('/home') return 0")
  assert_eq(0, l1_proj.rem_project '/etc', "rem_project('/etc') return 0")

  vim.uv.fs_unlink(l1_proj.projects_filepath())

  debug_print 'test project.l1_proj (some projects) 2 done'
end

local function test_project_l1_proj3()
  debug_print 'test project.l1_proj (corrupted projects recovery) 3..'

  local state_dir = vim.fn.stdpath 'state'
  local projects_file = l1_proj.projects_filepath() -- $HOME/.local/state/nvim/
  local hash_etc = '2824684de3d1a193' -- /etc (valid)
  local hash_home = '2cc974af6afc822c' -- /home (will miss its file)
  local hash_orphan = 'deadbeefcafebabe' -- valid hex, not in projects.txt

  local file_etc = l1_proj.project_filepath_by_hash(hash_etc)
  local file_home = l1_proj.project_filepath_by_hash(hash_home)
  local file_orphan = l1_proj.project_filepath_by_hash(hash_orphan)
  local file_bad_name = state_dir .. '/project_not16hex.txt'

  -- Clean state: non-existing projects.txt + no project files must be consistent
  pcall(vim.uv.fs_unlink, projects_file)
  pcall(vim.uv.fs_unlink, file_etc)
  pcall(vim.uv.fs_unlink, file_home)
  pcall(vim.uv.fs_unlink, file_orphan)
  pcall(vim.uv.fs_unlink, file_bad_name)
  assert_eq(0, l1_proj.check_proj_consistency(), 'clean empty state is consistent')

  -- Orphan files without projects.txt -> inconsistent -> recover
  l0_io.write_file(file_orphan, '{"ty":"file","path":"/tmp"}')
  assert_eq(1, select(1, l1_proj.check_proj_consistency()), 'orphan file without projects.txt fails check')
  assert_eq(0, l1_proj.ensure_proj_consistency(), 'ensure recovers missing projects.txt + orphan')
  assert_eq(nil, vim.uv.fs_stat(file_orphan), 'orphan file unlinked')
  assert_eq(0, l1_proj.check_proj_consistency(), 'consistent after orphan cleanup')

  -- Multi-corruption scenario:
  -- * valid entry (/etc) with matching file -> must survive
  -- * valid entry (/home) without file -> must be dropped from projects.txt
  -- * mismatched hash/path line -> must be dropped
  -- * malformed line without ':' -> must be dropped
  -- * orphaned valid-hash file -> must be unlinked
  -- * non-conform project_*.txt filename -> must be unlinked
  local evil_projects = table.concat({
    hash_etc .. ':/etc',
    hash_home .. ':/home',
    '0000000000000000:/wrong/hash/path',
    'corrupted_line_without_colon',
  }, '\n')
  l0_io.write_file(projects_file, evil_projects)
  l0_io.write_file(file_etc, '{"ty":"file","path":"/etc/hosts"}')
  l0_io.write_file(file_orphan, '{"ty":"cmd"}')
  l0_io.write_file(file_bad_name, 'garbage')

  assert_eq(1, select(1, l1_proj.check_proj_consistency()), 'multi-corrupted state fails check')
  assert_eq(0, l1_proj.ensure_proj_consistency(), 'ensure repairs multi-corrupted state')

  assert_eq(0, l1_proj.check_proj_consistency(), 'state passes consistency check after repair')
  assert_eq(hash_etc .. ':/etc', l0_io.read_file(projects_file), 'only valid /etc entry survived in projects.txt')
  assert_eq('{"ty":"file","path":"/etc/hosts"}', l0_io.read_file(file_etc), 'valid /etc payload file preserved')
  assert_eq(nil, vim.uv.fs_stat(file_orphan), 'orphaned project file removed')
  assert_eq(nil, vim.uv.fs_stat(file_bad_name), 'non-conform project file removed')

  pcall(vim.uv.fs_unlink, file_etc)
  pcall(vim.uv.fs_unlink, projects_file)

  debug_print 'test project.l1_proj (corrupted projects recovery) 3 done'
end

local function test_project_l2_pl1()
  debug_print 'test project.l2_pl (payloads) 1..'

  local hash1 = '2824684de3d1a193' -- /etc
  local hash2 = '2cc974af6afc822c' -- /home
  local file1 = l1_proj.project_filepath_by_hash(hash1)
  local file2 = l1_proj.project_filepath_by_hash(hash2)

  pcall(vim.uv.fs_unlink, l1_proj.projects_filepath())
  pcall(vim.uv.fs_unlink, file1)
  pcall(vim.uv.fs_unlink, file2)
  local fd = vim.uv.fs_open(l1_proj.projects_filepath(), 'a', 438)
  if fd then vim.uv.fs_close(fd) end
  l2_pl.reset()

  assert_eq(0, l1_proj.add_project '/etc', "add_project('/etc') return 0")
  assert_eq(0, l1_proj.add_project '/home', "add_project('/home') return 0")

  local p_missing, err_missing = l2_pl.get_payload(hash1, 1)
  assert_eq(nil, p_missing, 'get_payload on unknown project returns nil')
  assert_eq('error: No project entry.', err_missing, 'error message on unknown project')

  local payload1 = { tag = 'etc_line_1', active = true }
  assert_eq(0, l2_pl.set_payload(hash1, 1, payload1), 'set_payload project1 line 1')
  assert_eq(payload1, l2_pl.get_payload(hash1, 1), 'get_payload project1 line 1 matches set_payload')

  assert_eq(0, l2_pl.rem_payload(hash1, 1), 'rem_payload project1 line 1')
  local p_empty, err_empty = l2_pl.get_payload(hash1, 1)
  assert_eq(false, p_empty, 'get_payload after rem_payload returns false (empty payload)')
  assert_eq('error: Empty payload.', err_empty, 'error message on empty payload')
  assert_eq(1, l2_pl.rem_payload('0000000000000000', 1), 'rem_payload on unknown project returns 1')

  local p1_l1 = { cmd = 'ls', count = 1 }
  local p1_l3 = 'string_payload_line_3'
  local p2_l2 = { nested = { ok = true }, arr = { 10, 20 } }

  assert_eq(0, l2_pl.set_payload(hash1, 1, p1_l1), 'set_payload project1 line 1')
  assert_eq(0, l2_pl.set_payload(hash1, 3, p1_l3), 'set_payload project1 line 3')
  assert_eq(0, l2_pl.set_payload(hash2, 2, p2_l2), 'set_payload project2 line 2')

  local expected_vals = {
    [1] = {
      [1] = p1_l1,
      [3] = p1_l3,
    },
    [2] = {
      [2] = p2_l2,
    },
  }
  local ctx1 = l2_pl.get_context()
  assert_deep_eq(expected_vals, ctx1.projectid_line_to_payload, 'compare expected_vals with in-memory table')

  -- M.write_all_projects_payloads
  -- * for each project: M.write_project_payloads
  --   * for each project payload: M.write_payload
  assert_eq(0, l2_pl.write_payload(hash1, 1), 'write_payload project1 line 1')
  assert_eq(1, select(1, l2_pl.write_payload(hash1, 99)), 'write_payload on empty line returns 1')

  assert_eq(0, l2_pl.write_project_payloads(hash1), 'write_project_payloads project1')
  assert_eq(1, select(1, l2_pl.write_project_payloads '0000000000000000'), 'write_project_payloads unknown project')

  assert_eq(0, l2_pl.write_all_projects_payloads(), 'write_all_projects_payloads return 0')

  local disk_file1 = l0_io.read_file(file1)
  local expected_disk1 = table.concat({ vim.json.encode(p1_l1), '', vim.json.encode(p1_l3) }, '\n')
  assert_eq(expected_disk1, disk_file1, 'disk content file1 matches encoded memory state')
  local disk_file2 = l0_io.read_file(file2)
  local expected_disk2 = table.concat({ '', vim.json.encode(p2_l2) }, '\n')
  assert_eq(expected_disk2, disk_file2, 'disk content file2 matches encoded memory state')

  -- M.read_all_projects_payloads
  -- * for each project: M.read_project_payloads
  --   * for each project payload: M.read_payload
  l2_pl.reset()
  assert_eq(0, l2_pl.read_payload(hash1, 3), 'read_payload project1 line 3')
  assert_eq(p1_l3, l2_pl.get_payload(hash1, 3), 'read_payload restored line 3')
  assert_eq(false, l2_pl.get_payload(hash1, 1), 'line 1 still empty after single read_payload')
  assert_eq(1, select(1, l2_pl.read_payload(hash1, 2)), 'read_payload on empty line 2 returns 1')
  assert_eq(1, select(1, l2_pl.read_payload(hash1, 99)), 'read_payload out of bounds returns 1')

  l2_pl.reset()
  assert_eq(0, l2_pl.read_project_payloads(hash2), 'read_project_payloads project2')
  assert_deep_eq(p2_l2, l2_pl.get_payload(hash2, 2), 'read_project_payloads restored project2 line 2')
  assert_eq(nil, l2_pl.get_payload(hash1, 1), 'project1 not loaded yet')

  l2_pl.reset()
  assert_eq(0, l2_pl.read_all_projects_payloads(), 'read_all_projects_payloads return 0')

  local ctx2 = l2_pl.get_context()
  assert_deep_eq(expected_vals, ctx2.projectid_line_to_payload, 'compare expected_vals after read_all_projects_payloads')

  pcall(vim.uv.fs_unlink, file1)
  pcall(vim.uv.fs_unlink, file2)
  pcall(vim.uv.fs_unlink, l1_proj.projects_filepath())

  debug_print 'test project.l2_pl (payloads) 1 done'
end

local function test_project_l3_eval1()
  debug_print 'test project.l3_eval (json payloads eval file + errors) 1..'

  local hash = '2824684de3d1a193' -- /etc
  local tmpfile = vim.fn.tempname()
  l0_io.write_file(tmpfile, 'hello buf4')
  l2_pl.reset()

  -- offset 1..6: file-slots
  assert_eq(0, l2_pl.set_payload(hash, 1, { ty = 'file', path = tmpfile }), 'set file slot 1')
  assert_eq(0, l3_eval.exec(hash, 1), 'exec file slot 1 return 0')
  local file_buf = vim.api.nvim_get_current_buf()
  assert_eq(tmpfile, vim.api.nvim_buf_get_name(file_buf), 'current buffer matches tmpfile')

  -- check error cases
  assert_eq(1, select(1, l3_eval.exec(hash, 2)), 'exec empty slot returns 1')
  assert_eq(0, l2_pl.set_payload(hash, 3, { ty = 'unknown' }), 'set unknown ty')
  assert_eq(3, select(1, l3_eval.exec(hash, 3)), 'exec unknown ty returns 3')
  assert_eq(0, l2_pl.set_payload(hash, 4, { ty = 'file' }), 'set file without path')
  assert_eq(1, select(1, l3_eval.exec(hash, 4)), 'exec file without path returns 1')

  if vim.api.nvim_buf_is_valid(file_buf) then vim.api.nvim_buf_delete(file_buf, { force = true }) end
  pcall(vim.uv.fs_unlink, tmpfile)

  debug_print 'test project.l3_eval (json payloads eval file + errors) 1 done'
end

local function test_project_l3_eval2()
  -- TODO layer violation(test_project_l3_eval2 must not use l4_keys)
  -- * l5_keys holds key + user stuff
  --   - everything using current_project or slot ranges stays in user/key layer
  -- * l4_api has api stuff like trigger_send_lines, ensure_term, term_cmd, get_operator_lines,
  --   make_send_lines_op, parse_proc_payload, make_spawn_proc_op, trigger_spawn_proc
  debug_print 'test project.l3_eval (term spawn, checks, send pwd) 2..'
  local state_dir = vim.fn.stdpath 'state'
  local hash = '2824684de3d1a193' -- /etc
  local target_cwd = state_dir
  l2_pl.reset()
  l3_eval.clear_slot(hash, 7)

  local initial_buf = vim.api.nvim_get_current_buf()

  -- offset 7..12: term-slots (default focus = false)
  assert_eq(0, l2_pl.set_payload(hash, 7, { ty = 'term', cwd = target_cwd }), 'set term slot 7')
  assert_eq(0, l3_eval.exec(hash, 7), 'exec term slot 7 return 0')
  assert_eq(initial_buf, vim.api.nvim_get_current_buf(), 'default exec does not steal focus')

  -- verify ProcEntry state & running status
  local entry, running = l3_eval.get_proc(hash, 7)
  assert_eq(true, running, 'term process is running')
  assert(entry and entry.buf and entry.job_id > 0 and entry.pid > 0, 'valid ProcEntry fields for term')
  assert_eq('terminal', vim.bo[entry.buf].buftype, 'created buffer has buftype=terminal')

  -- re-exec on running slot returns status 4 + active ProcEntry
  local status4, info4 = l3_eval.exec(hash, 7)
  assert_eq(4, status4, 're-exec running term returns 4')
  ---@cast info4 ProcEntry
  assert_eq(entry.pid, info4.pid, 'status 4 returns active ProcEntry pid')

  -- send `pwd` via l4_keys.term_cmd and verify terminal buffer output
  local ok_send, send_err = l4_keys.term_cmd(hash, 1, 'pwd')
  assert_eq(true, ok_send, string.format('term_cmd pwd succeeded (%s)', tostring(send_err)))

  local found_pwd = vim.wait(1500, function()
    local lines = vim.api.nvim_buf_get_lines(entry.buf, 0, -1, false)
    return table.concat(lines, ''):find(target_cwd, 1, true) ~= nil
  end, 25)
  assert_eq(true, found_pwd, 'terminal buffer received and printed pwd output')
  if not found_pwd then
    local lines = vim.api.nvim_buf_get_lines(entry.buf, 0, -1, false)
    print('SHELL:', vim.o.shell, 'COLS:', vim.o.columns)
    print('BUF LINES:', vim.inspect(lines))
  end

  -- cleanup job & buffer
  vim.fn.jobstop(entry.job_id)
  vim.fn.jobwait({ entry.job_id }, 500)
  local _, still_running = l3_eval.get_proc(hash, 7)
  assert_eq(false, still_running, 'term process stopped after jobstop')

  -- respawn stopped terminal slot -> allocates fresh buffer and job
  local old_buf = entry.buf
  local old_pid = entry.pid
  assert_eq(0, l3_eval.exec(hash, 7), 're-exec stopped term slot 7 returns 0')
  local entry2, running2 = l3_eval.get_proc(hash, 7)
  assert_eq(true, running2, 'respawned term is running')
  assert(entry2 and entry2.buf and entry2.buf ~= old_buf and entry2.pid ~= old_pid, 'respawned term got new buf and pid')
  assert_eq(false, vim.api.nvim_buf_is_valid(old_buf), 'old dead term buffer was deleted')

  -- deleting buffer marks terminal as not running and allows clean respawn
  vim.api.nvim_buf_delete(entry2.buf, { force = true })
  local _, running_after_bd = l3_eval.get_proc(hash, 7)
  assert_eq(false, running_after_bd, 'term reports stopped after buffer delete')
  assert_eq(0, l3_eval.exec(hash, 7), 're-exec after buffer delete returns 0')
  local entry3, running3 = l3_eval.get_proc(hash, 7)
  assert_eq(true, running3 and entry3 ~= nil and entry3.buf ~= nil, 'term respawned cleanly after buffer delete')
  assert(entry3)
  assert(entry3.buf)

  vim.fn.jobstop(entry3.job_id)
  vim.fn.jobwait({ entry3.job_id }, 500)
  if vim.api.nvim_buf_is_valid(entry3.buf) then vim.api.nvim_buf_delete(entry3.buf, { force = true }) end

  l3_eval.clear_slot(hash, 7)

  debug_print 'test project.l3_eval (term spawn, checks, send pwd) 2 done'
end

local function test_project_l3_eval3()
  debug_print 'test project.l3_eval (proc via vim.system) 3..'

  local hash = '2824684de3d1a193' -- /etc
  local proc_slot = 13 -- offset 13..18: proc-slots
  local out_file = vim.fn.tempname()
  l2_pl.reset()
  l3_eval.clear_slot(hash, proc_slot)

  -- error cases: missing/invalid cmd, invalid cwd
  assert_eq(0, l2_pl.set_payload(hash, proc_slot, { ty = 'proc' }), 'set proc without cmd')
  assert_eq(1, select(1, l3_eval.exec(hash, proc_slot)), 'exec proc without cmd returns 1')
  assert_eq(0, l2_pl.set_payload(hash, proc_slot, { ty = 'proc', cmd = 'echo hi', cwd = 123 }), 'set proc invalid cwd')
  assert_eq(1, select(1, l3_eval.exec(hash, proc_slot)), 'exec proc invalid cwd returns 1')

  -- spawn long-lived process to verify running state, pid, status 4, and kill
  assert_eq(0, l2_pl.set_payload(hash, proc_slot, { ty = 'proc', cmd = { 'sleep', '10' }, cwd = '/tmp' }), 'set sleep proc')
  assert_eq(0, l3_eval.exec(hash, proc_slot), 'exec sleep proc returns 0')

  local entry, running = l3_eval.get_proc(hash, proc_slot)
  assert_eq(true, running, 'proc is running')
  assert(entry and entry.sys and entry.pid > 0 and entry.job_id == 0 and entry.buf == nil, 'valid ProcEntry fields for proc')

  -- re-exec while running returns status 4 + active ProcEntry
  local status4, info4 = l3_eval.exec(hash, proc_slot)
  assert_eq(4, status4, 're-exec running proc returns 4')
  assert(info4)
  assert_eq(entry.pid, info4.pid, 'status 4 returns active ProcEntry pid')

  -- terminate sleep process and verify slot becomes reusable
  entry.sys:kill(9)
  local stopped = vim.wait(1000, function()
    local _, r = l3_eval.get_proc(hash, proc_slot)
    return not r
  end, 20)
  assert_eq(true, stopped, 'proc reports stopped after kill')

  -- reuse stopped slot with string shell command writing to out_file
  local shell_cmd = string.format("pwd > '%s'", out_file)
  assert_eq(0, l2_pl.set_payload(hash, proc_slot, { ty = 'proc', cmd = shell_cmd, cwd = '/tmp' }), 'set string shell proc')
  assert_eq(0, l3_eval.exec(hash, proc_slot), 'exec reused proc slot returns 0')

  local finished = vim.wait(1500, function()
    local _, r = l3_eval.get_proc(hash, proc_slot)
    return not r and vim.uv.fs_stat(out_file) ~= nil
  end, 20)
  assert_eq(true, finished, 'shell proc completed and wrote output')
  assert_eq('/tmp\n', l0_io.read_file(out_file), 'proc executed in configured cwd=/tmp')

  l3_eval.clear_slot(hash, proc_slot)
  pcall(vim.uv.fs_unlink, out_file)

  debug_print 'test project.l3_eval (proc via vim.system) 3 done'
end

local function test_project_l3_eval4()
  debug_print 'test project.l3_eval (fn execution) 4..'

  local hash = '2824684de3d1a193' -- /etc
  local fn_slot = 19 -- offset 19..24: fn-slots
  l2_pl.reset()

  -- 1. direct Lua function + args
  local captured = {}
  assert_eq(
    0,
    l2_pl.set_payload(hash, fn_slot, {
      ty = 'fn',
      fn = function(a, b) captured = { a, b } end,
      args = { 'hello', 42 },
    }),
    'set direct fn payload'
  )
  assert_eq(0, l3_eval.exec(hash, fn_slot), 'exec direct fn returns 0')
  assert_deep_eq({ 'hello', 42 }, captured, 'direct fn received args')

  -- 2. "module.func" string resolution via package.loaded
  local mod_captured = nil
  package.loaded['_test_dummy_fn_mod'] = {
    run = function(val) mod_captured = val end,
  }
  assert_eq(
    0,
    l2_pl.set_payload(hash, fn_slot, {
      ty = 'fn',
      fn = '_test_dummy_fn_mod.run',
      args = { 'from_module' },
    }),
    'set module.func string payload'
  )
  assert_eq(0, l3_eval.exec(hash, fn_slot), 'exec module.func returns 0')
  assert_eq('from_module', mod_captured, 'module.func received args')

  -- 3. error cases: throwing fn, missing field on module, malformed fn string, non-callable
  assert_eq(
    0,
    l2_pl.set_payload(hash, fn_slot, {
      ty = 'fn',
      fn = function() error 'boom' end,
    }),
    'set throwing fn'
  )
  local st_throw, err_throw = l3_eval.exec(hash, fn_slot)
  assert_eq(1, st_throw, 'throwing fn returns 1')
  assert_eq(true, type(err_throw) == 'string' and err_throw:find('boom', 1, true) ~= nil, 'throwing fn propagates error message')

  assert_eq(0, l2_pl.set_payload(hash, fn_slot, { ty = 'fn', fn = '_test_dummy_fn_mod.missing' }), 'set missing module field')
  assert_eq(1, select(1, l3_eval.exec(hash, fn_slot)), 'missing module field returns 1')

  assert_eq(0, l2_pl.set_payload(hash, fn_slot, { ty = 'fn', fn = 'no_dot_fn' }), 'set malformed fn string')
  assert_eq(1, select(1, l3_eval.exec(hash, fn_slot)), 'malformed fn string returns 1')

  assert_eq(0, l2_pl.set_payload(hash, fn_slot, { ty = 'fn', fn = 12345 }), 'set invalid fn type')
  assert_eq(1, select(1, l3_eval.exec(hash, fn_slot)), 'invalid fn type returns 1')

  package.loaded['_test_dummy_fn_mod'] = nil

  debug_print 'test project.l3_eval (fn execution) 4 done'
end

local function test_project_l4_keys_fn1()
  debug_print 'test project.l4_keys (direct api fns) 1..'

  l2_pl.reset()

  local orig_cwd, proj_dir, proj_hash = enter_temp_project()
  local file_a = proj_dir .. '/a.txt'
  local file_b = proj_dir .. '/b.txt'
  local out_pwd = proj_dir .. '/api_pwd.txt'
  l0_io.write_file(file_a, 'content A')
  l0_io.write_file(file_b, 'content B')

  vim.cmd.edit(vim.fn.fnameescape(file_a))
  local buf_a = vim.api.nvim_get_current_buf()
  l4_keys.mark_file(1)

  vim.cmd.edit(vim.fn.fnameescape(file_b))
  local buf_b = vim.api.nvim_get_current_buf()
  l4_keys.mark_file(2)

  assert_eq(file_b, vim.api.nvim_buf_get_name(0), 'currently on file_b')
  l4_keys.nav_file(1)
  assert_eq(file_a, vim.api.nvim_buf_get_name(0), 'nav_file(1) switched to file_a')

  local t_buf, t_chan, t_hash = l4_keys.ensure_term(proj_hash, 1, proj_dir)
  assert(t_buf and t_chan and t_hash == proj_hash, 'ensure_term(1) returned valid buf, chan, proj_hash')
  assert_eq(file_a, vim.api.nvim_buf_get_name(0), 'ensure_term(1) kept focus on file_a')

  local ok_cmd, err_cmd = l4_keys.term_cmd(proj_hash, 1, string.format("pwd > '%s'", out_pwd))
  assert_eq(true, ok_cmd, string.format('term_cmd pwd ok (%s)', tostring(err_cmd)))
  assert_eq(true, wait_file_eq(out_pwd, proj_dir .. '\n'), 'terminal pwd output matches project cwd')

  l4_keys.goto_term(proj_hash, 1, proj_dir)
  assert_eq(t_buf, vim.api.nvim_get_current_buf(), 'goto_term(1) focused terminal buffer')

  if vim.api.nvim_buf_is_valid(buf_a) then vim.api.nvim_buf_delete(buf_a, { force = true }) end
  if vim.api.nvim_buf_is_valid(buf_b) then vim.api.nvim_buf_delete(buf_b, { force = true }) end
  leave_temp_project(orig_cwd, proj_dir, proj_hash)

  debug_print 'test project.l4_keys (direct api fns) 1 done'
end

local function test_project_l4_keys1()
  debug_print 'test project.l4_keys (keybindings: mark/nav/goto + ; send & repeat) 1..'

  l2_pl.reset()
  l4_keys.setup()

  local orig_cwd, proj_dir, proj_hash = enter_temp_project()
  local script_file = proj_dir .. '/cmds.sh'
  local other_file = proj_dir .. '/other.txt'
  local marker1 = proj_dir .. '/out_line1.txt'
  local marker2 = proj_dir .. '/out_line2.txt'
  local marker_vis = proj_dir .. '/out_vis.txt'
  local marker_char = proj_dir .. '/out_char.txt'
  local marker_block = proj_dir .. '/out_block.txt'
  local char_prefix = string.format("echo WRONG > '%s' && ", marker_char)
  local utf8_prefix = '# ä→🚀 | '

  l0_io.write_file(other_file, 'other')
  l0_io.write_file(
    script_file,
    table.concat({
      string.format("pwd > '%s'", marker1),
      string.format("pwd > '%s'", marker2),
      string.format("echo vis_a > '%s'", marker_vis),
      string.format("pwd >> '%s'", marker_vis),
      string.format("%spwd > '%s'", char_prefix, marker_char),
      string.format("%secho blk1 > '%s'", utf8_prefix, marker_block),
      string.format("%spwd >> '%s'", utf8_prefix, marker_block),
    }, '\n')
  )

  vim.cmd.edit(vim.fn.fnameescape(script_file))
  local script_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_feedkeys(vim.keycode '<leader>mj', 'x', false)

  vim.cmd.edit(vim.fn.fnameescape(other_file))
  local other_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_feedkeys(vim.keycode '<leader>mk', 'x', false)

  -- Cold-start persistence check: reset in-memory l2_pl, open term slot 1, verify slots 1 & 2 survived on disk
  l2_pl.reset()
  local cold_tbuf = l4_keys.ensure_term(proj_hash, 1, proj_dir)
  assert(cold_tbuf ~= nil, 'ensure_term succeeded on cold start')
  l2_pl.reset()
  assert_eq(0, l2_pl.read_project_payloads(proj_hash), 're-read project payloads after cold-start write')
  assert_eq(script_file, l2_pl.get_payload(proj_hash, 1).path, 'slot 1 file mark preserved across cold-start term write')

  vim.api.nvim_feedkeys(vim.keycode '<leader>j', 'x', false)
  assert_eq(script_file, vim.api.nvim_buf_get_name(0), '<leader>j navigated to script_file')

  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(';j', 'x', false)
  assert_eq(script_file, vim.api.nvim_buf_get_name(0), ';j did not steal focus')
  assert_eq(true, wait_file_eq(marker1, proj_dir .. '\n'), ';j executed line 1 and matched project cwd')

  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_feedkeys('.', 'x', false)
  assert_eq(true, wait_file_eq(marker2, proj_dir .. '\n'), '`.` dot-repeat executed line 2 and matched project cwd')

  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.api.nvim_feedkeys('Vj;j', 'x', false)
  assert_eq(true, wait_file_eq(marker_vis, 'vis_a\n' .. proj_dir .. '\n'), 'Vj;j sent visual selection and matched project cwd')

  -- Characterwise visual selection `v$;j` on line 5 sends only `pwd > '<marker_char>'`, skipping `echo WRONG`
  vim.api.nvim_win_set_cursor(0, { 5, #char_prefix })
  vim.api.nvim_feedkeys('vg_;j', 'x', false)
  assert_eq(true, wait_file_eq(marker_char, proj_dir .. '\n'), 'v$;j sent only characterwise selection, not whole line')

  -- Visual-block (<C-v>) selection across lines 6..7 after multi-byte UTF-8 prefix
  vim.api.nvim_win_set_cursor(0, { 6, #utf8_prefix })
  vim.api.nvim_feedkeys(vim.keycode '<C-v>j$;j', 'x', false)
  assert_eq(true, wait_file_eq(marker_block, 'blk1\n' .. proj_dir .. '\n'), '<C-v> block selection sliced cleanly past UTF-8 prefix')

  vim.api.nvim_feedkeys(vim.keycode '<leader>cj', 'x', false)
  local entry = l3_eval.get_proc(proj_hash, 7)
  assert(entry and entry.buf, 'terminal entry exists for slot 7')
  assert_eq(entry.buf, vim.api.nvim_get_current_buf(), '<leader>cj focused terminal buffer')

  if vim.api.nvim_buf_is_valid(script_buf) then vim.api.nvim_buf_delete(script_buf, { force = true }) end
  if vim.api.nvim_buf_is_valid(other_buf) then vim.api.nvim_buf_delete(other_buf, { force = true }) end
  leave_temp_project(orig_cwd, proj_dir, proj_hash)

  debug_print 'test project.l4_keys (keybindings: mark/nav/goto + ; send & repeat) 1 done'
end

local function test_project_l4_keys2()
  debug_print 'test project.l4_keys (keybindings: , spawn proc plain + json + repeat) 2..'

  l2_pl.reset()
  l4_keys.setup()

  local orig_cwd, proj_dir, hash = enter_temp_project()
  local procs_buf_file = proj_dir .. '/procs.txt'
  local plain_script = proj_dir .. '/write_pwd.sh'
  local out_plain = proj_dir .. '/proc_plain.txt'
  local out_json = proj_dir .. '/proc_json.txt'
  local out_repeat = proj_dir .. '/proc_repeat.txt'

  l0_io.write_file(plain_script, string.format("#!/bin/sh\npwd > '%s'\n", out_plain))
  vim.uv.fs_chmod(plain_script, 493)

  l0_io.write_file(
    procs_buf_file,
    table.concat({
      'sh ' .. plain_script,
      vim.json.encode { cmd = string.format("pwd > '%s'", out_json) },
      vim.json.encode { cmd = string.format("pwd > '%s'", out_repeat) },
      '{"cmd": "pwd",}',
    }, '\n')
  )

  vim.cmd.edit(vim.fn.fnameescape(procs_buf_file))
  local buf = vim.api.nvim_get_current_buf()

  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(',j', 'x', false)
  assert_eq(true, wait_file_eq(out_plain, proj_dir .. '\n'), ',j plain proc pwd matched project cwd')

  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  vim.api.nvim_feedkeys(',k', 'x', false)
  assert_eq(true, wait_file_eq(out_json, proj_dir .. '\n'), ',k JSON proc pwd matched project cwd')

  vim.api.nvim_win_set_cursor(0, { 3, 0 })
  vim.api.nvim_feedkeys('.', 'x', false)
  assert_eq(true, wait_file_eq(out_repeat, proj_dir .. '\n'), '`.` dot-repeat proc pwd matched project cwd')

  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  vim.api.nvim_feedkeys(',l', 'x', false)
  assert_eq(false, l2_pl.get_payload(hash, 15), 'malformed JSON did not write payload to slot 15')

  assert_eq(0, l2_pl.set_payload(hash, 13, { ty = 'proc', cmd = { 'sleep', '10' }, cwd = proj_dir }), 'set sleep proc on slot 13')
  assert_eq(0, l3_eval.exec(hash, 13), 'start sleep proc on slot 13')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(',j', 'x', false)
  assert_deep_eq({ 'sleep', '10' }, l2_pl.get_payload(hash, 13).cmd, 'busy slot 13 payload was not overwritten by ,j')

  if vim.api.nvim_buf_is_valid(buf) then vim.api.nvim_buf_delete(buf, { force = true }) end
  leave_temp_project(orig_cwd, proj_dir, hash)

  debug_print 'test project.l4_keys (keybindings: , spawn proc plain + json + repeat) 2 done'
end

local function test_project_l4_keys3()
  debug_print 'test project.l4_keys (cold-start, respawn, utf8 block, invalid json/busy slot) 3..'

  l2_pl.reset()

  local orig_cwd, proj_dir, proj_hash = enter_temp_project()
  local file_a = proj_dir .. '/a.txt'
  local script_file = proj_dir .. '/edge.sh'
  local out_respawn = proj_dir .. '/out_respawn.txt'
  local out_block = proj_dir .. '/out_block.txt'

  l0_io.write_file(file_a, 'hello')
  l0_io.write_file(
    script_file,
    table.concat({
      string.format("pwd > '%s'", out_respawn),
      string.format("# ä→🚀 | echo blk1 > '%s'", out_block),
      string.format("# ä→🚀 | pwd >> '%s'", out_block),
      '{"cmd": "pwd",}',
    }, '\n')
  )

  -- 1. Cold-start persistence: mark slot 1, reset l2_pl memory, then open term slot 1
  vim.cmd.edit(vim.fn.fnameescape(file_a))
  local buf_a = vim.api.nvim_get_current_buf()
  vim.api.nvim_feedkeys(vim.keycode '<leader>mj', 'x', false)

  l2_pl.reset() -- simulate fresh Neovim session
  local t_buf1 = l4_keys.ensure_term(proj_hash, 1, proj_dir)
  assert(t_buf1 ~= nil, 'ensure_term succeeded on cold start')

  l2_pl.reset()
  assert_eq(0, l2_pl.read_project_payloads(proj_hash), 're-read project payloads from disk')
  local p1 = l2_pl.get_payload(proj_hash, 1)
  assert(type(p1) == 'table' and p1.path == file_a, 'slot 1 survived cold-start write of slot 7')

  -- 2. Exited/deleted terminal buffer recovery via `;j`
  vim.api.nvim_buf_delete(t_buf1, { force = true })
  vim.cmd.edit(vim.fn.fnameescape(script_file))
  local script_buf = vim.api.nvim_get_current_buf()

  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(';j', 'x', false)
  assert_eq(true, wait_file_eq(out_respawn, proj_dir .. '\n'), ';j respawned deleted terminal and executed line 1')

  -- 3. Visual-block (<C-v>) selection after multi-byte UTF-8 prefix (`# ä→🚀 | `)
  local utf8_prefix = '# ä→🚀 | '
  vim.api.nvim_win_set_cursor(0, { 2, #utf8_prefix })
  vim.api.nvim_feedkeys(vim.keycode '<C-v>j$;j', 'x', false)
  assert_eq(true, wait_file_eq(out_block, 'blk1\n' .. proj_dir .. '\n'), '<C-v> block selection sliced cleanly past UTF-8 prefix')

  -- 4. Malformed JSON on line 4 does not write payload or spawn process
  vim.api.nvim_win_set_cursor(0, { 4, 0 })
  vim.api.nvim_feedkeys(',k', 'x', false)
  assert_eq(false, l2_pl.get_payload(proj_hash, 14), 'malformed JSON did not overwrite slot 14')

  -- 5. Busy process slot rejects overwrite while running
  assert_eq(0, l2_pl.set_payload(proj_hash, 13, { ty = 'proc', cmd = { 'sleep', '10' }, cwd = proj_dir }), 'set sleep proc on slot 13')
  assert_eq(0, l3_eval.exec(proj_hash, 13), 'start sleep proc on slot 13')
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_feedkeys(',j', 'x', false)
  local p13 = l2_pl.get_payload(proj_hash, 13)
  assert_deep_eq({ 'sleep', '10' }, p13.cmd, 'busy slot 13 payload was not overwritten by ,j')

  if vim.api.nvim_buf_is_valid(buf_a) then vim.api.nvim_buf_delete(buf_a, { force = true }) end
  if vim.api.nvim_buf_is_valid(script_buf) then vim.api.nvim_buf_delete(script_buf, { force = true }) end
  leave_temp_project(orig_cwd, proj_dir, proj_hash)

  debug_print 'test project.l4_keys (cold-start, respawn, utf8 block, invalid json/busy slot) 3 done'
end

local function run_tests()
  local dir = vim.fn.stdpath 'state'
  local pfx = 'run_bu_tests_moved__'
  local function is_target(f)
    local h = f:match '^project_(%x+)%.txt$'
    return f == 'projects.txt' or (h ~= nil and #h == 16)
  end
  local function files()
    local h = assert(vim.uv.fs_scandir(dir))
    local res = {}
    while true do
      local f, t = vim.uv.fs_scandir_next(h)
      if not f then break end
      if t == 'file' or t == 'link' or not t then res[#res + 1] = f end
    end
    return res
  end
  local initial = files()
  for _, f in ipairs(initial) do
    assert_eq(false, vim.startswith(f, pfx), string.format("Leftover backup '%s'", f))
  end

  local _ok, _err = xpcall(function()
    for _, f in ipairs(initial) do
      if is_target(f) then assert_eq(true, vim.uv.fs_rename(dir .. '/' .. f, dir .. '/' .. pfx .. f), string.format("Backup rename '%s'", f)) end
    end
    test_project_l0_io1()
    test_project_l0_io2()
    test_project_l0_io3()
    test_project_l1_proj1()
    test_project_l1_proj2()
    test_project_l1_proj3()
    test_project_l2_pl1()
    test_project_l3_eval1()
    test_project_l3_eval2()
    test_project_l3_eval3()
    test_project_l3_eval4()
    test_project_l4_keys_fn1()
    test_project_l4_keys1()
    test_project_l4_keys2()
    test_project_l4_keys3()
    -- test_project_X()
  end, debug.traceback)

  for _, f in ipairs(files()) do
    if is_target(f) then assert_eq(true, vim.uv.fs_unlink(dir .. '/' .. f), string.format("Cleanup unlink '%s'", f)) end
  end
  for _, f in ipairs(files()) do
    if vim.startswith(f, pfx) then assert_eq(true, vim.uv.fs_rename(dir .. '/' .. f, dir .. '/' .. f:sub(#pfx + 1)), string.format("Restore rename '%s'", f)) end
  end
end

--=tests_setup
vim.fn.mkdir(vim.fn.stdpath 'state', 'p')
vim.fn.mkdir(vim.fn.stdpath 'data', 'p')

--=tests_exec
run_tests()

--=tests_result
if failures > 0 then
  vim.cmd.cquit()
else
  debug_print 'Result: OK.'
  os.exit(0)
end
