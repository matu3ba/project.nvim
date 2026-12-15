# Projects.nvim

Flexible library for developers to solve the core aspects of editor and task
execution in projects without going deep into build system or configuration
management and staying out of the way:
* 1. filepath storage and lookup
* 2. root + workspaces
* 3. env + vars
* 4. exec, tasks + launching (with and without shell)
* 5. ui, ux with state persistence

User is responsible to create cmds for execution in shell or non-shell
and responsible for project content, not plugin.
Plugin responsible for path creation and hashing with lookups to simplify
common path hackery.

When in doubt, use a configuration and build system instead of this plugin.

## Requirements

```lua
assert(vim.version().minor >= 13)
--cli test via :lua assert(vim.version().minor >= 13)
```

## Usage

Lazy
```
{ 'matu3ba/project.nvim', branch = 'main', lazy = true },
```

**It is expected that you customize this plugin** to your workflows, since
for simplicity this plugins defaults to `project = cwd` of the window and the project
storage and links also depend currently on the absolute project path.

Example
```
require('project.l4_keys').setup()
```
provides
* slots 1-6 for file marking via `<leader>-m + uiojlk` and selection via `<leader>-uiojlk`
* slots 7-12 for term creation via `<leader>-c + uiojlk` and selection sending/line sending via `; + uiojlk`
* slots 13-18 for space-seperated cmd/json selection and sending/line process creation via `, + uiojlk` (beta)

## Development

```sh
nvim --headless --clean -l test/test_runner.lua
DEBUG=1 nvim --headless --clean -l test/test_runner.lua
find . -name "*.lua" | entr -c nvim --headless --clean -l test/test_runner.lua
./nvim.sh
stylua --check .
```


### Config

Lazy
```lua
-- ~/.config/nvim/lua/my_plugins.lua
{
  { 'matu3ba/project.nvim', branch = 'main', lazy = true, dev = true },
}

-- $cat ~/.config/nvim/init.lua | grep -A 7 lazy_opts
local lazy_opts = {
  rocks = { enabled = false },
  lockfile = vim.fn.expand '~/dotfiles/.config/nvim/lazy-lock.json',
  dev = {
    path = '~/my',
    fallback = true,
  },
}
require('lazy').setup('my_plugins', lazy_opts)
-- (omitted)
```

## Design

Layered design
Layer | File                    | Function
----  | -----                   | -----
0     | lua/project/l0_io.lua   | Input and output functions.
1     | lua/project/l1_proj.lua | Project files path and linkage, repair.
2     | lua/project/l2_pl.lua   | Project payload/content reading/writing.
3     | lua/project/l3_eval.lua | Project payload/content evaluation.
4     | lua/project/l4_keys.lua | Key bindings with application logic.

## Plans
* cwd-relative basic shell + cmd sending, including from line under cursor and block selection
* cwd-relative cmd exec, including from line under cursor
* project multi-storage: per line json, per line file
* optional namespaces and names and filters
* standard things to inspect project state, manually copy-paste commands

## Inspiration
1. Mostly inspired daily usage harpoon for years and tailoring
   * clear layering and no one fat json for lookup, editing  and cmd execution
2. Looking into complexity of various configuration and build system (k8s, nix, zig, etc)
   * deciding what not to build
3. In spirit of mini.nvim, but different files for users
   * user must build their own logic for common workflows
4. Usage of various shells for various config and build systems
   * just another tool to automate workflows
