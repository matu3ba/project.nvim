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
  local hash = vim.fn.sha256(abs_root):sub(1, 16)
  return hash, abs_root
end

---@param slot integer 1..6
M.mark_file = function(slot)
  local path = l1_proj.norm_abspath(vim.api.nvim_buf_get_name(0))
  if vim.bo[0].buftype ~= '' or path == '' then return end

  local hash, root = current_project()
  l1_proj.add_project(root)
  l2_pl.set_payload(hash, slot, { ty = 'file', path = path })
  l2_pl.write_payload(hash, slot)
end

---@param slot integer 1..6
M.nav_file = function(slot)
  local hash = current_project()
  if not l2_pl.get_payload(hash, slot) then l2_pl.read_payload(hash, slot) end
  l3_eval.exec(hash, slot)
end

---@param slot integer 1..6
M.goto_term = function(slot)
  local term_slot = slot + 6
  local hash, root = current_project()
  if not l2_pl.get_payload(hash, term_slot) then
    if l2_pl.read_payload(hash, term_slot) ~= 0 then
      l1_proj.add_project(root)
      l2_pl.set_payload(hash, term_slot, { ty = 'cmd', cwd = root })
      l2_pl.write_payload(hash, term_slot)
    end
  end
  l3_eval.exec(hash, term_slot)
end

M.setup = function()
  local opts = { silent = true }
  for slot, key in ipairs(slot_keys) do
    vim.keymap.set('n', '<leader>' .. key, function() M.nav_file(slot) end, opts)
    vim.keymap.set('n', '<leader>m' .. key, function() M.mark_file(slot) end, opts)
    vim.keymap.set('n', '<leader>c' .. key, function() M.goto_term(slot) end, opts)
  end
end

return M
