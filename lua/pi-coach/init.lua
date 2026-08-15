local M = {}

local uv = vim.uv or vim.loop

local defaults = {
  enabled = true,
  binary = "pi",
  debounce_ms = 2500,
  cooldown_ms = 12000,
  auto_open = true,
  coach_width = 58,
  thinking = "low",
  action_thinking = "medium",
  provider = nil,
  model = nil,
  goal_file = "GOAL.md",
  max_goal_bytes = 4096,
  max_context_bytes = 24000,
  max_file_bytes = 512000,
  excerpt_lines = 120,
  diagnostic_limit = 12,
  ignored_filetypes = {
    "alpha",
    "dashboard",
    "help",
    "lazy",
    "mason",
    "neo-tree",
    "notify",
    "oil",
    "pi-coach",
    "qf",
    "snacks_dashboard",
    "terminal",
  },
  events = { "BufWritePost", "InsertLeave", "DiagnosticChanged" },
  read_only_tools = { "read", "grep", "find", "ls" },
  action_tools = { "read", "grep", "find", "ls", "edit", "write", "bash" },
}

local config = vim.deepcopy(defaults)

local state = {
  enabled = true,
  buffer = nil,
  rpc = nil,
  rpc_root = nil,
  rpc_generation = 0,
  stdout_fragment = "",
  stderr = "",
  response = "",
  status = "Idle",
  busy = false,
  action_running = false,
  pending = nil,
  pending_generation = 0,
  generation = 0,
  request_id = 0,
  last_run = 0,
  last_source_buf = nil,
  last_source_path = nil,
  last_event = nil,
  goals = {},
  goal_file_warnings = {},
  snapshots = {},
  render_generation = 0,
}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Pi Code Coach" })
end

local function clip(text, limit)
  if #text <= limit then
    return text
  end
  return text:sub(1, limit) .. "\n... [context clipped]"
end

local function list_contains(items, value)
  for _, item in ipairs(items) do
    if item == value then
      return true
    end
  end
  return false
end

local function valid_source_buffer(buf)
  if not (buf and vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_is_loaded(buf)) then
    return false
  end
  if vim.bo[buf].buftype ~= "" then
    return false
  end
  if list_contains(config.ignored_filetypes, vim.bo[buf].filetype) then
    return false
  end
  return vim.api.nvim_buf_get_name(buf) ~= ""
end

local function canonical_root(path)
  if not path or path == "" then
    return path
  end
  path = vim.fs.normalize(path)
  return uv.fs_realpath(path) or path
end

local function project_root(buf)
  local path = vim.api.nvim_buf_get_name(buf)
  local root = vim.fs.root(path, { ".git", ".pi", "Cargo.toml", "package.json", "pyproject.toml", "go.mod" })
  if not root then
    root = vim.fs.root(path, { config.goal_file })
  end
  return canonical_root(root or vim.fs.dirname(path) or vim.fn.getcwd())
end

local function relative_path(path, root)
  local prefix = root:gsub("/+$", "") .. "/"
  if path:sub(1, #prefix) == prefix then
    return path:sub(#prefix + 1)
  end
  return path
end

local function active_root()
  local current = vim.api.nvim_get_current_buf()
  if valid_source_buffer(current) then
    return project_root(current)
  end
  if valid_source_buffer(state.last_source_buf) then
    return project_root(state.last_source_buf)
  end
  return canonical_root(state.rpc_root or vim.fn.getcwd())
end

local function goals_path()
  return vim.fn.stdpath("state") .. "/pi-coach/goals.json"
end

local function load_goals()
  local ok, lines = pcall(vim.fn.readfile, goals_path())
  if not ok or #lines == 0 then
    state.goals = {}
    return
  end
  local decoded_ok, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  state.goals = {}
  if decoded_ok and type(decoded) == "table" then
    for root, goal in pairs(decoded) do
      if type(root) == "string" then
        state.goals[canonical_root(root)] = goal
      end
    end
  end
end

local function save_goals()
  local path = goals_path()
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local stored_goals = next(state.goals) == nil and vim.empty_dict() or state.goals
  local ok, encoded = pcall(vim.json.encode, stored_goals)
  if not ok then
    notify("Could not encode Pi Coach goals.", vim.log.levels.ERROR)
    return false
  end
  local write_ok = pcall(vim.fn.writefile, { encoded }, path)
  if not write_ok then
    notify("Could not save Pi Coach goals.", vim.log.levels.ERROR)
  end
  return write_ok
end

local function override_goal_for(root)
  root = canonical_root(root)
  local goal = state.goals[root]
  return type(goal) == "string" and vim.trim(goal) ~= "" and goal or nil
end

local function warn_goal_file(path, message)
  if state.goal_file_warnings[path] ~= message then
    state.goal_file_warnings[path] = message
    notify(message, vim.log.levels.WARN)
  end
end

local function goal_file_path(root)
  root = canonical_root(root)
  if not root or type(config.goal_file) ~= "string" or config.goal_file == "" then
    return nil
  end

  local candidates = { vim.fs.joinpath(root, config.goal_file) }
  for _, marker in ipairs({ ".git", ".pi" }) do
    local outer_root = vim.fs.root(root, { marker })
    local candidate = outer_root and vim.fs.joinpath(outer_root, config.goal_file) or nil
    if candidate and candidate ~= candidates[1] then
      table.insert(candidates, candidate)
    end
  end

  for _, candidate in ipairs(candidates) do
    local stat = uv.fs_stat(candidate)
    if stat then
      return candidate, stat
    end
  end
  return nil, nil
end

local function goal_file_for(root)
  local path, stat = goal_file_path(root)
  if not path then
    return nil, nil
  end
  if stat.type ~= "file" then
    warn_goal_file(path, config.goal_file .. " must be a regular file; ignoring it.")
    return nil, nil
  end
  if stat.size > config.max_goal_bytes then
    warn_goal_file(path, string.format(
      "%s is %d bytes; the configured limit is %d, so it was ignored.",
      config.goal_file,
      stat.size,
      config.max_goal_bytes
    ))
    return nil, nil
  end

  local file, open_error = uv.fs_open(path, "r", 438)
  if not file then
    warn_goal_file(path, "Could not read " .. config.goal_file .. ": " .. (open_error or "unknown error"))
    return nil, nil
  end
  local content, read_error
  if stat.size > 0 then
    content, read_error = uv.fs_read(file, stat.size, 0)
  else
    content = ""
  end
  uv.fs_close(file)
  if not content then
    warn_goal_file(path, "Could not read " .. config.goal_file .. ": " .. (read_error or "unknown error"))
    return nil, nil
  end

  state.goal_file_warnings[path] = nil
  content = vim.trim(content:gsub("\r\n", "\n"))
  return content ~= "" and content or nil, path
end

local function goal_for(root)
  local override = override_goal_for(root)
  if override then
    return override, "local override"
  end

  local file_goal, path = goal_file_for(root)
  if file_goal then
    return file_goal, vim.fs.basename(path)
  end
  return nil, nil
end

local function coach_buffer()
  if state.buffer and vim.api.nvim_buf_is_valid(state.buffer) then
    return state.buffer
  end

  local buf = vim.api.nvim_create_buf(false, true)
  state.buffer = buf
  vim.api.nvim_buf_set_name(buf, "Pi Code Coach")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].modifiable = false

  vim.keymap.set("n", "q", function()
    local win = vim.fn.bufwinid(buf)
    if win ~= -1 then
      vim.api.nvim_win_close(win, true)
    end
  end, { buffer = buf, desc = "Close Pi coach" })
  vim.keymap.set("n", "r", function()
    M.analyze(state.last_source_buf or vim.api.nvim_get_current_buf(), "manual", true)
  end, { buffer = buf, desc = "Run Pi coach" })
  vim.keymap.set("n", "a", M.apply, { buffer = buf, desc = "Apply recommendation with Pi" })
  vim.keymap.set("n", "c", M.chat, { buffer = buf, desc = "Open interactive Pi" })
  vim.keymap.set("n", "g", M.prompt_goal, { buffer = buf, desc = "Set current Pi goal" })
  vim.keymap.set("n", "e", M.toggle_enabled, { buffer = buf, desc = "Toggle automatic coaching" })

  return buf
end

local function coach_lines()
  local current_root = state.rpc_root or active_root()
  local root = current_root and ("`" .. current_root .. "`") or "_none_"
  local goal, goal_source = goal_for(current_root)
  local goal_section = goal
      and table.concat({ "**Goal source:** `" .. goal_source .. "`", "", "## Current goal", "", goal }, "\n")
    or "**Goal:** _not set_"
  local source = state.last_source_path and ("`" .. state.last_source_path .. "`") or "_none_"
  local body = state.response ~= "" and state.response or "_Waiting for a meaningful code change._"
  local enabled = state.enabled and "enabled" or "disabled"

  return vim.split(table.concat({
    "# Pi Code Coach",
    "",
    "**Status:** " .. state.status .. " · automatic coaching " .. enabled,
    "**Project:** " .. root,
    goal_section,
    "**Source:** " .. source,
    "",
    "---",
    "",
    body,
    "",
    "---",
    "",
    "`r` analyze · `a` apply · `g` goal · `c` full chat · `e` enable/disable · `q` close",
  }, "\n"), "\n", { plain = true })
end

local function render()
  local buf = coach_buffer()
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, coach_lines())
  vim.bo[buf].modifiable = false
end

local function render_soon()
  state.render_generation = state.render_generation + 1
  local generation = state.render_generation
  vim.defer_fn(function()
    if generation == state.render_generation then
      render()
    end
  end, 80)
end

local function open_coach()
  local buf = coach_buffer()
  local existing = vim.fn.bufwinid(buf)
  if existing ~= -1 then
    return existing
  end

  local previous = vim.api.nvim_get_current_win()
  vim.cmd("botright vsplit")
  local win = vim.api.nvim_get_current_win()
  vim.api.nvim_win_set_buf(win, buf)
  vim.api.nvim_win_set_width(win, config.coach_width)
  vim.wo[win].wrap = true
  vim.wo[win].linebreak = true
  vim.wo[win].number = false
  vim.wo[win].relativenumber = false
  vim.wo[win].signcolumn = "no"
  if vim.api.nvim_win_is_valid(previous) then
    vim.api.nvim_set_current_win(previous)
  end
  return win
end

local function close_coach()
  local buf = state.buffer
  if not (buf and vim.api.nvim_buf_is_valid(buf)) then
    return
  end
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buf then
      vim.api.nvim_win_close(win, true)
    end
  end
end

local function stop_rpc()
  state.rpc_generation = state.rpc_generation + 1
  if state.rpc then
    pcall(function()
      state.rpc:kill(15)
    end)
  end
  state.rpc = nil
  state.rpc_root = nil
  state.busy = false
  state.stdout_fragment = ""
end

local function rpc_command(root)
  local session_hash = vim.fn.sha256(root):sub(1, 16)
  local session_dir = vim.fn.stdpath("state") .. "/pi-coach/sessions/" .. session_hash
  vim.fn.mkdir(session_dir, "p")

  local cmd = {
    config.binary,
    "--mode",
    "rpc",
    "--name",
    "Neovim Code Coach",
    "--session-dir",
    session_dir,
    "--tools",
    table.concat(config.read_only_tools, ","),
    "--thinking",
    config.thinking,
    "--no-approve",
    "--no-extensions",
    "--no-skills",
    "--no-prompt-templates",
    "--append-system-prompt",
    table.concat({
      "You are a proactive, concise code coach embedded in Neovim.",
      "This coaching session is strictly read-only: inspect code but never modify files or run commands.",
      "Infer the programmer's immediate intent from the supplied edit, nearby code, diagnostics, and repository context.",
      "Recommend the single highest-value next move. Do not invent problems merely to produce advice.",
    }, " "),
  }

  if config.provider then
    vim.list_extend(cmd, { "--provider", config.provider })
  end
  if config.model then
    vim.list_extend(cmd, { "--model", config.model })
  end
  return cmd
end

local function finish_response()
  state.busy = false
  state.status = "Ready"
  render()
  if config.auto_open then
    open_coach()
  end

  local pending = state.pending
  state.pending = nil
  if pending and state.enabled then
    vim.defer_fn(function()
      M.analyze(pending.buf, pending.event, false)
    end, config.cooldown_ms)
  end
end

local function handle_rpc_event(event, generation)
  if generation ~= state.rpc_generation then
    return
  end
  if event.type == "agent_start" then
    state.busy = true
    state.response = ""
    state.status = "Analyzing…"
    render()
    return
  end

  if event.type == "message_update" then
    local update = event.assistantMessageEvent
    if update and update.type == "text_delta" and update.delta then
      state.response = state.response .. update.delta
      render_soon()
    end
    return
  end

  if event.type == "agent_settled" then
    finish_response()
    return
  end

  if event.type == "extension_error" then
    state.status = "Extension error"
    state.response = "Pi extension error: " .. (event.error or "unknown error")
    render()
    return
  end

  if event.type == "response" and event.success == false then
    state.busy = false
    state.status = "Request failed"
    state.response = event.error or "Pi rejected the coaching request."
    render()
  end
end

local function consume_stdout(data, generation)
  if generation ~= state.rpc_generation then
    return
  end
  state.stdout_fragment = state.stdout_fragment .. data
  while true do
    local newline = state.stdout_fragment:find("\n", 1, true)
    if not newline then
      break
    end
    local line = state.stdout_fragment:sub(1, newline - 1):gsub("\r$", "")
    state.stdout_fragment = state.stdout_fragment:sub(newline + 1)
    if line ~= "" then
      local ok, event = pcall(vim.json.decode, line)
      if ok then
        vim.schedule(function()
          handle_rpc_event(event, generation)
        end)
      end
    end
  end
end

local function ensure_rpc(root)
  if vim.fn.executable(config.binary) ~= 1 then
    notify("`pi` is not on PATH. Install Pi and run `/login` first.", vim.log.levels.ERROR)
    return false
  end

  if state.rpc and state.rpc_root == root then
    return true
  end

  stop_rpc()
  state.rpc_root = root
  state.stderr = ""
  local generation = state.rpc_generation
  local cmd = rpc_command(root)
  state.rpc = vim.system(cmd, {
    cwd = root,
    text = true,
    stdin = true,
    stdout = function(_, data)
      if data then
        consume_stdout(data, generation)
      end
    end,
    stderr = function(_, data)
      if data then
        state.stderr = state.stderr .. data
      end
    end,
  }, function(result)
    vim.schedule(function()
      local was_current = state.rpc_root == root and state.rpc_generation == generation
      if was_current then
        state.rpc = nil
        state.busy = false
        if result.code ~= 0 then
          state.status = "Pi stopped"
          state.response = clip(state.stderr ~= "" and state.stderr or ("Pi exited with code " .. result.code), 4000)
          render()
        end
      end
    end)
  end)
  return true
end

local function send_rpc(message)
  if not state.rpc then
    return false
  end
  state.request_id = state.request_id + 1
  local payload = vim.json.encode({
    id = "coach-" .. state.request_id,
    type = "prompt",
    message = message,
  }) .. "\n"
  local ok = pcall(function()
    state.rpc:write(payload)
  end)
  return ok
end

local function buffer_cursor(buf)
  for _, win in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_get_buf(win) == buf then
      return vim.api.nvim_win_get_cursor(win)
    end
  end
  return { 1, 0 }
end

local function format_diagnostics(buf)
  local diagnostics = vim.diagnostic.get(buf)
  if #diagnostics == 0 then
    return "None"
  end

  local severity_names = {
    [vim.diagnostic.severity.ERROR] = "error",
    [vim.diagnostic.severity.WARN] = "warning",
    [vim.diagnostic.severity.INFO] = "info",
    [vim.diagnostic.severity.HINT] = "hint",
  }
  local lines = {}
  for index, diagnostic in ipairs(diagnostics) do
    if index > config.diagnostic_limit then
      table.insert(lines, string.format("... and %d more", #diagnostics - config.diagnostic_limit))
      break
    end
    table.insert(lines, string.format(
      "- %s:%d:%d: %s%s",
      severity_names[diagnostic.severity] or "diagnostic",
      diagnostic.lnum + 1,
      diagnostic.col + 1,
      (diagnostic.message or ""):gsub("\n", " "),
      diagnostic.source and (" [" .. diagnostic.source .. "]") or ""
    ))
  end
  return table.concat(lines, "\n")
end

local function build_context(buf, event)
  local path = vim.api.nvim_buf_get_name(buf)
  local root = project_root(buf)
  local goal, goal_source = goal_for(root)
  local relpath = relative_path(path, root)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local content = table.concat(lines, "\n")
  local old = state.snapshots[path]
  state.snapshots[path] = content

  local diff = "No earlier editor snapshot is available; inspect the excerpt and repository context."
  if old and old ~= content and #old <= config.max_file_bytes and #content <= config.max_file_bytes then
    local ok, result = pcall(vim.diff, old, content, { result_type = "unified", ctxlen = 3 })
    if ok and result ~= "" then
      diff = result
    end
  elseif old == content then
    diff = "The text is unchanged; this trigger likely came from diagnostics or a save."
  end

  local cursor = buffer_cursor(buf)
  local half = math.floor(config.excerpt_lines / 2)
  local first = math.max(1, cursor[1] - half)
  local last = math.min(#lines, first + config.excerpt_lines - 1)
  local excerpt_lines = {}
  for line_number = first, last do
    table.insert(excerpt_lines, string.format("%5d | %s", line_number, lines[line_number]))
  end

  local budget = math.floor(config.max_context_bytes / 2)
  local prompt = table.concat({
    "A Neovim editing event occurred. Analyze it as a code coach.",
    "",
    "Event: " .. event,
    "Project root: " .. root,
    "Current project goal source: " .. (goal_source or "none"),
    "Current project goal:",
    goal or "Not set; infer only the immediate local intent.",
    "File: " .. relpath,
    string.format("Cursor: %d:%d", cursor[1], cursor[2] + 1),
    "Buffer state: " .. (vim.bo[buf].modified and "modified/unsaved" or "saved"),
    "",
    "Recent editor diff:",
    "```diff",
    clip(diff, budget),
    "```",
    "",
    string.format("Current excerpt (lines %d-%d):", first, last),
    "```" .. vim.bo[buf].filetype,
    clip(table.concat(excerpt_lines, "\n"), budget),
    "```",
    "",
    "Current diagnostics:",
    format_diagnostics(buf),
    "",
    "Use read-only repository tools when the diff alone is insufficient.",
    "Return concise Markdown with exactly these headings:",
    "## Observation",
    "## Next move",
    "## Why",
    "## Relevant files",
    "Recommend one next move, not a broad task list. If no meaningful action is warranted, say so clearly.",
  }, "\n")

  return clip(prompt, config.max_context_bytes), root, relpath
end

function M.analyze(buf, event, force)
  buf = buf or vim.api.nvim_get_current_buf()
  event = event or "manual"
  if not valid_source_buffer(buf) then
    if force then
      notify("The current buffer is not a file-backed source buffer.", vim.log.levels.WARN)
    end
    return
  end
  if not force and not state.enabled then
    return
  end

  if state.busy or state.action_running then
    state.pending = { buf = buf, event = event }
    return
  end

  local now = uv.now()
  local elapsed = now - state.last_run
  if not force and elapsed < config.cooldown_ms then
    state.pending = { buf = buf, event = event }
    state.pending_generation = state.pending_generation + 1
    local generation = state.pending_generation
    vim.defer_fn(function()
      if generation ~= state.pending_generation or not state.pending then
        return
      end
      local pending = state.pending
      state.pending = nil
      M.analyze(pending.buf, pending.event, false)
    end, config.cooldown_ms - elapsed)
    return
  end

  local prompt, root, relpath = build_context(buf, event)
  if not ensure_rpc(root) then
    return
  end

  state.last_run = now
  state.last_source_buf = buf
  state.last_source_path = relpath
  state.last_event = event
  state.busy = true
  state.status = "Queued…"
  state.response = ""
  render()

  if not send_rpc(prompt) then
    state.busy = false
    state.status = "Send failed"
    state.response = "Could not send the coaching request to Pi."
    render()
  end
end

local function schedule_analysis(buf, event)
  if not state.enabled or not valid_source_buffer(buf) then
    return
  end
  if event == "InsertLeave" and not vim.bo[buf].modified then
    return
  end

  state.generation = state.generation + 1
  local generation = state.generation
  vim.defer_fn(function()
    if generation == state.generation then
      M.analyze(buf, event, false)
    end
  end, config.debounce_ms)
end

function M.apply()
  if state.action_running then
    notify("An approved Pi action is already running.", vim.log.levels.WARN)
    return
  end
  if state.response == "" or not state.rpc_root then
    notify("There is no coach recommendation to apply.", vim.log.levels.WARN)
    return
  end

  local recommendation = state.response
  vim.ui.input({
    prompt = "Pi action: ",
    default = "Implement this recommendation safely and run focused checks.",
  }, function(instruction)
    if not instruction or vim.trim(instruction) == "" then
      return
    end
    vim.ui.select({ "Apply with Pi", "Cancel" }, {
      prompt = "Allow Pi to edit/create files and run commands in this project?",
    }, function(choice)
      if choice ~= "Apply with Pi" then
        return
      end

      local cmd = {
        config.binary,
        "--print",
        "--no-session",
        "--no-approve",
        "--tools",
        table.concat(config.action_tools, ","),
        "--thinking",
        config.action_thinking,
        "--no-extensions",
        "--no-skills",
        "--no-prompt-templates",
        "--append-system-prompt",
        "The user explicitly approved this action. Make the smallest safe change, inspect before editing, run focused verification, and summarize changed files.",
      }
      if config.provider then
        vim.list_extend(cmd, { "--provider", config.provider })
      end
      if config.model then
        vim.list_extend(cmd, { "--model", config.model })
      end
      local goal, goal_source = goal_for(state.rpc_root)
      table.insert(cmd, table.concat({
        instruction,
        "",
        "Current project goal source: " .. (goal_source or "none"),
        "Current project goal:",
        goal or "Not set.",
        "",
        "Coach recommendation:",
        recommendation,
        "",
        "Primary file: " .. (state.last_source_path or "unknown"),
      }, "\n"))

      state.action_running = true
      state.status = "Applying approved action…"
      render()
      vim.system(cmd, { cwd = state.rpc_root, text = true }, function(result)
        vim.schedule(function()
          state.action_running = false
          local stdout = result.stdout or ""
          local stderr = result.stderr or ""
          local output = stdout ~= "" and stdout or stderr
          state.response = table.concat({
            recommendation,
            "",
            "---",
            "",
            result.code == 0 and "## Applied action" or "## Action failed",
            "",
            clip(output ~= "" and output or ("Pi exited with code " .. result.code), 12000),
          }, "\n")
          state.status = result.code == 0 and "Action complete" or "Action failed"
          vim.cmd("checktime")
          render()
          open_coach()

          local pending = state.pending
          state.pending = nil
          if pending and state.enabled then
            M.analyze(pending.buf, pending.event, false)
          end
        end)
      end)
    end)
  end)
end

function M.chat()
  local ok, pi_nvim = pcall(require, "pi-nvim")
  if not ok then
    notify("aliou/nvim-pi is not loaded.", vim.log.levels.ERROR)
    return
  end
  pi_nvim.open()
end

function M.toggle()
  local buf = coach_buffer()
  if vim.fn.bufwinid(buf) == -1 then
    render()
    open_coach()
  else
    close_coach()
  end
end

function M.toggle_enabled()
  state.enabled = not state.enabled
  state.status = state.enabled and "Idle" or "Automatic coaching disabled"
  render()
  notify("Automatic coaching " .. (state.enabled and "enabled" or "disabled"))
end

function M.set_goal(goal, root)
  root = canonical_root(root or active_root())
  goal = goal and vim.trim(goal) or ""
  if goal == "" then
    state.goals[root] = nil
    local file_goal = goal_file_for(root)
    state.status = file_goal and ("Using " .. config.goal_file) or "Goal cleared"
    if save_goals() then
      notify(file_goal and ("Local override cleared; using " .. config.goal_file .. ".") or "Goal cleared.")
    end
  else
    state.goals[root] = goal
    state.status = "Goal override set"
    if save_goals() then
      notify("Pi Coach local goal override set for " .. root)
    end
  end
  render()
end

function M.prompt_goal()
  local root = active_root()
  vim.ui.input({
    prompt = "Local Pi goal override for " .. vim.fs.basename(root) .. ": ",
    default = override_goal_for(root) or "",
  }, function(goal)
    if goal ~= nil then
      M.set_goal(goal, root)
    end
  end)
end

function M.current_goal(root)
  return goal_for(root or active_root())
end

function M.stop()
  stop_rpc()
  state.status = "Stopped"
  render()
end

function M.setup(opts)
  config = vim.tbl_deep_extend("force", vim.deepcopy(defaults), opts or {})
  state.enabled = config.enabled
  load_goals()

  local group = vim.api.nvim_create_augroup("PiCodeCoach", { clear = true })
  vim.api.nvim_create_autocmd(config.events, {
    group = group,
    callback = function(args)
      if args.event == "BufWritePost" and valid_source_buffer(args.buf) then
        local path = vim.fs.normalize(vim.api.nvim_buf_get_name(args.buf))
        local root = project_root(args.buf)
        local configured_goal_path = goal_file_path(root)
        if configured_goal_path and path == vim.fs.normalize(configured_goal_path) then
          state.status = override_goal_for(root)
              and (config.goal_file .. " saved; local override still active")
            or (config.goal_file .. " refreshed")
          render_soon()
          return
        end
      end
      schedule_analysis(args.buf, args.event)
    end,
  })
  vim.api.nvim_create_autocmd("VimLeavePre", {
    group = group,
    callback = stop_rpc,
  })

  vim.api.nvim_create_user_command("PiCoach", M.toggle, {})
  vim.api.nvim_create_user_command("PiCoachAnalyze", function()
    M.analyze(vim.api.nvim_get_current_buf(), "manual", true)
  end, {})
  vim.api.nvim_create_user_command("PiCoachApply", M.apply, {})
  vim.api.nvim_create_user_command("PiCoachGoal", function(args)
    if args.bang then
      M.set_goal(nil)
    elseif vim.trim(args.args) ~= "" then
      M.set_goal(args.args)
    else
      M.prompt_goal()
    end
  end, {
    nargs = "*",
    bang = true,
    desc = "Set a local goal override; use ! to return to " .. config.goal_file,
  })
  vim.api.nvim_create_user_command("PiCoachEnable", function()
    if not state.enabled then
      M.toggle_enabled()
    end
  end, {})
  vim.api.nvim_create_user_command("PiCoachDisable", function()
    if state.enabled then
      M.toggle_enabled()
    end
  end, {})
  vim.api.nvim_create_user_command("PiCoachStop", M.stop, {})
end

return M
