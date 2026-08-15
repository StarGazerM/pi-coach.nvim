local repository_root = assert(vim.env.PI_COACH_TEST_ROOT, "PI_COACH_TEST_ROOT is required")
vim.opt.runtimepath:prepend(repository_root)

local function assert_equal(actual, expected, label)
  if actual ~= expected then
    error(string.format("%s: expected %q, got %q", label, expected, actual))
  end
end

local test_root = vim.fn.tempname()
vim.fn.mkdir(test_root, "p")
local goal_path = vim.fs.joinpath(test_root, "GOAL.md")
local source_path = vim.fs.joinpath(test_root, "main.lua")
vim.fn.writefile({ "return 42" }, source_path)
vim.fn.writefile({ "# Shared goal", "", "Ship the safe parser path." }, goal_path)
local stored_goals_path = vim.fs.joinpath(vim.fn.stdpath("state"), "pi-coach", "goals.json")
vim.fn.mkdir(vim.fs.dirname(stored_goals_path), "p")
vim.fn.writefile({ "[1]" }, stored_goals_path)

local coach = require("pi-coach")
coach.setup({
  events = { "BufWritePost" },
  binary = "/usr/bin/false",
  auto_open = false,
  debounce_ms = 0,
  cooldown_ms = 0,
})

local goal, source = coach.current_goal(test_root)
assert_equal(goal, "# Shared goal\n\nShip the safe parser path.", "GOAL.md content")
assert_equal(source, "GOAL.md", "GOAL.md source")

coach.set_goal("Use the local experiment first.", test_root)
goal, source = coach.current_goal(test_root)
assert_equal(goal, "Use the local experiment first.", "override content")
assert_equal(source, "local override", "override source")

coach.set_goal(nil, test_root)
goal, source = coach.current_goal(test_root)
assert_equal(goal, "# Shared goal\n\nShip the safe parser path.", "fallback content")
assert_equal(source, "GOAL.md", "fallback source")

vim.fn.writefile({ "# Updated goal", "", "Verify without restarting." }, goal_path)
goal = coach.current_goal(test_root)
assert_equal(goal, "# Updated goal\n\nVerify without restarting.", "fresh file content")

vim.cmd.edit(vim.fn.fnameescape(goal_path))
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# Saved goal", "", "Refresh the coach display." })
vim.cmd.write()
vim.wait(120)
local coach_buffer = vim.fn.bufnr("Pi Code Coach")
local coach_text = table.concat(vim.api.nvim_buf_get_lines(coach_buffer, 0, -1, false), "\n")
assert(coach_text:find("GOAL.md refreshed", 1, true), "saving GOAL.md should refresh the displayed status")

coach.set_goal("Keep the local override active.", test_root)
vim.api.nvim_buf_set_lines(0, 0, -1, false, { "# Saved again", "", "The override should still win." })
vim.cmd.write()
vim.wait(120)
coach_text = table.concat(vim.api.nvim_buf_get_lines(coach_buffer, 0, -1, false), "\n")
assert(
  coach_text:find("GOAL.md saved; local override still active", 1, true),
  "saving GOAL.md should report an active override:\n" .. coach_text
)
coach.set_goal(nil, test_root)

vim.fn.writefile({}, goal_path)
goal, source = coach.current_goal(test_root)
assert_equal(goal, nil, "empty file goal")
assert_equal(source, nil, "empty file source")

vim.fn.writefile({ string.rep("x", 4097) }, goal_path, "b")
goal, source = coach.current_goal(test_root)
assert_equal(goal, nil, "oversized file goal")
assert_equal(source, nil, "oversized file source")

vim.fn.writefile({ "# Buffer goal", "", "Resolve a folder that only has GOAL.md." }, goal_path)
vim.cmd.edit(vim.fn.fnameescape(source_path))
goal, source = coach.current_goal()
assert_equal(goal, "# Buffer goal\n\nResolve a folder that only has GOAL.md.", "buffer project goal")
assert_equal(source, "GOAL.md", "buffer project source")

local repository = vim.fs.joinpath(test_root, "repository")
local nested_project = vim.fs.joinpath(repository, "crates", "parser")
vim.fn.mkdir(vim.fs.joinpath(repository, ".git"), "p")
vim.fn.mkdir(nested_project, "p")
vim.fn.writefile({ "[package]", 'name = "parser"' }, vim.fs.joinpath(nested_project, "Cargo.toml"))
vim.fn.writefile({ "# Repository goal", "", "Use this from the nested crate." }, vim.fs.joinpath(repository, "GOAL.md"))
vim.fn.writefile({ "fn main() {}" }, vim.fs.joinpath(nested_project, "main.rs"))
vim.cmd.edit(vim.fn.fnameescape(vim.fs.joinpath(nested_project, "main.rs")))
goal, source = coach.current_goal()
assert_equal(goal, "# Repository goal\n\nUse this from the nested crate.", "outer repository goal")
assert_equal(source, "GOAL.md", "outer repository source")

vim.fn.writefile({ "# Nested goal", "", "Prefer this for the parser crate." }, vim.fs.joinpath(nested_project, "GOAL.md"))
goal, source = coach.current_goal()
assert_equal(goal, "# Repository goal\n\nUse this from the nested crate.", "established repository goal")
assert_equal(source, "GOAL.md", "established repository source")

local pi_project = vim.fs.joinpath(test_root, "pi-project")
vim.fn.mkdir(vim.fs.joinpath(pi_project, ".pi"), "p")
vim.fn.mkdir(vim.fs.joinpath(pi_project, "src"), "p")
vim.fn.writefile({ "# Pi project goal", "", "Use the .pi project root." }, vim.fs.joinpath(pi_project, "GOAL.md"))
local pi_source = vim.fs.joinpath(pi_project, "src", "main.py")
vim.fn.writefile({ "print('ok')" }, pi_source)
vim.cmd.edit(vim.fn.fnameescape(pi_source))
goal, source = coach.current_goal()
assert_equal(goal, "# Pi project goal\n\nUse the .pi project root.", ".pi project goal")
assert_equal(source, "GOAL.md", ".pi project source")

local project_a = vim.fs.joinpath(test_root, "project-a")
local project_b = vim.fs.joinpath(test_root, "project-b")
vim.fn.mkdir(vim.fs.joinpath(project_a, ".git"), "p")
vim.fn.mkdir(vim.fs.joinpath(project_b, ".git"), "p")
vim.fn.writefile({ "# Project A goal" }, vim.fs.joinpath(project_a, "GOAL.md"))
vim.fn.writefile({ "# Project B goal" }, vim.fs.joinpath(project_b, "GOAL.md"))
local source_a = vim.fs.joinpath(project_a, "main.lua")
local source_b = vim.fs.joinpath(project_b, "main.lua")
vim.fn.writefile({ "return 'a'" }, source_a)
vim.fn.writefile({ "return 'b'" }, source_b)
vim.cmd.edit(vim.fn.fnameescape(source_a))
local buffer_a = vim.api.nvim_get_current_buf()
coach.analyze(buffer_a, "test", true)
vim.cmd.edit(vim.fn.fnameescape(source_b))
coach.set_goal("Work on the currently open project.")
goal, source = coach.current_goal(project_b)
assert_equal(goal, "Work on the currently open project.", "current-buffer override")
assert_equal(source, "local override", "current-buffer override source")
goal, source = coach.current_goal(project_a)
assert_equal(goal, "# Project A goal", "previous project remains unchanged")
assert_equal(source, "GOAL.md", "previous project goal source")

coach.stop()

print("goal_spec: ok")
