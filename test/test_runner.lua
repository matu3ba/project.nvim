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
-- local l4_keys = require 'project.l4_keys'

--=tests_state
local failures = 0

--=functions
local function out(str) io.stdout:write(str .. '\n') end

local function debug_print(str)
  if is_debug then out(str) end
end

local function assert_eq(expected, actual, desc)
  if expected ~= actual then
    out(string.format("❌ FAIL: '%s | Exp: '%q' | Act: '%q'", desc, expected, actual))
    failures = failures + 1
  else
    debug_print(string.format('✅ PASS: %s', desc))
  end
end

local function assert_deep_eq(expected, actual, desc)
  if not vim.deep_equal(expected, actual) then
    out(string.format("❌ FAIL: '%s' | Exp: '%s' | Act: '%s'", desc, vim.inspect(expected), vim.inspect(actual)))
    failures = failures + 1
  else
    debug_print(string.format('✅ PASS: %s', desc))
  end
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
  debug_print 'test project.l3_eval (json payloads eval cmd + file) 1..'

  local hash = '2824684de3d1a193' -- /etc
  local tmpfile = vim.fn.tempname()
  l0_io.write_file(tmpfile, 'hello buf4')
  l2_pl.reset()

  -- offset 1..6: file-slots
  assert_eq(0, l2_pl.set_payload(hash, 1, { ty = 'file', path = tmpfile }), 'set file slot 1')
  assert_eq(0, l3_eval.exec(hash, 1), 'exec file slot 1 return 0')
  local file_buf = vim.api.nvim_get_current_buf()
  assert_eq(tmpfile, vim.api.nvim_buf_get_name(file_buf), 'current buffer matches tmpfile')

  -- offset 7..12: cmd-slots
  assert_eq(0, l2_pl.set_payload(hash, 7, { ty = 'cmd', cmd = 'echo ok' }), 'set cmd slot 7')
  assert_eq(0, l3_eval.exec(hash, 7), 'exec cmd slot 7 return 0')
  local term_buf = vim.api.nvim_get_current_buf()
  assert_eq('terminal', vim.bo[term_buf].buftype, 'current buffer is terminal')

  -- check error cases
  assert_eq(1, select(1, l3_eval.exec(hash, 2)), 'exec empty slot returns 1')
  assert_eq(0, l2_pl.set_payload(hash, 3, { ty = 'unknown' }), 'set unknown ty')
  assert_eq(3, select(1, l3_eval.exec(hash, 3)), 'exec unknown ty returns 1')
  assert_eq(0, l2_pl.set_payload(hash, 4, { ty = 'file' }), 'set file without path')
  assert_eq(1, select(1, l3_eval.exec(hash, 4)), 'exec file without path returns 1')

  if vim.api.nvim_buf_is_valid(term_buf) then vim.api.nvim_buf_delete(term_buf, { force = true }) end
  if vim.api.nvim_buf_is_valid(file_buf) then vim.api.nvim_buf_delete(file_buf, { force = true }) end
  pcall(vim.uv.fs_unlink, tmpfile)

  debug_print 'test project.l3_eval (json payloads eval cmd + file) 1 done'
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
  -- os.exit(0) -- a call to os.exit(0) does not flush neovim buffers
end
